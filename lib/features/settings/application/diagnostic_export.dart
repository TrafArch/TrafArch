import 'dart:convert';

import '../../../shared/diagnostics/diagnostic_event.dart';
import '../../../shared/diagnostics/raw_data_category.dart';

/// A standard JSON document contains both event objects and untouched source.
/// Torn JSONL is escaped as a string so it cannot invalidate the export itself.
String buildFullDiagnostics(
  List<DiagnosticSession> sessions,
  DateTime exportedAt,
) {
  return _encodeExport(
    'full',
    sessions.map(_exportSession).toList(),
    exportedAt,
  );
}

Map<String, Object?> _exportSession(DiagnosticSession session) {
  final responses = <_ResponseKey, Map<String, Object?>?>{};
  for (final event in session.events) {
    if (event.type == 'response_fields') {
      // Two decoders claiming the same response leave its interpretation unknown.
      responses.update(
        _responseKey(event.data, 'raw'),
        (_) => null,
        ifAbsent: () => event.data,
      );
    }
  }
  final frames = <RawDataCategory, List<Map<String, Object?>>>{};
  for (final event in session.events) {
    if (event.type == 'physical_frame') {
      (frames[_frameCategory(event)] ??= []).add(
        _exportFrame(responses, event),
      );
    }
  }
  return {
    'sessionId': session.id,
    'throughSequence': session.last?.sequence,
    'running': session.running,
    'incomplete': session.incomplete || session.legacy,
    'damaged': session.damaged,
    'legacy': session.legacy,
    'status': session.statusText,
    if (session.legacy)
      'legacyText': session.raw
    else ...{
      'cardInfo': session.cardInfo,
      // Primary reading order: parser, then the kind of field it read.
      // Old sessions are projected from their frozen events only.
      'parserGroups': _parserGroups(session),
      'apduGroups': [
        for (final category in RawDataCategory.values)
          {
            'category': category.name,
            'label': category.label,
            'frames': frames[category] ?? const [],
          },
      ],
      'processRecords': [
        for (final category in ProcessDataCategory.values)
          {
            'category': category.name,
            'label': category.label,
            'records': [
              for (final event in session.events)
                if (event.type == 'process_record' &&
                    event.data['category'] == category.name)
                  {'eventSequence': event.sequence, ...event.data},
            ],
          },
      ],
      'events': _eventObjects(session, responses).toList(),
      'rawJsonl': session.raw,
    },
  };
}

List<Map<String, Object?>> _parserGroups(DiagnosticSession session) {
  final groups = <String, Map<String, List<Map<String, Object?>>>>{};
  void add(String parser, String category, Map<String, Object?> record) {
    (groups.putIfAbsent(parser, () => {}).putIfAbsent(category, () => [])).add(
      record,
    );
  }

  for (final event in session.events) {
    final data = event.data;
    if (event.type == 'parser_record' &&
        data['parserId'] is String &&
        data['fieldCategory'] is String) {
      add(data['parserId'] as String, data['fieldCategory'] as String, {
        'eventSequence': event.sequence,
        'fields': data['fields'],
      });
    } else if (event.type == 'response_fields') {
      final parser = data['parserId'];
      if (parser is! String || parser.isEmpty) continue;
      final command = data['command'];
      final coordinate =
          command is List &&
              command.every((b) => b is int && b >= 0 && b <= 255)
          ? classifyRawCommand(
              command.cast<int>(),
              felica: parser.startsWith('felica.'),
            )
          : null;
      add(parser, 'response.${coordinate?.category.name ?? 'other'}', {
        'eventSequence': event.sequence,
        'index': data['index'],
        'command': command,
        'raw': data['raw'],
        'state': data['state'],
        'statusWord': data['statusWord'],
        'fields': data['fields'],
      });
    } else if (event.type == 'process_record') {
      final parser = data['parserId'];
      if (parser is! String || parser.isEmpty) continue;
      add(parser, 'process.${data['category'] ?? 'other'}', {
        'eventSequence': event.sequence,
        ...data,
      });
    } else if (event.type == 'qr_source' || event.type == 'parse_failure') {
      final parser = data['parserId'];
      if (parser is! String || parser.isEmpty) continue;
      add(parser, event.type == 'qr_source' ? 'source' : 'issues', {
        'eventSequence': event.sequence,
        ...data,
      });
    }
  }
  // A session may identify a parser but have no decodable frame or records.
  // Keep that identity visible without attributing unparsed bytes to it.
  final card = session.cardInfo;
  if (card?['parserId'] case final String id when id.isNotEmpty) {
    groups.putIfAbsent(id, () => {});
  }
  if (card?['applications'] case final List applications) {
    for (final application in applications) {
      if (application is Map) {
        final id = application['parserId'];
        if (id is String && id.isNotEmpty) groups.putIfAbsent(id, () => {});
      }
    }
  }
  if (card?['productType'] case final String product) {
    groups.putIfAbsent('felica.$product', () => {});
  }
  return [
    for (final entry in groups.entries)
      {
        'parserId': entry.key,
        'fieldGroups': [
          for (final category in entry.value.entries)
            {'category': category.key, 'records': category.value},
        ],
      },
  ];
}

