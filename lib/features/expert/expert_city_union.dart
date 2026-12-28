import '../../protocols/transit/city_union/city_union_codec.dart';
import '../../protocols/transit/city_union/city_union_models.dart';
import '../archive/application/cu_archive_projection.dart';
import '../archive/domain/card_session_snapshot.dart';

/// Presentation only. A CU SFI can carry different wallet roles depending on
/// the confirmed application, so keep the reader's role and slot together.
class ExpertCuFileHeader {
  const ExpertCuFileHeader(this.sfi, this.slot, this.kind);
  final int sfi;
  final int? slot;
  final CityUnionTransactionKind? kind;

  String source(int ordinal) {
    final number = slot;
    final label = number != null && number > 0
        ? '记录 $number'
        : '展示序号 $ordinal（原记录号未核实）';
    return '${CityUnionCodec.sfiLabel(sfi)} · $label';
  }

  factory ExpertCuFileHeader.live(CityUnionFileView file) {
    final slot = switch (file) {
      CityUnionWalletTransaction r => r.recordNumber,
      CityUnionRawFileView r => r.recordNumber,
      _ => null,
    };
    return ExpertCuFileHeader(
      file.sfi,
      slot,
      file is CityUnionWalletTransaction ? file.kind : null,
    );
  }
}

class ExpertCuFile extends ExpertCuFileHeader {
  const ExpertCuFile(super.sfi, super.slot, super.kind, this.rows);
  final List<List<String>> rows;

  factory ExpertCuFile.live(CityUnionFileView file, String? station) {
    final header = ExpertCuFileHeader.live(file);
    return ExpertCuFile(
      header.sfi,
      header.slot,
      header.kind,
      liveRows(file, station),
    );
  }

  static List<List<String>> liveRows(CityUnionFileView file, String? station) =>
      [
        if (file.fields.isEmpty)
          ['说明', file.sfi == 0x15 ? '未按标准解析（保留原始数据）' : file.errors.join('；')],
        for (final field in file.fields)
          [
            field.name,
            _fieldValue(field.decoded ?? field.rawHex, field.note, field.error),
          ],
        if (station != null) ['站点（终端解析）', station],
        if (file.rawHex.isNotEmpty) ['原始数据', file.rawHex],
      ];
}

String _fieldValue(String base, Object? note, Object? error) {
  final notes = [note, error].whereType<String>().join('；');
  return notes.isEmpty ? base : '$base（$notes）';
}

int? _sfi(Object? value) {
  if (value is int) return value;
  if (value is String && RegExp(r'^0[xX][0-9a-fA-F]{2}$').hasMatch(value)) {
    return int.tryParse(value);
  }
  return null;
}

typedef _CuKey = (int, int, String, String);

_CuKey? _key(int sfi, Map file) {
  if (file case {
    'recordNumber': final int slot,
    'recordKind': final String kind,
    'rawHex': final String raw,
  }) {
    if (slot < 1 || slot > 255) return null;
    final bytes = raw.replaceAll(' ', '').toUpperCase();
    if (RegExp(r'^[0-9A-F]{46}$').hasMatch(bytes)) {
      return (sfi, slot, kind, bytes);
    }
  }
  return null;
}

Map<_CuKey, String?> _capturedStations(CardSessionSnapshot? snapshot) {
  final result = <_CuKey, String?>{};
  if (snapshot?.extensions['cuProjection'] case {
    'version': 1,
    'transactions': final List transactions,
  }) {
    for (final row in transactions.whereType<Map>()) {
      final file = row['record'];
      final sfi = row['sfi'];
      if (sfi is! int || file is! Map || _sfi(file['sfi']) != sfi) continue;
      final key = _key(sfi, file);
      if (key == null) continue;
      result[key] = result.containsKey(key)
          ? null
          : capturedCuStationLabel(row['location']);
    }
  }
  return result;
}

ExpertCuFile? _capturedFile(Map file, Map<_CuKey, String?> stations) {
  final sfi = _sfi(file['sfi']);
  final raw = file['rawHex'];
  if (sfi == null || sfi < 1 || sfi > 31 || raw is! String) return null;
  final slot = file['recordNumber'];
  final kind = sfi == 0x15
      ? null
      : CityUnionTransactionKind.values
            .where((k) => k.name == file['recordKind'])
            .firstOrNull;
  final rows = <List<String>>[];
  final fields = file['fields'];
  if (fields is List) {
    for (final field in fields.whereType<Map>()) {
      final name = field['name'];
      final value = field['decoded'] ?? field['rawHex'];
      if (name is String && value is String) {
        rows.add([name, _fieldValue(value, field['note'], field['error'])]);
      }
    }
  }
  if (rows.isEmpty) {
    final errors = file['errors'];
    final message = errors is List ? errors.whereType<String>().join('；') : '';
    if (message.isEmpty && raw.isEmpty) return null;
    rows.add(['说明', message.isEmpty ? '未按标准解析（保留原始数据）' : message]);
  }
  if (kind != null && kind != CityUnionTransactionKind.recharge) {
    final station = stations[_key(sfi, file)];
    if (station != null) rows.add(['站点（终端解析）', station]);
  }
  if (raw.isNotEmpty) rows.add(['原始数据', raw]);
  return ExpertCuFile(
    sfi,
    slot is int && slot <= 255 ? slot : null,
    kind,
    rows,
  );
}

({List<ExpertCuFile> files, int? balanceFen}) recoveredCityUnionEvidence(
  CardSessionSnapshot? snapshot,
  Map? decoded,
) {
  final files = decoded?['cityUnionFiles'];
  final Iterable<Map> rows = files is List
      ? files.whereType<Map>()
      : snapshot?.rawEvidence.where((row) => row['kind'] == 'cu_file') ??
            const <Map>[];
  final stations = _capturedStations(snapshot);
  final balance =
      decoded?['cityUnionBalanceFen'] ??
      snapshot?.recordProvenance['cuBalanceFen'];
  return (
    files: [for (final row in rows) ?_capturedFile(row, stations)],
    balanceFen: balance is int ? balance : null,
  );
}
