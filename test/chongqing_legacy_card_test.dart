import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

import 'support/hex_fixture.dart';
import 'support/trip_archive_replay.dart';

// Synthetic, application-relative responses. In particular, TFT and CU
// use the same READ BINARY and GET BALANCE commands.
const _tft = '00A404000DD156000015B9ABB9B2D3A6D3C3';
const _cu = '00A4040009A00000000386980701';
const _tu = '00A4040008A00000063201010500';
const _cash = '00A4040008A00000063201010600';
const _public = '00B095001E';
const _balance = '805C000204';
const _name = '重庆宜居畅通卡（老版）';
const _serial = '0123456789012345';
const _header = '000040000126000000014000${_serial}20200229203512310000';
const _fare = '0020000000000000C80940001234ABCD20261230000501';
const _foreign = '001F000000000000960620001234567820261229180259';
const _credit = '0007000000000003E81240001234567820261228100502';
const _tuHeader =
    '11656900FFFFFFFF01010310492000000000000120240101203012310000';

class _Card {
  _Card(
    this.files, {
    this.withLe = false,
    this.tft = false,
    this.tuHeader,
    this.lostAt,
    this.fci = '',
  });

  final Map<String, String> files;
  final bool withLe;
  final bool tft;
  final String? tuHeader;
  final String? lostAt;
  final String fci;
  final commands = <String>[];
  final stages = <String>[];
  final walletCommands = <String>[];
  final rejected = <String, int>{};
  String? selected;

  Future<IsoDepScan> scan() =>
      LocalCardReader(_send, onStage: stages.add).scan();

  Future<List<int>> _send(List<int> bytes) async {
    final cmd = toHex(bytes);
    commands.add(cmd);
    if (bytes[1] == 0xA4) {
      selected = switch (cmd) {
        _tft when tft => 'tft',
        _cu when !withLe => 'cu',
        '${_cu}00' when withLe => 'cu',
        _tu when tuHeader != null => 'tu',
        _ => null,
      };
      if (selected == 'cu') return okHex(fci);
      return selected == null ? [0x6A, 0x82] : [0x90, 0];
    }
    if (selected == 'cu') {
      walletCommands.add(cmd);
      if (cmd == lostAt) {
        throw const TransportFailure(
          kind: TransportFailureKind.tagLost,
          message: 'synthetic tag loss',
        );
      }
      if (rejected[cmd] case final sw?) return [sw >> 8, sw & 0xFF];
      if (files[cmd] case final data?) return okHex(data);
    }
    return switch ((selected, cmd)) {
      ('tft', _public) => okHex(_header.replaceFirst('00004000', '54466100')),
      ('tft', _balance) => okHex('00000064'),
      ('tu', '00B0950000') => okHex(tuHeader!),
      ('tu', _balance) => okHex('000000C8'),
      _ => [0x6A, 0x82],
    };
  }
}

ScanPresentation _view(IsoDepScan scan) => ScanPresentation(
  TransitReadOutcome(scan.result!.parsedCard, applications: scan.applications),
  KnowledgeBase.empty(),
);

ApplicationEvidence _wallet(IsoDepScan scan) =>
    scan.applications.singleWhere((app) => app.appId == 'cu');

