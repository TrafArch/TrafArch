import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';

import 'test_database.dart';

void expectLocalWalletRecovery(
  IsoDepScan scan, {
  required String fingerprint,
  String? display,
}) {
  final archive = ArchiveController(CardRepository(testDatabase()));
  addTearDown(archive.dispose);
  final at = DateTime.utc(2026, 12, 24);
  final view = ScanPresentation(
    TransitReadOutcome(
      scan.result!.parsedCard,
      applications: scan.applications,
    ),
    KnowledgeBase.empty(),
  );
  archive.stage(view, 'local', at, const []);
  final item = archive.pending!;
  expect(item.fingerprint, fingerprint);
  if (display != null) expect(item.cardNumber, display);
  final wire = RecoveryCapture(
    readAt: at,
    pending: item,
    snapshotJson: item.sessionDataJson,
    summary: const {},
    frames: const [],
    canSave: true,
  ).toJson();
  expect(RecoveryCapture.fromJson(wire).canSave, isTrue);
  final parts = fingerprint.split(':');
  final legacy = jsonDecode(item.sessionDataJson!) as Map;
  legacy['recordProvenance'].remove('rawApplicationSerial');
  final oldWire = {...wire, 'snapshotJson': jsonEncode(legacy)};
  expect(RecoveryCapture.fromJson(oldWire).canSave, isTrue);
  final sections = [
    'beijingBmac',
    'lingnanTong',
    'macauPass',
    'localCardTrips',
  ];
  for (final key in sections) {
    final wallet = legacy[key];
    if (wallet is! Map || wallet['cardNumber'] == null) continue;
    wallet['cardNumber'] = '12340987';
    expect(
      RecoveryCapture.fromJson({...wire, 'snapshotJson': jsonEncode(legacy)})
          .canSave,
      isFalse,
    );
  }
  for (final field in [2, 0, if (parts[1].isNotEmpty) 1]) {
    final other = [...parts];
    other[field] = field == 0 ? 'tunion' : '12340987';
    (wire['pending'] as Map)['fingerprint'] = other.join(':');
    final restored = RecoveryCapture.fromJson(wire);
    expect(restored.canSave, isFalse, reason: '应拒绝不符的指纹字段 $field');
    expect(restored.pending, isNull);
    expect(restored.snapshotJson, item.sessionDataJson);
  }
}
