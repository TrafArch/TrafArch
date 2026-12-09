import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/settings/application/diagnostic_export.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';

class _CountedEvents extends ListBase<DiagnosticEvent> {
  _CountedEvents(this.values);
  final List<DiagnosticEvent> values;
  int reads = 0;

  @override
  int get length => values.length;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  DiagnosticEvent operator [](int index) {
    reads++;
    return values[index];
  }

  @override
  void operator []=(int index, DiagnosticEvent value) =>
      throw UnsupportedError('read only');
}

int _exportAndCountReads(int frameCount) {
  final time = DateTime.utc(2026);
  final events = <DiagnosticEvent>[];
  void add(String type, Map<String, Object?> data) {
    events.add(
      DiagnosticEvent(
        sessionId: 'test',
        sequence: events.length,
        at: time,
        elapsedMicros: 0,
        type: type,
        level: DiagnosticSeverity.info,
        data: data,
      ),
    );
  }

  for (var i = 0; i < frameCount; i++) {
    final command = [0, 0xB2, 1, 12, 0];
    final raw = [i, 0x90, 0];
    add('physical_frame', {'index': i, 'command': command, 'response': raw});
    final decoded = {
      'index': i,
      'parserId': 'test',
      'command': command,
      'raw': raw,
      'state': 'parsed',
      'fields': {'ordinal': i},
    };
    add('response_fields', decoded);
    if (i == 0) add('response_fields', decoded);
  }
  final lines = events.map((e) => jsonEncode(e.toJson())).join('\n');
  final raw = '$lines\n';
  final measured = _CountedEvents(events);
  final session = DiagnosticSession(
    id: 'test',
    raw: raw,
    events: measured,
    bytes: utf8.encode(raw).length,
  );
  final result = jsonDecode(
    buildFullDiagnostics([session], time),
  )['sessions'].single;
  final frames = [
    for (final group in result['apduGroups']) ...group['frames'] as List,
  ];
  final originalEvents = (result['events'] as List)
      .where((e) => e['type'] == 'physical_frame')
      .toList();
  expect(frames.length, frameCount);
  for (var i = 0; i < frameCount; i++) {
    // An ambiguous match stays unknown in both views.
    expect(frames[i]['response'], originalEvents[i]['data']['response']);
    expect(frames[i]['response']['fields'], i == 0 ? null : {'ordinal': i});
  }
  expect(result['rawJsonl'], raw);
  return measured.reads;
}

void main() {
  test('tripling frame count keeps full export event visits linear', () {
    final small = _exportAndCountReads(30);
    final large = _exportAndCountReads(90);
    expect(large, lessThanOrEqualTo(small * 4));
  });
}