void main() {
  test('天府通之后在同一次 CU 选择中读取重庆老版钱包并继续 TU 和电子现金', () async {
    final card = _Card({
      _public: _header,
      _balance: '0100007B',
      '805C000104': '00000100',
      '00B201C417': _fare,
      '00B2018417': _foreign,
      '00B201D417': _credit,
    });
    final scan = await card.scan();
    final view = _view(scan);
    final wallet = _wallet(scan);
    final afterTft = card.stages.indexOf('天府通') + 1;
    expect(afterTft, greaterThan(0));
    expect(card.stages[afterTft], contains(_name));
    expect(
      card.commands,
      containsAllInOrder([_tft, _cu, _public, _balance, _tu, _cash]),
    );
    expect(card.commands.where((c) => c == _cu), hasLength(1));
    expect(card.walletCommands, [
      _public,
      _balance,
      '00B201C417',
      '00B202C417',
      '00B2018417',
      '00B2028417',
      '00B201D417',
      '00B202D417',
    ]);
    expect(scan.applications.where((a) => a.confirmed), [wallet]);
    expect(wallet.displayName, _name);
    expect(wallet.state, ApplicationProbeState.readSucceeded);
    expect(wallet.cardNumber, _serial);
    expect(wallet.balanceFen, 123);
    expect(wallet.recordCount, 3);
    expect(wallet.trips.map((row) => row.balanceDelta), [-200, -150, 1000]);
    expect(wallet.trips.first.timestamp, DateTime.utc(2026, 12, 29, 16, 5, 1));
    expect(view.parsedCard!.parserId, CardParserIds.cityUnion);
    expect(view.parsedCard!.parserName, _name);
    expect(view.parsedCard!.primaryBalanceFen, 123);
    expect(view.parsedCard!.expiryDate, DateTime(2035, 12, 31));
    expect(view.cardCityCode, '4000');
    expect(view.cityUnionCard?.city, '重庆');
    expect(view.cityUnionCard?.cardName, _name);
    final identity = CardIdentificationService(view.knowledge)
        .identify(view.parsedCard!)!;
    expect(identity.fingerprint, 'city_union::$_serial');
    expect(identity.identity.cityName, '重庆');
    expect(identity.identity.officialName, _name);
    expect(
      identity.identity.identificationSource,
      CardIdentificationSources.parserOnly,
    );
    final rows = view.cityUnionTransactions;
    expect(rows.map((r) => r.record.sfi), [0x18, 0x10, 0x1A]);
    expect(rows.map((r) => r.kindLabel), ['消费', '异地消费', '充值']);
    expect(rows.map((r) => r.interpretedAmountFen), [-200, -150, 1000]);
    expect(rows.first.record.terminalHex, '40001234ABCD');
    expect(rows.first.transactionTime, DateTime.utc(2026, 12, 29, 16, 5, 1));
    expect(rows.last.record.transactionTypeName, '充值');
    expect(rows.last.record.transactionType, 0x12);
    expect((rows.last.record as CjT331WalletRecharge).isRecharge, isTrue);
    await withStagedTrips(
      view,
      'legacy',
      DateTime.utc(2026, 12, 30),
      transactionCount: 3,
      inspect: (json, snapshot) {
        final evidence = ApplicationEvidence.parseList(
          snapshot.extensions['applicationEvidence'],
        ).singleWhere((app) => app.confirmed);
        expect(evidence.displayName, _name);
        expect(evidence.balanceFen, 123);
        expect(snapshot.context.currencyCode, 'CNY');
        expect(snapshot.cardCityCode, '4000');
        final restored = projectCuBatches([
          ArchiveBatchEvidence(
            id: 'legacy',
            readAt: 0,
            storedParseVersion: snapshot.parseVersion,
            origin: 'nfc',
            timeSource: 'captured',
            decoded: CardSessionSnapshot.decodeResult(json),
            issues: const [],
          ),
        ]);
        expect(restored.issues, isEmpty);
        expect(restored.transactions.map((r) => r.interpretedAmountFen), [
          -200,
          -150,
          1000,
        ]);
      },
    );
  });

  test('天府通与 TU 共存时各自保留余额，重庆卡号按原始末四字节转换', () async {
    final card = _Card(
      {
        _public: _header.replaceFirst(_serial, '00010002000000AB'),
        _balance: '00FFFF9C',
        '00B201C417': _fare,
      },
      withLe: true,
      tft: true,
      tuHeader: _tuHeader,
    );
    final scan = await card.scan();
    final confirmed = scan.applications.where((app) => app.confirmed);
    expect(confirmed.map((a) => a.appId), ['tft', 'cu', 'tu']);
    expect(confirmed.map((a) => a.balanceFen), [100, -100, 200]);
    expect(_wallet(scan).displayName, _name);
    expect(_wallet(scan).cardNumber, '0000000171');
    expect(card.walletCommands.where((c) => c == _public), hasLength(1));
    expect(scan.result!.parsedCard.parserId, CardParserIds.tunion);
    expect(scan.result!.parsedCard.cityUnionBalanceFen, -100);
    expect(scan.result!.parsedCard.primaryBalanceFen, 200);
  });

  test('城市码、TU 发行号、短公共文件或错误 FCI 均不能单独认作重庆老版卡', () async {
    for (final body in [
      _header.replaceFirst('00004000', '86984000'),
      _header.replaceFirst('00004000', '31049200'),
      _header.substring(0, 58),
      '00004000',
    ]) {
      final card = _Card({
        _public: body,
        _balance: '00000000',
        '805C000104': '00000100',
        '00B2018417': _foreign,
        '00B201D417': _credit,
      });
      final scan = await card.scan();
      expect(_wallet(scan).displayName, isNot(_name));
      expect(_wallet(scan).balanceFen, isNull);
      expect(_wallet(scan).trips, isEmpty);
      expect(card.walletCommands, contains('805C000104'));
      expect(card.commands, contains(_tu));
    }
    final mismatch = _Card({_public: _header}, fci: '6F0A8408A000000632010105');
    final scan = await mismatch.scan();
    expect(_wallet(scan).state, ApplicationProbeState.selectRejected);
    expect(mismatch.walletCommands, isEmpty);
    expect(mismatch.commands, contains(_cash));
  });

  test('余额被拒不借用另一选择子，未写入序列号保留零余额但不建档', () async {
    for (final fill in ['00', 'FF']) {
      final card = _Card({
        _public: _header.replaceFirst(_serial, fill * 8),
        if (fill == '00') _balance: '00000000',
        '805C000104': '00000100',
        '00B201C417': _fare,
      });
      final scan = await card.scan();
      final wallet = _wallet(scan);
      expect(wallet.displayName, _name);
      expect(wallet.cardNumber, isNull);
      expect(wallet.state, ApplicationProbeState.partial);
      if (fill == 'FF') expect(wallet.notes, contains('钱包余额未读取'));
      expect(wallet.balanceFen, fill == '00' ? 0 : null);
      expect(wallet.trips, hasLength(1));
      expect(card.commands, contains(_tu));
      expect(
        CardIdentificationService(KnowledgeBase.empty())
            .identify(scan.result!.parsedCard),
        isNull,
      );
    }
  });

  test('重庆流水短读或权限被拒均保留来源，继续探测其余文件和应用', () async {
    final card = _Card({
      _public: _header,
      _balance: '00000000',
      '00B201C417': '1234',
      '00B202C417': _fare,
      '00B201D417': _credit,
    })..rejected['00B2018417'] = 0x6982;
    final scan = await card.scan();
    final wallet = _wallet(scan);
    expect(wallet.state, ApplicationProbeState.partial);
    expect(wallet.transportFailure, isNull);
    expect(wallet.notes, contains(contains('0x18 #1')));
    expect(wallet.notes, contains(contains('0x10 #1')));
    expect(wallet.notes, contains(contains('6982')));
    expect(wallet.trips.map((t) => t.balanceDelta), [-200, 1000]);
    expect(
      card.commands,
      containsAllInOrder(['00B2018417', '00B201D417', _tu, _cash]),
    );
  });

  test('旧卡金额仅用低三字节，坏槽保留原文，不吞掉后续交易或伪造金额', () async {
    final debit = _fare.replaceRange(10, 12, 'A5');
    final credit = _credit.replaceRange(18, 20, '02');
    final card = _Card({
      _public: _header.replaceFirst('20351231', '20350229'),
      _balance: '000001',
      '00B201C417': '012345',
      '00B202C417': debit,
      '00B203C417': _fare.replaceRange(18, 20, '55'),
      '00B2018417': _foreign.replaceFirst('20261229', '20260229'),
      '00B201D417': credit,
      '00B202D417': _credit.replaceRange(10, 18, 'A5000000'),
    });
    final scan = await card.scan();
    final wallet = _wallet(scan);
    expect(wallet.state, ApplicationProbeState.partial);
    expect(wallet.balanceFen, isNull);
    expect(wallet.observations['GET BALANCE P2=02'], '000001');
    expect(wallet.cardNumber, _serial);
    final view = _view(scan);
    expect(view.parsedCard!.expiryDate, isNull);
    expect(view.cityUnionTransactions.map((r) => r.interpretedAmountFen), [
      -200,
      1000,
    ]);
    expect(view.cityUnionTransactions.first.record.amountRaw, 0xA50000C8);
    expect(view.cityUnionTransactions.first.record.recordNumber, 2);
    expect(view.cityUnionFiles.whereType<CityUnionRawFileView>(), hasLength(4));
    expect(card.commands, contains(_cash));
  });

  test('卡种资料有精确发行标识时沿用目录名称和原始序列号指纹', () async {
    final card = _Card({
      _public: _header.replaceFirst(_serial, '12340000000000AB'),
      _balance: '00000001',
    });
    final scan = await card.scan();
    final parsed = scan.result!.parsedCard;
    final catalog = KnowledgeBase.fromJsonStrings(
      cityUnionCatalog:
          '{"issuerNames":[{"issuer_code":"00004000","name_zh_cn":"测试目录名"}]}',
    );
    final identified = CardIdentificationService(catalog).identify(parsed)!;
    expect(
      identified.identity.identificationSource,
      CardIdentificationSources.cardCatalog,
    );
    expect(identified.identity.officialName, '测试目录名');
    expect(identified.identity.cityName, '重庆');
    expect(identified.cardNumber, '0000000171');
    expect(identified.fingerprint, 'city_union::12340000000000AB');
    expect(
      ScanPresentation(
        TransitReadOutcome(parsed),
        catalog,
      ).cityUnionCard?.cardName,
      '测试目录名',
    );
  });

  test('与同次 TU 身份相同的残留公共文件不认领重庆钱包', () async {
    final shared = _header.replaceRange(20, 40, '03104920000000000001');
    final card = _Card({
      _public: shared,
      _balance: '00000001',
      '00B201C417': _fare,
    }, tuHeader: shared);
    final scan = await card.scan();
    final wallet = _wallet(scan);
    expect(wallet.displayName, isNot(_name));
    expect(wallet.cardNumber, isNull);
    expect(wallet.balanceFen, isNull);
    expect(wallet.trips, isEmpty);
    expect(wallet.observations['SFI 0x15'], shared);
    expect(scan.result!.parsedCard.parserId, CardParserIds.tunion);
    expect(scan.result!.parsedCard.dualApplication, isFalse);
  });

  test('卡片移开时保留已完成的重庆读取，后续应用标为未探测', () async {
    final card = _Card({
      _public: _header,
      _balance: '00000000',
      '00B201C417': _fare,
    }, lostAt: '00B2018417');
    final scan = await card.scan();
    final wallet = _wallet(scan);
    expect(wallet.displayName, _name);
    expect(wallet.state, ApplicationProbeState.partial);
    expect(wallet.transportFailure?.kind, TransportFailureKind.tagLost);
    expect(wallet.trips, hasLength(1));
    expect(wallet.balanceFen, 0);
    expect(card.commands.last, '00B2018417');
    expect(scan.applications.where((a) => !a.probed).map((a) => a.appId), [
      'tu',
      'tuCash',
    ]);
  });

  test('只一对一折叠跨文件镜像，保留物理槽和同秒的不同交易', () async {
    final card = _Card({
      _public: _header,
      _balance: '00000000',
      '00B201C417': _fare,
      '00B202C417': _fare.replaceFirst('0020', '0021'),
      '00B2018417': _fare.replaceFirst('0020', '0001'),
      '00B2028417': _foreign,
      '00B201D417': _credit,
      '00B202D417': _credit.replaceFirst('0007', '0008'),
    });
    final scan = await card.scan();
    final wallet = _wallet(scan);
    expect(wallet.recordCount, 5);
    expect(wallet.trips.map((t) => t.fileSelector), [
      0x18,
      0x18,
      0x10,
      0x1A,
      0x1A,
    ]);
    expect(
      wallet.rawRecords.where((r) => r.source.contains('SFI 0x10')),
      hasLength(2),
    );
  });

  test('重庆循环文件重复槽不提前截断，最多探测到第 31 槽', () async {
    final card = _Card({
      _public: _header,
      _balance: '00000001',
      '00B201C417': _fare,
      '00B202C417': _fare,
      for (var slot = 3; slot <= 31; slot++)
        '00B2${hexByte(slot)}C417': _fare.replaceRange(
          0,
          4,
          '00${hexByte(slot)}',
        ),
      '00B220C417': _credit,
      '00B201D417': _credit,
    });
    final scan = await card.scan();
    final wallet = _wallet(scan);
    expect(wallet.recordCount, 31);
    expect(wallet.trips[1].recordNumber, 3);
    expect(wallet.trips[29].recordNumber, 31);
    expect(wallet.trips.last.fileSelector, 0x1A);
    expect(card.commands, isNot(contains('00B220C417')));
    expect(
      wallet.rawRecords.where((r) => r.source.contains('SFI 0x18')),
      hasLength(31),
    );
  });
}