typedef _ResponseKey = (Object?, String, String);

_ResponseKey _responseKey(Map<String, Object?> data, String rawField) =>
    (data['index'], jsonEncode(data['command']), jsonEncode(data[rawField]));

Map<String, Object?> _exportFrame(
  Map<_ResponseKey, Map<String, Object?>?> responses,
  DiagnosticEvent frame,
) {
  final frozen = responses[_responseKey(frame.data, 'response')];
  final raw = frame.data['response'];
  return {
    'eventSequence': frame.sequence,
    ...frame.data,
    'raw': raw,
    'response': frozen == null
        ? {
            'state': raw == null ? 'no_response' : 'not_captured',
            'parserId': null,
            'fields': null,
          }
        : {
            'state': frozen['state'],
            'parserId': frozen['parserId'],
            if (frozen.containsKey('statusWord'))
              'statusWord': frozen['statusWord'],
            'fields': frozen['fields'],
          },
  };
}

RawDataCategory _frameCategory(DiagnosticEvent event) {
  final name = event.data['category'];
  for (final category in RawDataCategory.values) {
    if (name == category.name) return category;
  }
  // Old diagnostic captures have no classification field. Derive only the
  // command coordinate at export; the original events and raw text stay intact.
  final bytes = event.data['command'];
  if (bytes is List && bytes.every((b) => b is int && b >= 0 && b <= 255)) {
    return classifyRawCommand(
      bytes.cast<int>(),
      felica: event.data['transport'] == 'nfc-f',
    ).category;
  }
  return RawDataCategory.other;
}

Iterable<Map<String, dynamic>> _eventObjects(
  DiagnosticSession session,
  Map<_ResponseKey, Map<String, Object?>?> responses,
) sync* {
  for (final line in const LineSplitter().convert(session.raw)) {
    if (line.isEmpty) continue;
    try {
      final event = DiagnosticEvent.decode(line);
      if (event.sessionId == session.id) {
        // Preserve original UTC offsets and unknown fields in valid events.
        final original = jsonDecode(line) as Map<String, dynamic>;
        if (original['type'] == 'physical_frame') {
          original['data'] = _exportFrame(responses, event)
            ..remove('eventSequence');
        }
        yield original;
      }
    } catch (_) {
      // The complete original, including malformed lines, remains in rawJsonl.
    }
  }
}

String _encodeExport(
  String kind,
  List<Map<String, Object?>> sessions,
  DateTime exportedAt,
) =>
    '${_encodeReadableJson({'format': 'trafarch.diagnostic_export', 'version': 4, 'appName': 'TrafArch', 'kind': kind, 'exportedAt': exportedAt.toUtc().toIso8601String(), 'sessions': sessions})}\n';

/// Preserve byte arrays as JSON arrays, but keep command/response/raw on one
/// physical line. Encoding values directly avoids rewriting text inside strings.
String _encodeReadableJson(Object? value, [int depth = 0, String? key]) {
  if ((key == 'command' || key == 'response' || key == 'raw') ||
      value is! Map && value is! List) {
    return jsonEncode(value);
  }
  final indent = '  ' * depth;
  final next = '  ' * (depth + 1);
  if (value is Map) {
    if (value.isEmpty) return '{}';
    return '{\n${value.entries.map((entry) => '$next${jsonEncode(entry.key)}: ${_encodeReadableJson(entry.value, depth + 1, entry.key as String)}').join(',\n')}\n$indent}';
  }
  final list = value as List;
  if (list.isEmpty) return '[]';
  return '[\n${list.map((item) => '$next${_encodeReadableJson(item, depth + 1)}').join(',\n')}\n$indent]';
}
