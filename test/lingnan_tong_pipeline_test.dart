import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

// Reuse the real attachment bytes, not the permissive transport in that test.
import 'lingnan_tong_test.dart' show realInfo, realFares;

const _mf = '00A40000023F0000';
const _tuSelect = '00A4040008A00000063201010500';
const _tuCashSelect = '00A4040008A00000063201010600';
const _cuSelect = '00A4040009A0000000038698070100';
const _appy = '00A40400085041592E4150505900';
const _ticl = '00A40400085041592E5449434C00';
List<_Step> _rejectAppy() => [
  _Step.reject(_appy),
  _Step.reject(_appy.substring(0, _appy.length - 2)),
  _Step.reject(_ticl),
  _Step.reject(_ticl.substring(0, _ticl.length - 2)),
];
const _tuFare = '0001000000000000C80612345678901220240501083000';
const _tuCompositeFare = '0001000000000000C80912345678901220240501083000';
// TU 1E: EP exit (04), rail (01), same time and terminal as the TU fare.
const _tuMetroExit =
    '0400001234567890120101000200000000000000C800002710'
    '2024050108300058400101584000000000000000000000';
const _serial = '00310487039534635882';
const _tagLost = TransportFailure(
  kind: TransportFailureKind.tagLost,
  code: 'TAG_LOST',
  message: 'pipeline fixture card removed',
);

List<int> _bytes(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];
String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

class _Step {
  _Step(this.command, [String data = '']) : response = '${data}9000';
  _Step.raw(this.command, this.response);
  _Step.reject(this.command) : response = '6A82';
  _Step.lost(this.command) : response = null;
  final String command;
  final String? response;
}

// A finite ordered transcript: even unexpected SELECTs or reads after failure
// fail the test. No catch-all command matcher or success/rejection fallback.
class _Replay {
  _Replay(this.steps);
  final List<_Step> steps;
  final commands = <String>[];
  int cursor = 0;
  bool stopped = false;
  int callsAfterFailure = 0;

  Future<List<int>> call(List<int> apdu) async {
    final command = _hex(apdu);
    commands.add(command);
    if (stopped) callsAfterFailure++;
    expect(cursor, lessThan(steps.length), reason: 'Extra APDU $command');
    final step = steps[cursor++];
    expect(command, step.command, reason: 'APDU #$cursor');
    if (step.response == null) {
      stopped = true;
      throw _tagLost;
    }
    return _bytes(step.response!);
  }

  void verify() {
    expect(cursor, steps.length, reason: 'Transcript must be exhausted');
    expect(callsAfterFailure, 0);
    expect(commands, steps.map((s) => s.command).toList());
  }
}

List<_Step> _tu({
  String serial = _serial,
  String expiry = '20291231',
  bool metroExit = false,
}) => [
  _Step(_mf),
  _Step(_tuSelect),
  _Step('00B0950000', '02002900123456780101${serial}20240101${expiry}AABB'),
  _Step('00B0960000', _hex(List<int>.filled(55, 0)..[0] = 1)),
  _Step('00B0970000', _hex(List<int>.filled(60, 0)..[6] = 0x31)),
  _Step('805C000204', '00002710'),
  _Step('00B201C500', metroExit ? _tuCompositeFare : _tuFare),
  _Step.reject('00B202C400'),
  _Step.reject('00B201D400'),
  _Step.reject('00B201D500'),
  _Step.reject('00B201F500'),
  if (metroExit) ...[
    _Step('00B201F400', _tuMetroExit),
    _Step.reject('00B202F400'),
  ] else
    _Step.reject('00B201F400'),
  _Step.reject(_tuCashSelect),
];

List<_Step> _lnt({bool lost = false, String? fare}) => [
  _Step(_appy),
  _Step('00B0950046', realInfo),
  _Step('00B2014416', '18140024080100000000000000000000000000000000'),
  _Step(_ticl),
  _Step('805C000204', '00000F00'),
  _Step('00B201C417', fare ?? realFares.first),
  if (lost) _Step.lost('00B202C417') else _Step.reject('00B202C417'),
];

List<_Step> _rejectCu() => [
  _Step(_mf),
  _Step.reject(_cuSelect),
  _Step.reject('00A4040009A00000000386980701'),
  _Step.reject('80A4040009A0000000038698070100'),
  _Step.reject('80A4040009A00000000386980701'),
];

List<_Step> _beforeTuWallet() => [
  _Step.reject('00A404000AB0C4C3C5CDA8C7AEB0FC00'),
  _Step.reject('00A40400075041592E535A54'),
  _Step.reject('00A40000023F00'), // Wuhan MF
  _Step.reject('00A40400094150312E5748435443'), // AP1.WHCTC by name
  _Step.reject('00A40000023F00'), // Beijing MF
  _Step.reject('00A40000021001'), // DF 1001
  _Step.reject('00A404001091560000144D4F542E424D4143303031'), // MOT.BMAC001
  _Step.reject('00A404000B535558494E2E4444463031'),
  _Step.reject('00A4040008535A504B5F5A5959'),
  _Step.reject('00A404000DD156000015B9ABB9B2D3A6D3C3'),
  ..._rejectCu(),
];

