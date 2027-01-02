import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart'
    show kTripParseVersion;
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

// Reuse the real attachment bytes, not the permissive transport in that test.
import 'lingnan_tong_test.dart' show realInfo, realFares;
import 'support/archive_captures.dart';
import 'support/archive_field_round_trip.dart';
import 'support/archive_fixtures.dart';
import 'support/hex_fixture.dart';
import 'support/local_wallet_fixture.dart';
import 'support/local_wallet_recovery.dart';
import 'support/trip_archive_replay.dart';

const _mf = '00A40000023F0000';
const _tuSelect = '00A4040008A00000063201010500';
const _tuCashSelect = '00A4040008A00000063201010600';
const _cuSelect = '00A4040009A0000000038698070100';
const _appy = '00A40400085041592E4150505900';
const _ticl = '00A40400085041592E5449434C00';
const _szt = '00A40400075041592E535A54';
const _debit = '0001000000000000640912345678901200001201083011';

List<_Step> _rejectSelect(String command) => [
  _Step.reject(command),
  _Step.reject(command.substring(0, command.length - 2)),
];

List<_Step> _rejectAppy() => [..._rejectSelect(_appy), ..._rejectSelect(_ticl)];

List<_Step> _ticlOnly() => [
  ..._rejectSelect(_appy),
  _Step(_ticl),
  _Step.reject('00B2014416'),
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
    final command = toHex(apdu);
    commands.add(command);
    if (stopped) callsAfterFailure++;
    expect(cursor, lessThan(steps.length), reason: 'Extra APDU $command');
    final step = steps[cursor++];
    expect(command, step.command, reason: 'APDU #$cursor');
    if (step.response == null) {
      stopped = true;
      throw _tagLost;
    }
    return fromHex(step.response!);
  }

  LocalCardReader get reader => LocalCardReader(call);

  void verify() {
    expect(cursor, steps.length, reason: 'Transcript must be exhausted');
    expect(callsAfterFailure, 0);
    expect(commands, steps.map((s) => s.command).toList());
  }
}

Future<IsoDepScan> _scanVerified(List<_Step> steps) async {
  final replay = _Replay(steps);
  final scan = await replay.reader.scan();
  replay.verify();
  return scan;
}

List<_Step> _throughTu({
  String serial = _serial,
  String expiry = '20291231',
  bool metroExit = false,
  String? processBulk,
  bool confirmExit = true,
  List<_Step>? shenzhen,
}) => [
  ..._beforeCu(shenzhen: shenzhen),
  ..._rejectCu(),
  _Step(_mf),
  _Step(_tuSelect),
  _Step('00B0950000', tuPublicFile(serial, expiry: expiry)),
  _Step('00B0960000', toHex(List<int>.filled(55, 0)..[0] = 1)),
  _Step('00B0970000', toHex(List<int>.filled(60, 0)..[6] = 0x31)),
  _Step('805C000204', '00002710'),
  _Step('00B201C500', metroExit ? _tuCompositeFare : _tuFare),
  _Step.reject('00B202C400'),
  _Step.reject('00B201D400'),
  _Step.reject('00B201D500'),
  if (processBulk == null)
    _Step.reject('00B201F500')
  else
    _Step('00B201F500', processBulk),
  if (metroExit && confirmExit) ...[
    _Step('00B201F400', _tuMetroExit),
    _Step.reject('00B202F400'),
  ] else
    _Step.reject('00B201F400'),
  // This fixture's public issuer is 2900, even for a 3100 management
  // city. Optional Shanghai reads must stay inside the selected TU AID.
  _Step.reject('00B2028410'),
  _Step.reject('00B2028C10'),
  _Step.reject('00B2018C10'),
  _Step.reject('00B204A410'),
  _Step.reject('00B205A410'),
  _Step.reject('00B2013C10'),
  _Step.reject(_tuCashSelect),
];

