import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';

// The card identifier is synthetic. All three command/response payloads follow
// the supplied NFC-F trace, including the 16-byte 0117 block and its counter.
const _idm = [0x01, 0x01, 0x13, 0x01, 0x11, 0x22, 0x33, 0x44];
const _poll = [6, 0, 0x80, 8, 1, 0];
const _pollingResponse = [
  20,
  1,
  ..._idm,
  4,
  0x3b,
  0x46,
  0x85,
  0x84,
  0x82,
  0xcc,
  0xff,
  0x80,
  8,
];
const _systems = [10, 0x0c, ..._idm];
const _systemResponse = [13, 0x0d, ..._idm, 1, 0x80, 8];
const _readBalanceCommand = [16, 6, ..._idm, 1, 0x17, 1, 1, 0x80, 0];
const _readResponse = [
  29,
  7,
  ..._idm,
  0,
  0,
  1,
  0,
  0,
  1,
  0x5e,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0x38,
];

List<int> _response(List<int> command, [List<int> read = _readResponse]) =>
    switch (command[1]) {
      0 => _pollingResponse,
      0x0c => _systemResponse,
      _ => read,
    };

void main() {
  test('逐系统探测入口按实卡三帧读取八达通港币钱包', () async {
    final frames = <List<int>>[];
    final result = await FelicaReader((frame) async {
      frames.add(frame);
      return _response(frame);
    }).read(preferredSystemCode: 0x8008);
    expect(frames, [_poll, _systems, _readBalanceCommand]);
    final wallet = result.wallets.single;
    expect(wallet.balanceMinorUnits, 0);
    expect(wallet.currency, 'HKD');
    expect(wallet.octopusPurseValue!.raw, 350);
    expect(result.octopusPhysicalProfile.name, 'chinaTUnion');
    expect(result.octopusPhysicalProfile.conflictsWithChinaTUnion, isFalse);
    final systems = captureFelicaSystems(result);
    expect(systems.keys, ['8008']);
    expect((systems['8008'] as Map)['frames'], hasLength(3));
    final captured = captureFelicaResult(result);
    expect(captured['octopusPhysicalProfile'], 'chinaTUnion');
    expect((captured['wallets'] as List).single['octopusPurse'], {
      'raw': 350,
      'includingReserveMinor': 3500,
      'reserveMinor': 3500,
      'issueType': 'sold',
    });
  });

  test('读块校验 IDm、状态、块数、应答码和帧长，失败时不发布余额', () async {
    final responses = [
      _readResponseWith(idm: [..._idm.take(7), 0x55]),
      _readResponseWith(status: const [0, 0xA8]),
      _readResponseWith(count: 0),
      _readResponseWith(count: 2),
      [0x1e, ..._readResponse.sublist(1)],
      [0x1d, 2, ..._readResponse.sublist(2)],
      _readResponse.sublist(0, 14),
      <int>[],
    ];
    for (final response in responses) {
      final result = await FelicaReader(
        (frame) async => _response(frame, response),
      ).read(preferredSystemCode: 0x8008);
      expect(result.wallets.single.octopusPurseValue, isNull);
      expect(result.wallets.single.balanceMinorUnits, isNull);
      expect(result.statuses.last.state.isFailure, isTrue);
      expect(result.frames.last.response, response);
    }
  });

  test('Polling 须确认卡标识、PMm 和请求的具体系统', () async {
    for (final polling in [
      [10, 1, ..._idm],
      [20, 1, ...List.filled(8, 0), ..._pollingResponse.sublist(10)],
      [20, ..._pollingResponse.sublist(1, 18), 0, 3],
    ]) {
      final result = await FelicaReader((_) async => polling)
          .read(preferredSystemCode: 0x8008);
      expect(result.frames, hasLength(1));
      expect(result.hasVerifiedBalance, isFalse);
      expect(result.state.isFailure, isTrue);
    }
  });

  test('不同卡类按对应额度计算净余额，未知卡类保留原值', () async {
    for (final (rom, chip, reserve, net) in [
      (0x04, 0x3b, 3500, 0),
      (0x01, 0x44, 3500, 0),
      (0x03, 0x32, 5000, -1500),
      (0x55, 0x32, null, null),
    ]) {
      final result = await FelicaReader((frame) async {
        if (frame[1] == 0) {
          return List.of(_pollingResponse)
            ..[10] = rom
            ..[11] = chip;
        }
        return _response(frame);
      }).read(preferredSystemCode: 0x8008);
      final wallet = result.wallets.single;
      expect(wallet.balanceMinorUnits, net);
      expect(wallet.octopusPurseValue!.includingReserveMinor, 3500);
      expect(wallet.octopusPurseValue!.reserveMinor, reserve);
    }
  });

  test('已识别的租用卡和 Mini 不能因读钱包失败被合并为全国通', () async {
    for (final (rom, chip) in [(3, 0x32), (1, 0x44)]) {
      final result = await FelicaReader((frame) async {
        if (frame[1] == 0) {
          return List.of(_pollingResponse)
            ..[10] = rom
            ..[11] = chip;
        }
        return _response(frame, _readResponseWith(status: const [0, 0xA8]));
      }).read(preferredSystemCode: 0x8008);
      expect(result.wallets.single.octopusPurseValue, isNull);
      expect(result.octopusPhysicalProfile.conflictsWithChinaTUnion, isTrue);
    }
  });

  test('系统码应答不含 8008 时停止读取', () async {
    final commands = <List<int>>[];
    final result = await FelicaReader((frame) async {
      commands.add(frame);
      return frame[1] == 0 ? _pollingResponse : [13, 0x0d, ..._idm, 1, 0, 3];
    }).read(preferredSystemCode: 0x8008);
    expect(commands, [_poll, _systems]);
    expect(result.hasVerifiedBalance, isFalse);
  });
}

List<int> _readResponseWith({
  List<int> idm = _idm,
  List<int> status = const [0x00, 0x00],
  int count = 1,
  int raw = 850,
}) {
  final block = <int>[
    (raw >> 24) & 0xFF,
    (raw >> 16) & 0xFF,
    (raw >> 8) & 0xFF,
    raw & 0xFF,
    ...List<int>.filled(12, 0),
  ];
  final payload = <int>[0x07, ...idm, ...status, count, ...block];
  return [payload.length + 1, ...payload];
}
