import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/recovery/capture_read_result.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/features/scan/application/parser_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_balance.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_name_extension.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';
import 'package:transit_card_analyzer/protocols/octopus/octopus_balance.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/test_database.dart';

const _idm = '0101010203040506';
final _at = DateTime.utc(2026, 12, 11);

FelicaScanResult _octopus(OctopusPurseValue purse) => FelicaScanResult(
  cardType: 'octopus',
  displayName: '八达通卡（FeliCa）',
  cardProductType: FelicaCardType.octopus,
  idm: _idm,
  systemCodes: const [0x8008],
  scannedAt: _at,
  wallets: [
    FelicaWallet(
      walletId: 'octopus.main',
      name: '八达通钱包',
      kind: FelicaWalletKind.octopusHkd,
      currency: 'HKD',
      fractionDigits: 2,
      readState: FelicaWalletReadState.success,
      octopusPurseValue: purse,
      balanceMinorUnits: purse.balanceMinor,
    ),
  ],
);

void main() {
  late ArchiveController archive;
  setUp(() {
    final db = testDatabase();
    archive = ArchiveController(CardRepository(db));
    addTearDown(archive.dispose);
    addTearDown(db.close);
  });

  for (final type in [
    OctopusIssueType.sold,
    OctopusIssueType.onLoan,
    OctopusIssueType.unknown,
  ]) {
    test('纯 FeliCa $type 保存读数并独立还原含额度与净金额', () async {
      final purse = const OctopusPurseValue(350).withIssueType(type);
      final view = ScanPresentation(
        FelicaReadOutcome(_octopus(purse)),
        KnowledgeBase.empty(),
      );
      expect(view.accountCurrency.code, 'HKD');
      archive.stage(view, 'f', _at, const []);
      final pending = archive.pending!;
      expect(pending.cardNumber, isNull);
      expect(pending.balanceFen, purse.balanceMinor);
      final snapshot = CardSessionSnapshot.decode(pending.sessionDataJson!)!;
      final stored = snapshot.extensions['octopusPurse'] as Map;
      expect(stored['raw'], 350);
      expect(stored['reserveMinor'], purse.reserveMinor);
      expect(stored.containsKey('format'), isFalse);
      expect(await archive.accept('f'), isTrue);
      final saved = (await archive.repository.getAllCards()).single;
      expect(
        archivedOctopusInclusiveBalanceMinor(saved, saved.sessionSnapshot),
        3500,
      );
      expect(saved.balanceText, switch (type) {
        OctopusIssueType.sold => r'HK$0.00',
        OctopusIssueType.onLoan => r'HK$-15.00',
        _ => contains('额度未确认'),
      });
    });
  }

  test('纯八达通现场的待保存指纹必须属于当次 8008 系统', () {
    final view = ScanPresentation(
      FelicaReadOutcome(_octopus(const OctopusPurseValue(350))),
      KnowledgeBase.empty(),
    );
    archive.stage(view, 'purse', _at, const []);
    final item = archive.pending!;
    final wire = RecoveryCapture(
      readAt: _at,
      pending: item,
      snapshotJson: item.sessionDataJson,
      canSave: true,
      summary: const {},
      frames: const [],
    ).toJson();
    expect(RecoveryCapture.fromJson(wire).canSave, isTrue);
    (wire['pending'] as Map)['fingerprint'] =
        'felica:octopus:idm:0101010203040507';
    final restored = RecoveryCapture.fromJson(wire);
    expect(restored.pending, isNull);
    expect(restored.canSave, isFalse);
    expect(restored.snapshotJson, item.sessionDataJson);
  });

  for (final hasSystemId in [true, false]) {
    test('独立八达通恢复时拒绝冲突的钱包 IDm，系统 IDm 存在=$hasSystemId', () {
      final view = ScanPresentation(
        FelicaReadOutcome(_octopus(const OctopusPurseValue(350))),
        KnowledgeBase.empty(),
      );
      archive.stage(view, 'purse', _at, const []);
      final item = archive.pending!;
      final wire = RecoveryCapture(
        readAt: _at,
        pending: item,
        snapshotJson: item.sessionDataJson,
        canSave: true,
        summary: const {},
        frames: const [
          {'seq': 1},
        ],
      ).toJson();
      final snapshot = jsonDecode(item.sessionDataJson!) as Map;
      if (!hasSystemId) snapshot['felicaSystems']['8008'].remove('idm');
      wire['snapshotJson'] = jsonEncode(snapshot);
      expect(RecoveryCapture.fromJson(wire).canSave, isTrue);
      snapshot['octopusPurse']['idm'] = '0101010203040507';
      wire['snapshotJson'] = jsonEncode(snapshot);
      final restored = RecoveryCapture.fromJson(wire);
      expect(restored.canSave, isFalse);
      expect(restored.pending, isNull);
      expect(restored.snapshotJson, wire['snapshotJson']);
      expect(restored.frames, wire['frames']);
    });
  }

  test('双应用同次归档，HKD 和 TU 的 CNY 可独立恢复', () async {
    final card = ParsedCard(
      parserId: CardParserIds.tunion,
      parserName: '交通联合',
      selectedAidHex: 'A000000632010105',
      info: const TUnionCardInfo(
        applicationSerial: '00310485000000000001',
        balanceFen: 4205,
      ),
      transactions: const [],
    );
    final view = ScanPresentation(
      TransitReadOutcome(card, felica: _octopus(const OctopusPurseValue(350))),
      KnowledgeBase.empty(),
    );
    expect(view.cardCurrency.code, 'CNY');
    expect(view.accountCurrency.code, 'HKD');
    final recovery = captureReadResult(view.outcome);
    expect((recovery['systemResults'] as Map).keys, contains('8008'));
    final diagnostics = captureParserRecords(view.outcome).toList();
    expect(
      diagnostics.any(
        (row) => (row['parserId'] as String).startsWith('felica.octopus'),
      ),
      isTrue,
    );
    archive.stage(view, 'dual', _at, const []);
    final item = archive.pending!;
    final restored = RecoveryCapture.fromJson(
      RecoveryCapture(
        readAt: _at,
        pending: item,
        snapshotJson: item.sessionDataJson,
        canSave: true,
        summary: recovery,
        frames: const [],
      ).toJson(),
    );
    expect(restored.canSave, isTrue);
    expect(restored.pending?.fingerprint, startsWith('tunion:'));
    expect(await archive.accept('dual'), isTrue);
    final saved = (await archive.repository.getAllCards()).single;
    expect(saved.balanceFen, 4205);
    expect(saved.currencyCode, 'CNY');
    expect(saved.balanceText, r'HK$0.00');
    expect(
      archivedOctopusInclusiveBalanceMinor(saved, saved.sessionSnapshot),
      3500,
    );
    final history = await ArchiveHistory(archive.repository).load(saved.id);
    expect(history.balanceText, r'HK$0.00');
    expect(history.balanceObservationText, '¥42.05');
    expect(
      (saved.sessionSnapshot!.extensions['felicaSystems'] as Map).keys,
      contains('8008'),
    );
  });
}