List<_Step> _lnt({bool lost = false, String? fare, String info = realInfo}) => [
  _Step(_appy),
  _Step('00B0950046', info),
  _Step('00B2014416', '18140024080100000000000000000000000000000000'),
  _Step(_ticl),
  _Step('805C000204', '00000F00'),
  _Step('00B201C417', fare ?? realFares.first),
  if (lost) _Step.lost('00B202C417') else _Step.reject('00B202C417'),
];

List<_Step> _rejectCu() => [
  _Step.reject(_cuSelect),
  _Step.reject('00A4040009A00000000386980701'),
  _Step.reject('80A4040009A0000000038698070100'),
  _Step.reject('80A4040009A00000000386980701'),
];

List<_Step> _tenFenSzt({bool hasNumber = true}) => [
  if (hasNumber)
    _Step('00B0950020', '${'00' * 16}01000000${'00' * 12}')
  else
    _Step.reject('00B0950020'),
  _Step('805C000204', '0000000A'),
  _Step.reject('00B201C400'),
];

List<_Step> _beforeCu({List<_Step>? shenzhen}) => [
  _Step.reject('00A404000AB0C4C3C5CDA8C7AEB0FC00'),
  if (shenzhen == null) _Step.reject(_szt) else ...[_Step(_szt), ...shenzhen],
  _Step.reject('00A40000023F00'), // Wuhan MF
  _Step.reject('00A40400094150312E5748435443'), // AP1.WHCTC by name
  _Step.reject('00A40000023F00'), // Beijing MF
  _Step.reject('00A40000021001'), // DF 1001
  _Step.reject('00A404001091560000144D4F542E424D4143303031'), // MOT.BMAC001
  _Step.reject('00A404000B535558494E2E4444463031'),
  _Step.reject('00A4040008535A504B5F5A5959'),
  _Step.reject('00A404000DD156000015B9ABB9B2D3A6D3C3'),
  _Step(_mf),
];

const _unwrittenCu =
    '869820000126000001022000FFFFFFFFFFFFFFFF20240101203012310000';

List<_Step> _cuLoss({
  String public = '8698',
  List<_Step>? shenzhen,
  bool zeroBalance = false,
}) => [
  ..._beforeCu(shenzhen: shenzhen),
  _Step(_cuSelect),
  _Step('00B095001E', public),
  if (zeroBalance) ...[
    _Step('805C000204', '00000000'),
    _Step.lost('805C000104'),
  ] else
    _Step.lost('805C000204'),
];

List<_Step> _throughRejectedTu({List<_Step>? shenzhen}) => [
  ..._beforeCu(shenzhen: shenzhen),
  ..._rejectCu(),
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
  expect(outcome.applications.singleApp('tu').confirmed, isTrue);
}

void _expectLnt(ReadResult local) {
  expect(local.info.isLNT, isTrue);
  expect(local.info.cardNumber, '9534635882');
  expect(local.info.issuerCode, '01015100');
  expect(local.info.observedBalance, 3840);
  final fare = _trips(local).single;
  expect(fare.rawBody, fromHex(realFares.first));
  expect(fare.balanceDelta, -100);
  expect(fare.balanceAfter, 0, reason: 'No legacy balance reconstruction');
  expect(fare.cityCode, 0);
  expect(fare.timestamp, DateTime.utc(2024, 10, 27, 21, 13));
}

IdentifiedCard? _identify(ParsedCard card) =>
    CardIdentificationService(KnowledgeBase.empty()).identify(card);

final _appyInfo = '${'01' * 11}0000123456${'00' * 32}01015100';

Future<String> _captureLingnan(
  String info, {
  String serial = '00310487030000123456',
  bool secondSlot = false,
  bool rejectTicl = false,
}) async {
  final scan = await _scanVerified([
    if (rejectTicl) ...[
      ..._lnt(info: info).take(3),
      ..._rejectSelect(_ticl),
    ] else ...[
      ..._lnt(info: info, fare: _debit).take(6),
      if (secondSlot) _Step('00B202C417', _debit),
      _Step.reject(secondSlot ? '00B203C417' : '00B202C417'),
    ],
    ..._throughTu(serial: serial),
  ]);
  final card = scan.result!.parsedCard;
  expect(card.parserId, CardParserIds.lingnanTunion);
  return withStagedTrips(
    ScanPresentation(
      TransitReadOutcome(card, applications: scan.applications),
      KnowledgeBase.empty(),
    ),
    'scan-${info.length}-$rejectTicl',
    DateTime.utc(2026, 12, 5),
    inspect: (payload, _) => payload,
  );
}