List<_Step> _rejectTuWallet() => [
  _Step(_mf),
  _Step.reject(_tuSelect),
  _Step.reject('80A4040008A00000063201010500'),
  _Step.reject(_tuCashSelect),
];

List<ApduRecord> _trips(ReadResult result) =>
    result.records.where((r) => r.type == 2).toList();

void _expectTu(LocalReadOutcome outcome, String serial) {
  final card = outcome.parsedCard;
  expect(card.info.applicationSerial, serial);
  expect(card.info.issuerId, '0200290012345678');
  expect(card.info.balanceFen, 10000);
  expect(card.selectedAidHex, 'A000000632010105');
  expect(card.transactionFileObserved, isTrue);
  expect(card.transactions.single.rawHex, _tuFare);
  expect(
    outcome.readResult.info.cardNumber,
    serial.replaceFirst(RegExp(r'^0+'), ''),
  );
  expect(outcome.readResult.info.observedBalance, 10000);
  expect(_trips(outcome.readResult).single.balanceDelta, -200);
  expect(
    outcome.applications.singleWhere((a) => a.appId == 'tu').confirmed,
    isTrue,
  );
}

void _expectLnt(ReadResult local) {
  expect(local.info.isLNT, isTrue);
  expect(local.info.cardNumber, '9534635882');
  expect(local.info.issuerCode, '01015100');
  expect(local.info.observedBalance, 3840);
  final fare = _trips(local).single;
  expect(fare.rawBody, _bytes(realFares.first));
  expect(fare.balanceDelta, -100);
  expect(fare.balanceAfter, 0, reason: 'No legacy balance reconstruction');
  expect(fare.cityCode, 0);
  expect(fare.timestamp, DateTime.utc(2024, 10, 27, 21, 13));
}

