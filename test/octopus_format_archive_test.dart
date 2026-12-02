import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_name_extension.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';
import 'package:transit_card_analyzer/protocols/octopus/octopus_balance.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';

import 'support/test_database.dart';

const _idm = '0102030405060708';
const _otherIdm = '0807060504030201';
final _at = DateTime.utc(2026, 12, 2);
const _eight = OctopusCardNumberFormat.eightDigits;
const _nine = OctopusCardNumberFormat.nineDigits;

FelicaScanResult _octopus() => FelicaScanResult(
  cardType: 'octopus',
  displayName: '八达通卡（FeliCa）',
  cardProductType: FelicaCardType.octopus,
  idm: _idm,
  systemCodes: const [0x8008],
  scannedAt: _at,
  wallets: const [
    FelicaWallet(
      walletId: 'octopus.main',
      name: '八达通钱包',
      kind: FelicaWalletKind.octopusHkd,
      currency: 'HKD',
      fractionDigits: 2,
    ),
  ],
);

void main() {
  late ArchiveController archive;
  setUp(() {
    final db = testDatabase();
    archive = ArchiveController(
      CardRepository(db),
      const MethodChannelLogExporter(),
      (_) {},
    );
    addTearDown(archive.dispose);
    addTearDown(db.close);
  });
  bool select(String id, OctopusCardNumberFormat format, {String idm = _idm}) =>
      archive.stageOctopusBalance(
        pendingSaveId: id,
        format: format,
        result: OctopusBalanceResult.fromPurse(
          purseValue: const OctopusPurseValue(855),
          idmHex: idm,
          readAt: _at,
        ),
      );
  void stage(String id, CardReadOutcome result) {
    archive.stage(
      ScanPresentation(result, KnowledgeBase.empty()),
      id,
      _at,
      const [],
    );
  }

  test('纯八达通仅随手动或自动保存记住格式，跳过不会覆盖原选择', () async {
    stage('a', FelicaReadOutcome(_octopus()));
    expect(archive.pending!.cardNumber, isNull);
    expect(select('wrong attempt', _nine), isFalse);
    expect(select('a', _nine, idm: _otherIdm), isFalse);
    expect(select('a', _nine), isTrue);
    expect(await archive.savedOctopusFormat(_idm), isNull);
    archive.decline('a');
    expect(await archive.repository.getAllCards(), isEmpty);
    stage('b', FelicaReadOutcome(_octopus()));
    expect(select('b', _nine), isTrue);
    await archive.autoSave();
    final card = (await archive.repository.getAllCards()).single;
    expect(card.cardNumber, isNull);
    expect(card.currencyCode, 'HKD');
    expect(card.balanceFen, 3550);
    expect(await archive.savedOctopusFormat(_idm), _nine);
    expect(await archive.savedOctopusFormat(_otherIdm), isNull);

    stage('c', FelicaReadOutcome(_octopus()));
    expect(select('c', _eight), isTrue);
    await archive.autoSave(policy: ArchiveConflictPolicy.skip);
    expect(await archive.savedOctopusFormat(_idm), _nine);
    stage('same-clock-overwrite', FelicaReadOutcome(_octopus()));
    expect(select('same-clock-overwrite', _eight), isTrue);
    expect(await archive.accept('same-clock-overwrite'), isTrue);
    expect(await archive.savedOctopusFormat(_idm), _eight);
  });

  test('旧档案、损坏快照及金额不符的格式记录均不作为卡号格式依据', () async {
    for (final (id, payload) in [
      ('legacy', '{"v":2,"trips":[],"rails":[],"buses":[],"cycle":[]}'),
      ('bad-json', '{"octopusPurse":'),
      (
        'wrong-amount',
        CardSessionSnapshot(
          extensions: {
            'octopusPurse': {
              'idm': _idm,
              'format': '9+1',
              'raw': 855,
              'amountMinor': 5050,
              'capturedAt': _at.toIso8601String(),
            },
          },
        ).encode(),
      ),
    ]) {
      await archive.repository.saveIdentity(
        fingerprint: id,
        identity: const CardArchiveIdentity(cardType: 'octopus'),
        readAt: _at,
        sessionDataJson: payload,
      );
    }
    expect(await archive.savedOctopusFormat(_idm), isNull);
    expect(await archive.savedOctopusFormat('0000000000000000'), isNull);
  });

  test('全国通按 NFC-F IDm 记住格式，TU 的 CNY 观察与港币分开保存', () async {
    stage(
      'tu',
      TransitReadOutcome(
        ParsedCard(
          parserId: CardParserIds.tunion,
          parserName: '交通联合',
          selectedAidHex: 'A000000632010105',
          info: const TUnionCardInfo(
            applicationSerial: '00310485000000000001',
            balanceFen: 4225,
          ),
          transactions: const [],
        ),
      ),
    );
    expect(select('tu', _nine), isTrue);
    expect(await archive.accept('tu'), isTrue);
    final card = (await archive.repository.getAllCards()).single;
    expect(card.cardFingerprint, isNot(contains(_idm)));
    expect(card.balanceFen, 4225);
    expect(card.currencyCode, 'CNY');
    expect(card.balanceText, r'HK$35.50');
    expect(await archive.savedOctopusFormat(_idm), _nine);
    expect(await archive.savedOctopusFormat(_otherIdm), isNull);

    // An import can contain the same NFC-F identity under distinct saved-card
    // fingerprints. Equal observations with conflicting choices need a prompt.
    stage('standalone', FelicaReadOutcome(_octopus()));
    expect(select('standalone', _eight), isTrue);
    expect(await archive.accept('standalone'), isTrue);
    expect(await archive.savedOctopusFormat(_idm), isNull);
  });

  test('组合卡只更新 8008 系统的钱包，主 Suica 日元余额独立', () async {
    final suica = FelicaScanResult(
      cardType: 'suica',
      displayName: 'Suica',
      idm: _otherIdm,
      cardProductType: FelicaCardType.suica,
      systemCodes: const [3],
      scannedAt: _at,
      wallets: const [
        FelicaWallet(
          walletId: 'suica.jpy',
          name: 'Suica',
          kind: FelicaWalletKind.suicaJpy,
          balanceMinorUnits: 999,
          currency: 'JPY',
          readState: FelicaWalletReadState.success,
        ),
      ],
    );
    stage(
      'multi',
      FelicaReadOutcome(
        suica.copyWith(
          systemCodes: [3, 0x8008],
          systemResults: {
            3: suica,
            0x8008: _octopus().copyWith(
              rawBlocks: [
                FelicaRawBlock(
                  label: '0117 / 0',
                  bytes: [0, 0, 3, 0x57, ...List.filled(12, 0)],
                ),
              ],
            ),
          },
        ),
      ),
    );
    expect(select('multi', _eight, idm: _otherIdm), isFalse);
    expect(select('multi', _eight), isTrue);
    expect(await archive.accept('multi'), isTrue);
    final card = (await archive.repository.getAllCards()).single;
    expect(card.balanceFen, 999);
    expect(card.currencyCode, 'JPY');
    final systems = jsonDecode(card.sessionDataJson!)['felicaSystems'] as Map;
    final wallet = (systems['8008']['wallets'] as List).single;
    expect(wallet['balanceMinorUnits'], 5050);
    expect(wallet['balanceText'], r'HK$50.50');
    expect(await archive.savedOctopusFormat(_idm), _eight);
    expect(await archive.savedOctopusFormat(_otherIdm), isNull);
  });
}
