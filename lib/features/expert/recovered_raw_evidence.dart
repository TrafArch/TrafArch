import '../archive/domain/card_session_snapshot.dart';
import '../recovery/recovery_state.dart';
import 'expert_formatters.dart';

typedef RecoveredRawEvidence = ({List<String> log, List<String> records});

/// Only this checkpoint can supply the raw exchange. A wallet projection
/// may contain older or newer batches and is not a substitute for the tag.
RecoveredRawEvidence recoveredRawEvidence(RecoveryCapture capture) {
  final decoded = capture.summary['decoded'];
  final process = decoded is Map ? decoded['processRecords'] : null;
  final snapshot = capture.snapshotJson;
  late final raw = snapshot == null
      ? const <Map<String, dynamic>>[]
      : CardSessionSnapshot.decode(snapshot)?.rawEvidence ?? const [];
  final frames = capture.frames.isNotEmpty
      ? capture.frames
      : raw.where((row) => row['kind'] == 'physical_frame');
  return (
    log: [for (final frame in frames) ?_exchange(frame)],
    records: [
      for (final row in capturedProcessRows(process, () => raw))
        expertRawProcessRecord(
          sfi: row.sfi,
          number: row.number,
          rawHex: row.rawHex,
          reliable: row.reliable,
        ),
    ],
  );
}

String? _bytes(Object? value) {
  if (value is! List || !value.every((b) => b is int && b >= 0 && b <= 255)) {
    return null;
  }
  return hexBytes(value.cast<int>());
}

String? _exchange(Map frame) {
  final command = _bytes(frame['command']);
  if (command == null || command.isEmpty) return null;
  final prefix = frame['transport'] == 'nfc-f' ? 'FeliCa ' : '';
  final error = [
    for (final key in ['errorCode', 'error'])
      if (frame[key] case final String text when text.isNotEmpty) text,
  ];
  final reply = switch (frame['response']) {
    null => error.isEmpty ? '未记录响应' : error.join(' · '),
    [] => '空响应',
    final bytes => _bytes(bytes) ?? '响应格式异常',
  };
  return '>> $prefix$command\n<< $reply';
}

/// Both expert tabs must agree about file, order and physical record numbers.
Iterable<({int sfi, int number, String rawHex, bool reliable})>
capturedProcessRows(Object? process, Iterable<Map> Function() raw) sync* {
  final rows = process is List
      ? process.whereType<Map>()
      : raw().where((row) => row['kind'] == 'tu_process_record');
  for (final row in rows) {
    final sfi = row['sfi'];
    final number = row['recordNumber'];
    final hex = row['rawHex'];
    if (sfi is int &&
        (sfi == 0x1A || sfi == 0x1E) &&
        number is int &&
        number >= 0 &&
        hex is String &&
        RegExp(r'^(?:[0-9A-Fa-f]{2} ?)+$').hasMatch(hex)) {
      yield (
        sfi: sfi,
        number: number,
        rawHex: hex,
        reliable: row['recordNumberIsReliable'] == true,
      );
    }
  }
}
