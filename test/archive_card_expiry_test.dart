import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_card_expiry.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';

const _tu = {
  'appId': 'tu',
  'confirmed': true,
  'observations': {
    'SFI 0x15': '111122223333444401010012345678901234567820200101203112290000',
  },
};

Map<String, Object> _local(String number, String date) => {
  'appId': 'df1001',
  'confirmed': true,
  'payload': {'kind': 'read_result', 'cardNumber': number, 'expiryDate': date},
};

CardSessionSnapshot _snapshot({
  String system = CardParserIds.tunion,
  List<Object?> apps = const [],
  String? serial,
  String? date,
  List<Map<String, dynamic>> raw = const [],
}) => CardSessionSnapshot(
  context: ArchiveContext(systemId: system),
  extensions: {'applicationEvidence': apps, 'cardExpiryDate': ?date},
  recordProvenance: {'rawApplicationSerial': ?serial},
  rawEvidence: raw,
);

void main() {
  test('明确保存的主应用日期优先于旧观察', () {
    expect(
      capturedCardExpiryDate(_snapshot(date: '2032-02-29', apps: [_tu])),
      DateTime(2032, 2, 29),
    );
  });

  test('旧交通联合快照从已确认的 TU 公共文件恢复，忽略副钱包日期', () {
    final local = _local('123', '2027-03-12T00:00:00.000');
    expect(
      capturedCardExpiryDate(_snapshot(apps: [local, _tu])),
      DateTime(2031, 12, 29),
    );
    for (final app in [
      {..._tu, 'confirmed': false},
      {..._tu, 'appId': 'cu'},
      {
        ..._tu,
        'observations': {'SFI 0x15': 'GG'},
      },
      {
        ..._tu,
        'observations': {'SFI 0x15': '20311229'},
      },
    ]) {
      expect(capturedCardExpiryDate(_snapshot(apps: [app, local])), isNull);
    }
  });

  test('旧地方卡通过主应用原始序列号选择日期，拒绝借用其他钱包的日期', () {
    final other = {..._local('987', '2040-01-01'), 'appId': 'suzhou_cika'};
    CardSessionSnapshot local(List<Object?> apps) =>
        _snapshot(system: CardParserIds.localCard, serial: '123', apps: apps);
    expect(
      capturedCardExpiryDate(
        local([other, _local('123', '2035-10-09T00:00:00.000')]),
      ),
      DateTime(2035, 10, 9),
    );
    expect(capturedCardExpiryDate(local([other])), isNull);
    expect(
      capturedCardExpiryDate(local([other, _local('123', '2035-02-30')])),
      isNull,
    );
  });

  test('旧 TU 读取截至到期日字节即可恢复，归档序列号必须相符', () {
    final partial = {
      ..._tu,
      'state': 'partial',
      'observations': {
        'SFI 0x15': '11112222333344440101001234567890123456782020010120311229',
      },
    };
    expect(
      capturedCardExpiryDate(
        _snapshot(serial: '00123456789012345678', apps: [partial]),
      ),
      DateTime(2031, 12, 29),
    );
    expect(
      capturedCardExpiryDate(
        _snapshot(serial: '99999999999999999999', apps: [_tu]),
      ),
      isNull,
    );
  });

  test('旧 TU 公共信息仅保存在已选应用 FCI 时也可恢复', () {
    const body = '11112222333344440101001234567890123456782020010120311229';
    final evidence = {
      ..._tu,
      'observations': {'SELECT FCI': '6F21A51F9F0C1C$body'},
    };
    expect(
      capturedCardExpiryDate(
        _snapshot(serial: '00123456789012345678', apps: [evidence]),
      ),
      DateTime(2031, 12, 29),
    );
  });

  test('城市一卡通已解码公共信息仅用于 CU 主应用', () {
    const file = {
      'kind': 'cu_file',
      'parserId': CardParserIds.cityUnion,
      'sfi': '0x15',
      'applicationExpiryDate': '2030-04-16',
    };
    expect(
      capturedCardExpiryDate(
        _snapshot(system: CardParserIds.cityUnion, raw: [file]),
      ),
      DateTime(2030, 4, 16),
    );
    expect(capturedCardExpiryDate(_snapshot(raw: [file])), isNull);
  });

  test('逐日校验旧 ISO 日期，不纠正越界日期或换算时区', () {
    expect(
      parseCardExpiryDate('2032-02-29T00:00:00.000+08:00'),
      DateTime(2032, 2, 29),
    );
    for (final invalid in [
      null,
      42,
      '2031-02-29',
      '2032-13-01',
      '2032-01',
      '2032-01-02X',
    ]) {
      expect(parseCardExpiryDate(invalid), isNull);
    }
  });
}