ArchiveHistoryResult _lingnanHistory(List<String> snapshots) =>
    historyFromCaptures(
      savedCardFixture(cardType: CardTypes.lingnanTunion),
      snapshots,
      versionAt: (_) => kTripParseVersion,
    );

void main() {
  test('恢复岭南通地方钱包核对前导零原卡号和发卡方，忽略同卡深圳通', () async {
    final scan = await _scanVerified([
      ..._lnt(info: _appyInfo, fare: _debit),
      ..._throughRejectedTu(shenzhen: _tenFenSzt()),
    ]);
    expectLocalWalletRecovery(
      scan,
      fingerprint: 'lingnan_tong:01015100:0000123456',
    );
  });

  test('岭南通双应用 APPY 短读后重读同一 TICL 扣款，卡包和字段导回仅计一次', () async {
    final full = await _captureLingnan(_appyInfo);
    final short = await _captureLingnan('0102');
    for (final captures in [
      [full, short],
      [short, full],
    ]) {
      final history = _lingnanHistory(captures);
      final before = savedRecordFields(history);
      expect(history.batches, hasLength(2));
      expect(
        history.batches.map((batch) {
          final wallet = batch.decoded.snapshot!.extensions['lingnanTong'];
          return (wallet as Map)['cardNumber'];
        }),
        unorderedEquals(['0000123456', '']),
      );
      // One TU debit of 200 fen and one TICL debit of 100 fen.
      expect(projectGalleryArchiveSpending(history).total, 300);
      expect(history.localCardRecords, hasLength(1));
      expect(
        projectArchiveRecords([history]).map((row) => row['amount']),
        unorderedEquals(['-2.00', '-1.00']),
      );
      expectPreservedCaptures(history, captures, before);
    }
    final imported = await reimportArchiveFields(
      short,
      previousSnapshots: [full],
    );
    expect(projectGalleryArchiveSpending(imported).total, 300);
  });

  test('岭南通 TICL 拒绝选卡的空批次不让已核实的扣款重新计费', () async {
    final full = await _captureLingnan(_appyInfo);
    final short = await _captureLingnan('0102');
    final rejected = await _captureLingnan(_appyInfo, rejectTicl: true);
    final empty = _lingnanHistory([rejected]);
    expect(empty.localCardRecords, isEmpty);
    expect(projectGalleryArchiveSpending(empty).total, 200);
    for (var index = 0; index <= 2; index++) {
      final captures = [full, short]..insert(index, rejected);
      final history = _lingnanHistory(captures);
      expect(history.batches, hasLength(3));
      expect(projectGalleryArchiveSpending(history).total, 300);
      expect(history.localCardRecords, hasLength(1));
      expect(
        projectArchiveRecords([history]).map((row) => row['amount']),
        unorderedEquals(['-2.00', '-1.00']),
      );
    }
    final imported = await reimportArchiveFields(
      rejected,
      previousSnapshots: [full, short],
    );
    expect(projectGalleryArchiveSpending(imported).total, 300);
  });

  test('岭南通 TICL 拒绝选卡时仍核对 APPY 和 TU 身份，含扣款的未确认批次不合并', () async {
    final full = await _captureLingnan(_appyInfo);
    final short = await _captureLingnan('0102');
    final otherAppy = await _captureLingnan(
      _appyInfo.replaceRange(30, 32, '98'),
      rejectTicl: true,
    );
    final otherTu = await _captureLingnan(
      _appyInfo,
      serial: '00310487030000123457',
      rejectTicl: true,
    );
    for (final rejected in [otherAppy, otherTu]) {
      final history = _lingnanHistory([full, short, rejected]);
      expect(history.localCardRecords, hasLength(2));
    }
    final unconfirmed =
        jsonDecode(await _captureLingnan(_appyInfo, rejectTicl: true)) as Map;
    final wallet = jsonDecode(full)['lingnanTong'] as Map;
    unconfirmed['lingnanTong']['records'] = wallet['records'];
    final history = _lingnanHistory([short, jsonEncode(unconfirmed)]);
    expect(history.localCardRecords, hasLength(2));
  });

  test('岭南通短读仅识别出部分卡号时，保留同批两个独立 TICL 槽位', () async {
    final history = _lingnanHistory([
      await _captureLingnan(_appyInfo),
      await _captureLingnan(_appyInfo.substring(0, 30), secondSlot: true),
    ]);
    expect(history.localCardRecords, hasLength(2));
    expect(projectGalleryArchiveSpending(history).total, 400);
  });

  test('岭南通 APPY 部分卡号冲突、钱包不唯一或 TU 不同不合并扣款', () async {
    final full = await _captureLingnan(_appyInfo);
    final prefix = _appyInfo.substring(0, 30);
    final conflict = await _captureLingnan(prefix.replaceRange(28, 30, '99'));
    final short = await _captureLingnan(prefix);
    final other = await _captureLingnan(_appyInfo.replaceRange(30, 32, '98'));
    final otherTu = await _captureLingnan(
      prefix,
      serial: '00310487030000123457',
    );
    for (final captures in [
      [full, conflict],
      [full, otherTu],
      [full, short, other],
    ]) {
      expect(
        _lingnanHistory(captures).localCardRecords,
        hasLength(captures.length),
      );
    }
  });

  test('岭南通短读缺失或冲突的逐应用身份不能用相同原文补足', () async {
    final full = await _captureLingnan(_appyInfo);
    final short = await _captureLingnan('0102');
    for (final field in [
      'tu',
      'lingnan',
      'lingnan_appy',
      'serial',
      'aid',
      'number',
      'appyRaw',
      'appyNumber',
      'walletRaw',
      'ticlConfirmed',
      'ticlCurrency',
    ]) {
      final data = jsonDecode(short) as Map;
      final apps = (data['applicationEvidence'] as List).cast<Map>();
      Map app(String id) => apps.singleWhere((a) => a['appId'] == id);
      final wallet = data['lingnanTong']['observations'] as Map;
      switch (field) {
        case 'serial':
          (data['recordProvenance'] as Map).remove('rawApplicationSerial');
        case 'aid':
          data['context']['applicationId'] = 'A000000632010106';
        case 'number':
          app('tu')['cardNumber'] = '310487030000123457';
        case 'appyRaw':
          app('lingnan_appy')['payload'].remove('rawInfo');
        case 'appyNumber':
          app('lingnan_appy')['cardNumber'] = '0000123457';
        case 'walletRaw':
          wallet['lnt.infoRaw'] = [1, 3];
        case 'ticlConfirmed':
          wallet['lnt.ticlConfirmed'] = false;
        case 'ticlCurrency':
          app('lingnan')['payload']['currencyCode'] = 'MOP';
        default:
          app(field)['confirmed'] = false;
      }
      expect(
        _lingnanHistory([full, jsonEncode(data)]).localCardRecords,
        hasLength(2),
        reason: field,
      );
    }
  });

  for (final wrapped in [false, true]) {
    for (final confirmed in [false, true]) {
      test('TU 过程文件尾段不全时保留完整出站且只配对一次 模板=$wrapped 复核=$confirmed', () async {
        final record = wrapped ? '7030$_tuMetroExit' : _tuMetroExit;
        final bulk = '$record${record.substring(0, 12)}';
        final scan = await _scanVerified([
          ..._rejectAppy(),
          ..._throughTu(
            metroExit: true,
            processBulk: bulk,
            confirmExit: confirmed,
          ),
        ]);
        final card = scan.result!.parsedCard;
        final process = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
        final trips = process.where((r) => r.trip != null);
        expect(trips, hasLength(1));
        expect(trips.single.recordNumberIsReliable, confirmed);
        expect(
          process.where((r) => r.recordNumber == 0).single.raw,
          fromHex(bulk),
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
      final scan = await _scanVerified([
        ..._lnt(info: body),
        ..._throughRejectedTu(),
      ]);
      final appy = scan.applications.singleApp('lingnan_appy');
      expect(appy.cardNumber, expected);
      expect(appy.readSucceeded, expected != null);
      expect(appy.records[1].response, fromHex('${body}9000'));
      final result = scan.result!;
      expect(result.parsedCard.info.applicationSerial, expected);
      expect(result.readResult.info.observedBalance, 3840);
      expect(result.readResult.trips.single.balanceDelta, -100);
      final identity = _identify(result.parsedCard);
      expect(identity?.cardNumber, expected);
    });
  }

  for (final cuFragment in [false, true]) {
    test('先选中的空地方应用不遮住后续有卡号和余额的钱包 CU 残片=$cuFragment', () async {
      final scan = await _scanVerified([
        _Step(_appy),
        _Step('00B0950046', '0102'),
        _Step.reject('00B2014416'),
        ..._rejectSelect(_ticl),
        if (cuFragment)
          ..._cuLoss(public: _unwrittenCu, shenzhen: _tenFenSzt())
        else
          ..._throughRejectedTu(shenzhen: _tenFenSzt()),
      ]);
      final result = scan.result!;
      final appy = scan.applications.singleApp('lingnan_appy');
      expect(appy.state, ApplicationProbeState.partial);
      expect(appy.cardNumber, isNull);
      expect(appy.records.last.response, fromHex('01029000'));
      final card = result.parsedCard;
      expect(card.parserId, CardParserIds.localCard);
      expect(card.info.balanceFen, 10);
      expect(result.readResult.info.isSZT, isTrue);
      expect(
        result.readResult.transportFailure,
        cuFragment ? same(_tagLost) : isNull,
      );
      final identity = _identify(card);
      expect(identity?.fingerprint, 'local_card::1');
    });
  }

  test('地方钱包已经读到零余额时仍按探测顺序展示，不借后续应用的卡号', () async {
    final scan = await _scanVerified([
      ..._ticlOnly(),
      _Step('805C000204', '00000000'),
      _Step.reject('00B201C417'),
      ..._throughRejectedTu(shenzhen: _tenFenSzt()),
    ]);
    final result = scan.result!;
    expect(result.parsedCard.parserId, CardParserIds.lingnanTong);
    expect(result.parsedCard.info.applicationSerial, isNull);
    expect(result.parsedCard.info.balanceFen, 0);
    final szt = scan.applications.singleApp('shenzhen');
    expect(szt.cardNumber, '1');
    expect(szt.balanceFen, 10);
  });

  for (final evidence in ['零余额', '仅扣款', '无读数']) {
    test('岭南通应用号全零时，CU 残片不遮住已读钱包 $evidence', () async {
      final scan = await _scanVerified([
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
          _Step('00B201C417', _debit),
          _Step.reject('00B202C417'),
        ] else
          _Step.reject('00B201C417'),
        ..._cuLoss(),
      ]);
      final result = scan.result!;
      expect(
        result.parsedCard.parserId,
        evidence == '无读数' ? CardParserIds.cityUnion : CardParserIds.lingnanTong,
      );
      expect(result.parsedCard.info.applicationSerial, isNull);
      expect(result.parsedCard.info.balanceFen, evidence == '零余额' ? 0 : null);
      expect(result.readResult.trips.length, evidence == '仅扣款' ? 1 : 0);
      expect(result.readResult.transportFailure, same(_tagLost));
      final cu = scan.applications.singleApp('cu');
      expect(cu.transportFailure, same(_tagLost));
      expect(cu.balanceFen, isNull);
      expect((cu.payload! as ParsedCard).cityUnionFiles.single.rawHex, '86 98');
      expect(_identify(result.parsedCard), isNull);
    });
  }

  test('CU 已读出独立公共信息时继续优先采用 CU', () async {
    final scan = await _scanVerified([
      ..._lnt(),
      ..._cuLoss(
        public: '869820000126000001022000112233445566778820240101203012310000',
      ),
    ]);
    expect(scan.result?.parsedCard.parserId, CardParserIds.cityUnion);
    expect(scan.result?.parsedCard.info.balanceFen, isNull);
    final local = scan.applications.singleApp('lingnan');
    expect(local.balanceFen, 3840);
  });

  for (final balance in [null, 0]) {
    test('CU 序列号未写入且没有钱包读数时保留可存档的地方卡，余额=$balance', () async {
      final scan = await _scanVerified([
        ..._lnt(),
        ..._cuLoss(public: _unwrittenCu, zeroBalance: balance != null),
      ]);
      final result = scan.result!;
      final cu = scan.applications.singleApp('cu');
      final files = (cu.payload! as ParsedCard).cityUnionFiles;
      expect(files.single.rawHex.replaceAll(' ', ''), _unwrittenCu);
      expect(cu.transportFailure, same(_tagLost));
      expect(cu.balanceFen, balance);
      expect(result.readResult.transportFailure, same(_tagLost));
      if (balance == null) {
        expect(result.parsedCard.parserId, CardParserIds.lingnanTong);
        _expectLnt(result.readResult);
        final identity = _identify(result.parsedCard);
        expect(identity?.cardNumber, '9534635882');
      } else {
        expect(result.parsedCard.parserId, CardParserIds.cityUnion);
        expect(result.parsedCard.info.balanceFen, 0);
      }
    });
  }

  test('CU 只返回公共文件碎片时保留已读出的地方卡和断场证据', () async {
    final scan = await _scanVerified([..._lnt(), ..._cuLoss()]);
    final result = scan.result!;
    final card = result.parsedCard;
    expect(card.parserId, CardParserIds.lingnanTong);
    expect(card.info.applicationSerial, '9534635882');
    expect(card.info.balanceFen, 3840);
    _expectLnt(result.readResult);
    expect(result.readResult.transportFailure, same(_tagLost));
    final identified = _identify(card);
    expect(identified?.cardNumber, '9534635882');
    final cu = scan.applications.singleApp('cu');
    expect(cu.state, ApplicationProbeState.partial);
    expect(cu.transportFailure, same(_tagLost));
    final evidence = cu.payload! as ParsedCard;
    expect(evidence.cityUnionFiles.single.rawHex.replaceAll(' ', ''), '8698');
  });

  test('交通联合主应用缺少有效期时不采用岭南通副钱包日期', () async {
    final replay = _Replay([..._lnt(), ..._throughTu(expiry: '00000000')]);
    final result = (await replay.reader.read())!;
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
        ..._throughTu(
          shenzhen: shenzhen
              ? [
                  _Step.reject('00B0950020'),
                  _Step('805C000204', '00003039'),
                  _Step(
                    '00B201C400',
                    '00020000000000012C0900123456789020261031123456',
                  ),
                  _Step.reject('00B202C400'),
                ]
              : null,
          serial: shenzhen ? '00310487040000000001' : _serial,
          metroExit: true,
        ),
      ]);
      final scan = await replay.reader.scan();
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
      final app = scan.applications.singleApp(
        shenzhen ? 'shenzhen' : 'lingnan',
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
        _Step.raw('00B201C417', '${_debit.substring(0, 34)}6110'),
        _Step.raw('00C0000010', '6700'),
        _Step('00C0000000', _debit.substring(34)),
        _Step.reject('00B202C417'),
        ..._throughRejectedTu(),
      ]);
      final scan = await replay.reader.scan();
      expect(replay.commands, isNot(contains('805C000202')));
      replay.verify();
      expect(scan.result!.readResult.info.cardNumber, '0000000123');
      final wallet = scan.applications.singleApp('lingnan');
      expect(wallet.balanceFen, rejected ? null : 500);
      expect(wallet.readSucceeded, !rejected);
      expect(wallet.trips.single.rawBody, fromHex(_debit));
      expect(wallet.trips.single.balanceDelta, -100);
    }
  });

  test('TICL-only purse has a balance and no APPY identity', () async {
    final replay = _Replay([
      ..._ticlOnly(),
      _Step('805C000204', '0000012C'),
      _Step.lost('00B201C417'),
    ]);
    final scan = await replay.reader.scan();
    final wallet = scan.applications.singleApp('lingnan');
    expect(wallet.balanceFen, 300);
    expect(wallet.cardNumber, isNull);
    expect(wallet.state, ApplicationProbeState.partial);
    expect(
      scan.applications.singleApp('lingnan_appy').state,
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
      final scan = await replay.reader.scan();
      final appy = scan.applications.singleApp('lingnan_appy');
      final ticl = scan.applications.singleApp('lingnan');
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
      final replay = _Replay([
        ..._lnt(),
        ..._throughTu(
          serial: '00310487049534635882',
          shenzhen: _tenFenSzt(hasNumber: false),
        ),
      ]);
      final result = (await replay.reader.scan()).result!;
      expect(result.parsedCard.parserId, CardParserIds.shenzhenTunion);
      expect(result.parsedCard.localCard!.info.isSZT, isTrue);
      expect(result.parsedCard.localCard!.info.observedBalance, 10);
      expect(result.applications.singleApp('lingnan').balanceFen, 3840);
      replay.verify();
    },
  );

  test('岭南通单槽超长响应不能重复计费或把空钱包当成已读流水', () async {
    for (final hasDebit in [true, false]) {
      final raw = hasDebit ? _debit * 2 : '${_debit}FF';
      final slot = hasDebit ? 2 : 1;
      final replay = _Replay([
        ..._ticlOnly(),
        if (hasDebit) ...[
          _Step('805C000204', '0000012C'),
          _Step('00B201C417', _debit),
        ] else
          _Step.reject('805C000204'),
        _Step('00B20${slot}C417', raw),
        ..._cuLoss(),
      ]);
      final scan = await replay.reader.scan();
      final wallet = scan.applications.singleApp('lingnan');
      expect(wallet.trips.map((r) => r.balanceDelta), hasDebit ? [-100] : []);
      replay.verify();
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.readError, contains('长度 ${raw.length ~/ 2}'));
      final restored = ApplicationEvidence.tryParse(wallet.toJson())!;
      final malformed = restored.records.singleWhere((r) => r.hasError);
      expect(malformed.recordNumber, slot);
      expect(malformed.rawBody, fromHex(raw));
      expect(malformed.type, 0);
      expect(
        scan.result!.parsedCard.parserId,
        hasDebit ? CardParserIds.lingnanTong : CardParserIds.cityUnion,
      );
    }
  });

  test('岭南通非空短槽后继续读取，空响应、拒绝或第 30 槽结束文件', () async {
    for (final end in ['空响应', '拒绝', '满30槽']) {
      final short = _debit.substring(0, end == '空响应' ? 2 : 44);
      final replay = _Replay([
        ..._ticlOnly(),
        _Step('805C000204', '0000012C'),
        _Step('00B201C417', short),
        _Step('00B202C417', _debit),
        if (end == '满30槽')
          for (var n = 3; n <= 30; n++)
            _Step(
              '00B2${toHex([n])}C417',
              n == 30 ? _debit.replaceFirst('0001', '0002') : '00' * 23,
            )
        else if (end == '空响应')
          _Step('00B203C417')
        else
          _Step.reject('00B203C417'),
        ..._throughRejectedTu(),
      ]);
      final scan = await replay.reader.scan();
      final wallet = scan.applications.singleApp('lingnan');
      expect(wallet.trips.map((r) => r.recordNumber), [
        2,
        if (end == '满30槽') 30,
      ]);
      replay.verify();
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.readError, contains('长度 ${short.length ~/ 2}'));
      expect(
        wallet.records.singleWhere((r) => r.hasError).rawBody,
        fromHex(short),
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
      ..._throughTu(),
    ]);
    final result = (await replay.reader.read())!;
    _expectTu(result, _serial);
    final wallet = result.parsedCard.localCard!;
    final trips = _trips(wallet);
    expect(trips.map((r) => r.balanceDelta), [-100, 0]);
    expect(trips.map((r) => r.recordNumber), [2, 4]);
    expect(trips.last.rawBody, fromHex(realFares[5]));
    expect(wallet.extras.slots['lnt.transactions'], hasLength(2));
    replay.verify();
  });

  test('stateful card locks APPY/TICL after MF or TU selection; early LNT survives', () async {
    final replay = _Replay([..._lnt(), ..._throughTu()]);
    var locked = false;
    Future<List<int>> call(List<int> command) async {
      final hex = toHex(command);
      if (hex == _mf || hex == _tuSelect) {
        locked = true;
      }
      if (locked &&
          (hex.startsWith(_appy.substring(0, 26)) ||
              hex.startsWith(_ticl.substring(0, 26)))) {
        return fromHex('6A82');
      }
      return replay.call(command);
    }

    final result = (await LocalCardReader(call).read())!;
    _expectLnt(result.parsedCard.localCard!);
    _expectTu(result, _serial);
    replay.verify();
    // The same state rejects the former post-TU SELECT order.
    expect(await call(fromHex(_appy)), fromHex('6A82'));
    expect(await call(fromHex(_ticl)), fromHex('6A82'));
  });

  test(
    'Case 4 APPY status rejection permits exactly one Case 3 fallback',
    () async {
      final replay = _Replay([
        _Step.reject(_appy),
        _Step(_appy.substring(0, _appy.length - 2)),
        ..._lnt().skip(1),
        ..._throughTu(),
      ]);
      final result = (await replay.reader.read())!;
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
      ..._throughTu(),
    ]);
    final result = (await replay.reader.read())!;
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
        final replay = _Replay([..._lnt(), ..._throughTu(serial: serial)]);
        final result = (await replay.reader.read())!;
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
        final replay = _Replay([..._lnt(), ..._throughTu(serial: serial)]);
        final result = (await replay.reader.read())!;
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
          ..._throughTu(serial: serial),
        ]);
        final result = (await replay.reader.read())!;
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
      ..._throughTu(serial: '00310477000000000001'),
    ]);
    final result = (await replay.reader.read())!;
    expect(result.parsedCard.parserId, CardParserIds.tunion);
    expect(result.applications.singleApp('tu').confirmed, isTrue);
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
          if (!transportError) ..._throughTu(),
        ]);
        if (transportError) {
          await expectLater(
            replay.reader.read(),
            throwsA(isA<ApduTransportException>()),
          );
          replay.verify();
          return;
        }
        final result = (await replay.reader.read())!;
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

  test('loss during the final TU probe preserves both TU and LNT with no further I/O', () async {
    final replay = _Replay([
      ..._lnt(),
      ..._throughTu().takeWhile((step) => step.command != '00B201D400'),
      _Step.lost('00B201D400'),
    ]);
    final result = (await replay.reader.read())!;
    _expectTu(result, _serial);
    final local = result.parsedCard.localCard!;
    _expectLnt(local);
    expect(local.transportFailure, isNull);
    expect(local.readError, isNull);
    expect(result.readResult.transportFailure, same(_tagLost));
    expect(result.readResult.readError, isA<ApduTransportException>());
    replay.verify();
  });

  for (final lost in [false, true]) {
    test(
      'no TU: local LNT retains observed balance without legacy rebuild (lost=$lost)',
      () async {
        final replay = _Replay([
          ..._lnt(lost: lost),
          if (!lost) ..._throughRejectedTu(),
        ]);
        final result = (await replay.reader.read())!;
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
        final replay = _Replay([...suffix, ..._throughTu()]);
        final card = (await replay.reader.read())!.parsedCard;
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