void main() {
  for (final wrapped in [false, true]) {
    for (final confirmed in [false, true]) {
      test('TU 过程文件尾段不全时保留完整出站且只配对一次 模板=$wrapped 复核=$confirmed', () async {
        final record = wrapped ? '7030$_tuMetroExit' : _tuMetroExit;
        final bulk = '$record${record.substring(0, 12)}';
        final replay = _Replay([
          ..._rejectAppy(),
          ..._beforeTuWallet(),
          ..._tu(metroExit: true).takeWhile((s) => s.command != '00B201F500'),
          _Step('00B201F500', bulk),
          if (confirmed) ...[
            _Step('00B201F400', _tuMetroExit),
            _Step.reject('00B202F400'),
          ] else
            _Step.reject('00B201F400'),
          _Step.reject(_tuCashSelect),
        ]);
        final scan = await LocalCardReader(replay.call).scan();
        replay.verify();
        final card = scan.result!.parsedCard;
        final process = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
        final trips = process.where((r) => r.trip != null);
        expect(trips, hasLength(1));
        expect(trips.single.recordNumberIsReliable, confirmed);
        expect(
          process.where((r) => r.recordNumber == 0).single.raw,
          _bytes(bulk),
        );
        final view = ScanPresentation(
          TransitReadOutcome(card, applications: scan.applications),
          KnowledgeBase.empty(),
        );
        final trip = view.analysis!.trips.single;
        expect(trip.rideStatusName, '出站');
        expect(trip.amountFen, 200);
      });
    }
  }

  for (final (field, expected) in [
    ('0000000000', null),
    ('FFFFFFFFFF', null),
    ('0000000001', '0000000001'),
  ]) {
    test('岭南通身份文件的卡号仅排除未写入值，保留钱包和前导零 $field', () async {
      final body = realInfo.replaceRange(22, 32, field);
      final replay = _Replay([
        _Step(_appy),
        _Step('00B0950046', body),
        ..._lnt().skip(2),
        ..._beforeTuWallet(),
        ..._rejectTuWallet(),
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      replay.verify();
      final appy = scan.applications.singleWhere(
        (a) => a.appId == 'lingnan_appy',
      );
      expect(appy.cardNumber, expected);
      expect(appy.readSucceeded, expected != null);
      expect(appy.records[1].response, _bytes('${body}9000'));
      final result = scan.result!;
      expect(result.parsedCard.info.applicationSerial, expected);
      expect(result.readResult.info.observedBalance, 3840);
      expect(result.readResult.trips.single.balanceDelta, -100);
      final identity = CardIdentificationService(
        KnowledgeBase.empty(),
      ).identify(result.parsedCard);
      expect(identity?.cardNumber, expected);
    });
  }

  for (final cuFragment in [false, true]) {
    test('先选中的空地方应用不遮住后续有卡号和余额的钱包 CU 残片=$cuFragment', () async {
      const directory = '00A40400075041592E535A54';
      final beforeTu = _beforeTuWallet();
      final replay = _Replay([
        _Step(_appy),
        _Step('00B0950046', '0102'),
        _Step.reject('00B2014416'),
        ..._rejectAppy().skip(2),
        for (final step in beforeTu.takeWhile((s) => s.command != _cuSelect))
          if (step.command == directory) ...[
            _Step(directory),
            _Step('00B0950020', '${'00' * 16}01000000${'00' * 12}'),
            _Step('805C000204', '0000000A'),
            _Step.reject('00B201C400'),
          ] else
            step,
        if (cuFragment) ...[
          _Step(_cuSelect),
          _Step(
            '00B095001E',
            '869820000126000001022000FFFFFFFFFFFFFFFF20240101203012310000',
          ),
          _Step.lost('805C000204'),
        ] else ...[
          ...beforeTu.skipWhile((s) => s.command != _cuSelect),
          ..._rejectTuWallet(),
        ],
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      replay.verify();
      final result = scan.result!;
      final appy = scan.applications.singleWhere(
        (a) => a.appId == 'lingnan_appy',
      );
      expect(appy.state, ApplicationProbeState.partial);
      expect(appy.cardNumber, isNull);
      expect(appy.records.last.response, _bytes('01029000'));
      final card = result.parsedCard;
      expect(card.parserId, CardParserIds.localCard);
      expect(card.info.balanceFen, 10);
      expect(result.readResult.info.isSZT, isTrue);
      expect(
        result.readResult.transportFailure,
        cuFragment ? same(_tagLost) : isNull,
      );
      final identity = CardIdentificationService(
        KnowledgeBase.empty(),
      ).identify(card);
      expect(identity?.fingerprint, 'local_card::1');
    });
  }

  test('地方钱包已经读到零余额时仍按探测顺序展示，不借后续应用的卡号', () async {
    final replay = _Replay([
      ..._rejectAppy().take(2),
      _Step(_ticl),
      _Step.reject('00B2014416'),
      _Step('805C000204', '00000000'),
      _Step.reject('00B201C417'),
      for (final step in _beforeTuWallet())
        if (step.command == '00A40400075041592E535A54') ...[
          _Step(step.command),
          _Step('00B0950020', '${'00' * 16}01000000${'00' * 12}'),
          _Step('805C000204', '0000000A'),
          _Step.reject('00B201C400'),
        ] else
          step,
      ..._rejectTuWallet(),
    ]);
    final scan = await LocalCardReader(replay.call).scan();
    replay.verify();
    final result = scan.result!;
    expect(result.parsedCard.parserId, CardParserIds.lingnanTong);
    expect(result.parsedCard.info.applicationSerial, isNull);
    expect(result.parsedCard.info.balanceFen, 0);
    final szt = scan.applications.singleWhere((a) => a.appId == 'shenzhen');
    expect(szt.cardNumber, '1');
    expect(szt.balanceFen, 10);
  });

  for (final evidence in ['零余额', '仅扣款', '无读数']) {
    test('岭南通应用号全零时，CU 残片不遮住已读钱包 $evidence', () async {
      final replay = _Replay([
        _Step(_appy),
        _Step('00B0950046', '00' * 70),
        _Step.reject('00B2014416'),
        _Step(_ticl),
        _Step.reject('00B2014416'),
        if (evidence == '零余额')
          _Step('805C000204', '00000000')
        else
          _Step.reject('805C000204'),
        if (evidence == '仅扣款') ...[
          _Step('00B201C417', '0001000000000000640912345678901200001201083011'),
          _Step.reject('00B202C417'),
        ] else
          _Step.reject('00B201C417'),
        ..._beforeTuWallet().takeWhile((s) => s.command != _cuSelect),
        _Step(_cuSelect),
        _Step('00B095001E', '8698'),
        _Step.lost('805C000204'),
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      replay.verify();
      final result = scan.result!;
      expect(
        result.parsedCard.parserId,
        evidence == '无读数' ? CardParserIds.cityUnion : CardParserIds.lingnanTong,
      );
      expect(result.parsedCard.info.applicationSerial, isNull);
      expect(result.parsedCard.info.balanceFen, evidence == '零余额' ? 0 : null);
      expect(result.readResult.trips.length, evidence == '仅扣款' ? 1 : 0);
      expect(result.readResult.transportFailure, same(_tagLost));
      final cu = scan.applications.singleWhere((a) => a.appId == 'cu');
      expect(cu.transportFailure, same(_tagLost));
      expect(cu.balanceFen, isNull);
      expect((cu.payload! as ParsedCard).cityUnionFiles.single.rawHex, '86 98');
      final identity = CardIdentificationService(KnowledgeBase.empty());
      expect(identity.identify(result.parsedCard), isNull);
    });
  }

  test('CU 已读出独立公共信息时继续优先采用 CU', () async {
    final replay = _Replay([
      ..._lnt(),
      ..._beforeTuWallet().takeWhile((s) => s.command != _cuSelect),
      _Step(_cuSelect),
      _Step(
        '00B095001E',
        '869820000126000001022000112233445566778820240101203012310000',
      ),
      _Step.lost('805C000204'),
    ]);
    final scan = await LocalCardReader(replay.call).scan();
    replay.verify();
    expect(scan.result?.parsedCard.parserId, CardParserIds.cityUnion);
    expect(scan.result?.parsedCard.info.balanceFen, isNull);
    final local = scan.applications.singleWhere((a) => a.appId == 'lingnan');
    expect(local.balanceFen, 3840);
  });

  for (final balance in [null, 0]) {
    test('CU 序列号未写入且没有钱包读数时保留可存档的地方卡，余额=$balance', () async {
      const public = '869820000126000001022000FFFFFFFFFFFFFFFF20240101203012310000';
      final replay = _Replay([
        ..._lnt(),
        ..._beforeTuWallet().takeWhile((s) => s.command != _cuSelect),
        _Step(_cuSelect),
        _Step('00B095001E', public),
        if (balance == null)
          _Step.lost('805C000204')
        else ...[
          _Step('805C000204', '00000000'),
          _Step.lost('805C000104'),
        ],
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      replay.verify();
      final result = scan.result!;
      final cu = scan.applications.singleWhere((a) => a.appId == 'cu');
      final files = (cu.payload! as ParsedCard).cityUnionFiles;
      expect(files.single.rawHex.replaceAll(' ', ''), public);
      expect(cu.transportFailure, same(_tagLost));
      expect(cu.balanceFen, balance);
      expect(result.readResult.transportFailure, same(_tagLost));
      if (balance == null) {
        expect(result.parsedCard.parserId, CardParserIds.lingnanTong);
        _expectLnt(result.readResult);
        final identity = CardIdentificationService(KnowledgeBase.empty())
            .identify(result.parsedCard);
        expect(identity?.cardNumber, '9534635882');
      } else {
        expect(result.parsedCard.parserId, CardParserIds.cityUnion);
        expect(result.parsedCard.info.balanceFen, 0);
      }
    });
  }

  test('CU 只返回公共文件碎片时保留已读出的地方卡和断场证据', () async {
    final replay = _Replay([
      ..._lnt(),
      ..._beforeTuWallet().takeWhile((s) => s.command != _cuSelect),
      _Step(_cuSelect),
      _Step('00B095001E', '8698'),
      _Step.lost('805C000204'),
    ]);
    final scan = await LocalCardReader(replay.call).scan();
    replay.verify();
    final result = scan.result!;
    final card = result.parsedCard;
    expect(card.parserId, CardParserIds.lingnanTong);
    expect(card.info.applicationSerial, '9534635882');
    expect(card.info.balanceFen, 3840);
    _expectLnt(result.readResult);
    expect(result.readResult.transportFailure, same(_tagLost));
    final identified = CardIdentificationService(KnowledgeBase.empty())
        .identify(card);
    expect(identified?.cardNumber, '9534635882');
    final cu = scan.applications.singleWhere((a) => a.appId == 'cu');
    expect(cu.state, ApplicationProbeState.partial);
    expect(cu.transportFailure, same(_tagLost));
    final evidence = cu.payload! as ParsedCard;
    expect(evidence.cityUnionFiles.single.rawHex.replaceAll(' ', ''), '8698');
  });

  test('交通联合主应用缺少有效期时不采用岭南通副钱包日期', () async {
    final replay = _Replay([
      ..._lnt(),
      ..._beforeTuWallet(),
      ..._tu(expiry: '00000000'),
    ]);
    final result = (await LocalCardReader(replay.call).read())!;
    final card = result.parsedCard;
    expect(card.parserId, CardParserIds.lingnanTunion);
    expect(card.localCard?.info.expiryDate, DateTime.utc(2034, 12, 31));
    expect(card.expiryDate, isNull);
    replay.verify();
  });
  for (final shenzhen in [false, true]) {
    final product = shenzhen ? '深圳通' : '岭南通';
    test('$product双应用逐应用探测区分 TU 地铁出站与地方钱包流水', () async {
      final replay = _Replay([
        if (shenzhen) ..._rejectAppy() else ..._lnt(fare: realFares[4]),
        for (final step in _beforeTuWallet())
          if (shenzhen && step.command == '00A40400075041592E535A54') ...[
            _Step(step.command),
            _Step.reject('00B0950020'),
            _Step('805C000204', '00003039'),
            _Step(
              '00B201C400',
              '00020000000000012C0900123456789020261031123456',
            ),
            _Step.reject('00B202C400'),
          ] else
            step,
        ..._tu(
          serial: shenzhen ? '00310487040000000001' : _serial,
          metroExit: true,
        ),
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      final card = scan.result!.parsedCard;
      final view = ScanPresentation(
        TransitReadOutcome(card, applications: scan.applications),
        KnowledgeBase.empty(),
      );
      final trip = view.analysis!.trips.single;
      expect(
        card.parserId,
        shenzhen ? CardParserIds.shenzhenTunion : CardParserIds.lingnanTunion,
      );
      expect(trip.rideStatusName, '出站');
      expect(trip.appTypeName, '城市轨道交通');
      expect(trip.cityCode, '5840');
      expect(trip.amountFen, 200);
      final app = scan.applications.singleWhere(
        (a) => a.appId == (shenzhen ? 'shenzhen' : 'lingnan'),
      );
      final wallet =
          ApplicationEvidence.tryParse(app.toJson())!.payload! as ReadResult;
      final local = describeLocalTrip(
        wallet.trips.single,
        profile: localTripProfileOf({'profile': app.appId}),
        currencySymbol: '¥',
      );
      expect(local.mode, shenzhen ? TripModeFilter.other : TripModeFilter.rail);
      expect(wallet.trips.single.balanceDelta, shenzhen ? -300 : -600);
      replay.verify();
    });
  }

  test('地方卡续帧要求校正长度时不重发余额、交易或选卡指令', () async {
    const fare = '0001000000000000640912345678901200001201083011';
    for (final rejected in [false, true]) {
      final replay = _Replay([
        if (rejected) ...[
          _Step.raw(_appy, '6F0A84086110'),
          _Step.raw('00C0000010', '6C08'),
          _Step('00C0000008', '5041592E41505059'),
        ] else
          _Step(_appy),
        _Step('00B0950046', '${'00' * 11}0000000123${'00' * 54}'),
        _Step.reject('00B2014416'),
        _Step(_ticl),
        _Step.reject('00B2014416'),
        _Step.raw('805C000204', '00006110'),
        _Step.raw('80C0000010', '6C02'),
        if (rejected)
          _Step.raw('80C0000002', '6C03')
        else
          _Step('80C0000002', '01F4'),
        _Step.raw('00B201C417', '${fare.substring(0, 34)}6110'),
        _Step.raw('00C0000010', '6700'),
        _Step('00C0000000', fare.substring(34)),
        _Step.reject('00B202C417'),
        ..._beforeTuWallet(),
        ..._rejectTuWallet(),
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      expect(replay.commands, isNot(contains('805C000202')));
      replay.verify();
      expect(scan.result!.readResult.info.cardNumber, '0000000123');
      final wallet = scan.applications.singleWhere((a) => a.appId == 'lingnan');
      expect(wallet.balanceFen, rejected ? null : 500);
      expect(wallet.readSucceeded, !rejected);
      expect(wallet.trips.single.rawBody, _bytes(fare));
      expect(wallet.trips.single.balanceDelta, -100);
    }
  });

  test('TICL-only purse has a balance and no APPY identity', () async {
    final replay = _Replay([
      ..._rejectAppy().take(2),
      _Step(_ticl),
      _Step.reject('00B2014416'),
      _Step('805C000204', '0000012C'),
      _Step.lost('00B201C417'),
    ]);
    final scan = await LocalCardReader(replay.call).scan();
    final wallet = scan.applications.singleWhere((a) => a.appId == 'lingnan');
    expect(wallet.balanceFen, 300);
    expect(wallet.cardNumber, isNull);
    expect(wallet.state, ApplicationProbeState.partial);
    expect(
      scan.applications.singleWhere((a) => a.appId == 'lingnan_appy').state,
      ApplicationProbeState.selectRejected,
    );
    expect(scan.result!.parsedCard.info.applicationSerial, isNull);
    expect(scan.result!.parsedCard.info.balanceFen, 300);
    replay.verify();
  });

  test(
    'loss selecting TICL preserves only the confirmed APPY identity',
    () async {
      final replay = _Replay([..._lnt().take(3), _Step.lost(_ticl)]);
      final scan = await LocalCardReader(replay.call).scan();
      final appy = scan.applications.singleWhere(
        (a) => a.appId == 'lingnan_appy',
      );
      final ticl = scan.applications.singleWhere((a) => a.appId == 'lingnan');
      expect(appy.state, ApplicationProbeState.readSucceeded);
      expect(appy.cardNumber, '9534635882');
      expect(appy.balanceFen, isNull);
      expect(ticl.state, ApplicationProbeState.failed);
      expect(ticl.confirmed, isFalse);
      expect(scan.result!.parsedCard.info.applicationSerial, '9534635882');
      expect(scan.result!.parsedCard.info.balanceFen, isNull);
      replay.verify();
    },
  );

  test(
    'Shenzhen TU summary uses PAY.SZT even when both Lingnan directories exist',
    () async {
      final beforeTu = _beforeTuWallet();
      final sztIndex = beforeTu.indexWhere(
        (s) => s.command == '00A40400075041592E535A54',
      );
      final replay = _Replay([
        ..._lnt(),
        ...beforeTu.take(sztIndex),
        _Step('00A40400075041592E535A54'),
        _Step.reject('00B0950020'),
        _Step('805C000204', '0000000A'),
        _Step.reject('00B201C400'),
        ...beforeTu.skip(sztIndex + 1),
        ..._tu(serial: '00310487049534635882'),
      ]);
      final result = (await LocalCardReader(replay.call).scan()).result!;
      expect(result.parsedCard.parserId, CardParserIds.shenzhenTunion);
      expect(result.parsedCard.localCard!.info.isSZT, isTrue);
      expect(result.parsedCard.localCard!.info.observedBalance, 10);
      expect(
        result.applications.singleWhere((a) => a.appId == 'lingnan').balanceFen,
        3840,
      );
      replay.verify();
    },
  );

  test('岭南通单槽超长响应不能重复计费或把空钱包当成已读流水', () async {
    const fare = '0001000000000000640912345678901200001201083011';
    for (final hasDebit in [true, false]) {
      final raw = hasDebit ? fare * 2 : '${fare}FF';
      final slot = hasDebit ? 2 : 1;
      final replay = _Replay([
        ..._rejectAppy().take(2),
        _Step(_ticl),
        _Step.reject('00B2014416'),
        if (hasDebit) ...[
          _Step('805C000204', '0000012C'),
          _Step('00B201C417', fare),
        ] else
          _Step.reject('805C000204'),
        _Step('00B20${slot}C417', raw),
        ..._beforeTuWallet().takeWhile((s) => s.command != _cuSelect),
        _Step(_cuSelect),
        _Step('00B095001E', '8698'),
        _Step.lost('805C000204'),
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      final wallet = scan.applications.singleWhere((a) => a.appId == 'lingnan');
      expect(wallet.trips.map((r) => r.balanceDelta), hasDebit ? [-100] : []);
      replay.verify();
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.readError, contains('长度 ${raw.length ~/ 2}'));
      final restored = ApplicationEvidence.tryParse(wallet.toJson())!;
      final malformed = restored.records.singleWhere((r) => r.hasError);
      expect(malformed.recordNumber, slot);
      expect(malformed.rawBody, _bytes(raw));
      expect(malformed.type, 0);
      expect(
        scan.result!.parsedCard.parserId,
        hasDebit ? CardParserIds.lingnanTong : CardParserIds.cityUnion,
      );
    }
  });

  test('岭南通非空短槽后继续读取，空响应、拒绝或第 30 槽结束文件', () async {
    const fare = '0001000000000000640912345678901200001201083011';
    for (final end in ['空响应', '拒绝', '满30槽']) {
      final short = fare.substring(0, end == '空响应' ? 2 : 44);
      final replay = _Replay([
        ..._rejectAppy().take(2),
        _Step(_ticl),
        _Step.reject('00B2014416'),
        _Step('805C000204', '0000012C'),
        _Step('00B201C417', short),
        _Step('00B202C417', fare),
        if (end == '满30槽')
          for (var n = 3; n <= 30; n++)
            _Step(
              '00B2${_hex([n])}C417',
              n == 30 ? fare.replaceFirst('0001', '0002') : '00' * 23,
            )
        else if (end == '空响应')
          _Step('00B203C417')
        else
          _Step.reject('00B203C417'),
        ..._beforeTuWallet(),
        ..._rejectTuWallet(),
      ]);
      final scan = await LocalCardReader(replay.call).scan();
      final wallet = scan.applications.singleWhere((a) => a.appId == 'lingnan');
      expect(wallet.trips.map((r) => r.recordNumber), [
        2,
        if (end == '满30槽') 30,
      ]);
      replay.verify();
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.readError, contains('长度 ${short.length ~/ 2}'));
      expect(
        wallet.records.singleWhere((r) => r.hasError).rawBody,
        _bytes(short),
      );
      expect(wallet.balanceFen, 300);
      expect(
        scan.result!.readResult.extras.slots['lnt.transactions'],
        hasLength(wallet.recordCount),
      );
    }
  });

  test('岭南通跳过全 FF 和全零空槽，原槽位的零额进站和真实扣款仍保留', () async {
    final replay = _Replay([
      ..._lnt(fare: 'FF' * 23).take(6),
      _Step('00B202C417', realFares.first),
      _Step('00B203C417', '00' * 23),
      _Step('00B204C417', realFares[5]),
      _Step.reject('00B205C417'),
      ..._beforeTuWallet(),
      ..._tu(),
    ]);
    final result = (await LocalCardReader(replay.call).read())!;
    _expectTu(result, _serial);
    final wallet = result.parsedCard.localCard!;
    final trips = _trips(wallet);
    expect(trips.map((r) => r.balanceDelta), [-100, 0]);
    expect(trips.map((r) => r.recordNumber), [2, 4]);
    expect(trips.last.rawBody, _bytes(realFares[5]));
    expect(wallet.extras.slots['lnt.transactions'], hasLength(2));
    replay.verify();
  });

  test('stateful card locks APPY/TICL after MF or TU selection; early LNT survives', () async {
    final replay = _Replay([..._lnt(), ..._beforeTuWallet(), ..._tu()]);
    var locked = false;
    Future<List<int>> call(List<int> command) async {
      final hex = _hex(command);
      if (hex == _mf || hex == _tuSelect) {
        locked = true;
      }
      if (locked &&
          (hex.startsWith(_appy.substring(0, 26)) ||
              hex.startsWith(_ticl.substring(0, 26)))) {
        return _bytes('6A82');
      }
      return replay.call(command);
    }

    final result = (await LocalCardReader(call).read())!;
    _expectLnt(result.parsedCard.localCard!);
    _expectTu(result, _serial);
    replay.verify();
    // The same state rejects the former post-TU SELECT order.
    expect(await call(_bytes(_appy)), _bytes('6A82'));
    expect(await call(_bytes(_ticl)), _bytes('6A82'));
  });

  test(
    'Case 4 APPY status rejection permits exactly one Case 3 fallback',
    () async {
      final replay = _Replay([
        _Step.reject(_appy),
        _Step(_appy.substring(0, _appy.length - 2)),
        ..._lnt().skip(1),
        ..._beforeTuWallet(),
        ..._tu(),
      ]);
      final result = (await LocalCardReader(replay.call).read())!;
      _expectLnt(result.parsedCard.localCard!);
      final evidence =
          result.parsedCard.localCard!.extras.slots['lnt.appySelect'] as List;
      expect(evidence[0]['statusWord'], 0x6A82);
      expect(evidence[1]['selected'], isTrue);
      replay.verify();
    },
  );

  test('TICL status fallback succeeds once without reselecting APPY', () async {
    final lnt = _lnt();
    final replay = _Replay([
      ...lnt.take(3),
      _Step.reject(_ticl),
      _Step(_ticl.substring(0, _ticl.length - 2)),
      ...lnt.skip(4),
      ..._beforeTuWallet(),
      ..._tu(),
    ]);
    final result = (await LocalCardReader(replay.call).read())!;
    _expectLnt(result.parsedCard.localCard!);
    expect(
      result.parsedCard.localCard!.extras.slots['lnt.ticlConfirmed'],
      isTrue,
    );
    replay.verify();
  });

  for (final serial in ['00310000000000000001', '00310477000000000001']) {
    test(
      'confirmed LNT with non-target TU $serial never mixes Shanghai/CU',
      () async {
        final replay = _Replay([
          ..._lnt(),
          ..._beforeTuWallet(),
          ..._tu(serial: serial),
        ]);
        final result = (await LocalCardReader(replay.call).read())!;
        expect(result.parsedCard.parserId, CardParserIds.tunion);
        _expectTu(result, serial);
        _expectLnt(result.parsedCard.localCard!);
        expect(
          result.applications.where((a) => a.confirmed).map((a) => a.appId),
          ['lingnan_appy', 'lingnan', 'tu'],
        );
        replay.verify();
      },
    );
  }

  for (final prefix in ['31048703', '31048709', '31048710', '31048724']) {
    test(
      'confirmed TU $prefix probes APP Y once and isolates both applications',
      () async {
        final serial = '00${prefix}9534635882';
        final replay = _Replay([
          ..._lnt(),
          ..._beforeTuWallet(),
          ..._tu(serial: serial),
        ]);
        final result = (await LocalCardReader(replay.call).read())!;
        expect(result.parsedCard.parserId, CardParserIds.lingnanTunion);
        _expectTu(result, serial);
        final local = result.parsedCard.localCard!;
        _expectLnt(local);
        expect(local.extras.slots['lnt.appyConfirmed'], isTrue);
        expect(result.readResult.readError, isNull);
        expect(local.readError, isNull);
        replay.verify();
      },
    );
  }

  for (final serial in [
    '00310000000000000001',
    '00310487019534635882',
    '00310487999534635882',
  ]) {
    test(
      'ordinary TU $serial is read after the local wallets and CU reject',
      () async {
        final replay = _Replay([
          ..._rejectAppy(),
          ..._beforeTuWallet(),
          ..._tu(serial: serial),
        ]);
        final result = (await LocalCardReader(replay.call).read())!;
        expect(result.parsedCard.parserId, CardParserIds.tunion);
        expect(result.parsedCard.localCard, isNull);
        _expectTu(result, serial);
        ApplicationEvidence ev(String id) =>
            result.applications.firstWhere((a) => a.appId == id);
        expect(ev('cu').state, ApplicationProbeState.selectRejected);
        expect(ev('macau').state, ApplicationProbeState.selectRejected);
        replay.verify();
      },
    );
  }

  test('Shanghai TU uses the same physical sequence as ordinary TU', () async {
    final replay = _Replay([
      ..._rejectAppy(),
      ..._beforeTuWallet(),
      ..._tu(serial: '00310477000000000001'),
    ]);
    final result = (await LocalCardReader(replay.call).read())!;
    expect(result.parsedCard.parserId, CardParserIds.tunion);
    expect(
      result.applications.singleWhere((a) => a.appId == 'tu').confirmed,
      isTrue,
    );
    expect(result.parsedCard.localCard, isNull);
    expect(replay.commands.where((c) => c == _appy), hasLength(1));
    replay.verify();
  });

  for (final transportError in [false, true]) {
    test(
      'APPY rejection leaves TU as the confirmed application (transport=$transportError)',
      () async {
        final replay = _Replay([
          if (transportError) _Step.lost(_appy) else ..._rejectAppy(),
          if (!transportError) ...[..._beforeTuWallet(), ..._tu()],
        ]);
        if (transportError) {
          await expectLater(
            LocalCardReader(replay.call).read(),
            throwsA(isA<ApduTransportException>()),
          );
          replay.verify();
          return;
        }
        final result = (await LocalCardReader(replay.call).read())!;
        _expectTu(result, _serial);
        expect(result.parsedCard.parserId, CardParserIds.tunion);
        expect(result.parsedCard.localCard, isNull);
        expect(
          result.applications.where((a) => a.appId == 'tu').single.confirmed,
          isTrue,
        );
        expect(
          result.readResult.transportFailure,
          transportError ? same(_tagLost) : isNull,
        );
        replay.verify();
      },
    );
  }

  test(
    'loss during the final TU probe preserves both TU and LNT with no further I/O',
    () async {
      final replay = _Replay([
        ..._lnt(),
        ..._beforeTuWallet(),
        ..._tu().takeWhile((step) => step.command != '00B201D400'),
        _Step.lost('00B201D400'),
      ]);
      final result = (await LocalCardReader(replay.call).read())!;
      _expectTu(result, _serial);
      final local = result.parsedCard.localCard!;
      _expectLnt(local);
      expect(local.transportFailure, isNull);
      expect(local.readError, isNull);
      expect(result.readResult.transportFailure, same(_tagLost));
      expect(result.readResult.readError, isA<ApduTransportException>());
      replay.verify();
    },
  );

  for (final lost in [false, true]) {
    test(
      'no TU: local LNT retains observed balance without legacy rebuild (lost=$lost)',
      () async {
        final replay = _Replay([
          ..._lnt(lost: lost),
          if (!lost) ...[..._beforeTuWallet(), ..._rejectTuWallet()],
        ]);
        final result = (await LocalCardReader(replay.call).read())!;
        expect(result.parsedCard.parserId, CardParserIds.lingnanTong);
        expect(result.parsedCard.info.applicationSerial, '9534635882');
        expect(result.parsedCard.info.balanceFen, 3840);
        expect(result.parsedCard.localCard, same(result.readResult));
        _expectLnt(result.readResult);
        expect(
          result.readResult.transportFailure,
          lost ? same(_tagLost) : isNull,
        );
        replay.verify();
      },
    );
  }

  test(
    'archive uses the same stable TU fingerprint regardless of LNT outcome',
    () async {
      final service = CardIdentificationService(KnowledgeBase.empty());
      final fingerprints = <String>[];
      for (final appyConfirmed in [false, true]) {
        final suffix = appyConfirmed ? _lnt() : _rejectAppy();
        final replay = _Replay([...suffix, ..._beforeTuWallet(), ..._tu()]);
        final card = (await LocalCardReader(replay.call).read())!.parsedCard;
        final identified = service.identify(card)!;
        expect(
          identified.identity.cardType,
          appyConfirmed ? CardTypes.lingnanTunion : CardTypes.chinaTunion,
        );
        expect(identified.cardNumber, '310487039534635882');
        fingerprints.add(identified.fingerprint);
        replay.verify();
      }
      expect(fingerprints.toSet(), {
        'tunion:0200290012345678:310487039534635882',
      });
    },
  );
}
