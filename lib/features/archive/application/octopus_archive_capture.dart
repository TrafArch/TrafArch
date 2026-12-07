import 'dart:convert';

import 'package:drift/drift.dart' show Variable;

import '../../../platform/nfc/nfc_models.dart';
import '../../../protocols/felica/felica.dart';
import '../../../protocols/octopus/octopus_balance.dart';
import '../../../protocols/octopus/octopus_balance_reader.dart';
import '../../scan/domain/captured_frame.dart';
import '../../scan/domain/scan_presentation.dart';
import '../../transit_analysis/tunion_analysis_models.dart';
import '../data/card_repository.dart';
import '../domain/card_archive_identity.dart';
import '../domain/card_session_snapshot.dart';
import '../domain/card_types.dart';
import '../domain/pending_card_save.dart';

String? _idm(Object? idm) {
  if (idm is! String) return null;
  final hex = idm.replaceAll(' ', '').toUpperCase();
  return OctopusBalanceReader.isValidIdm(hex) ? hex : null;
}

PendingCardSave? captureOctopusArchive(
  ScanPresentation view,
  String attemptId,
  DateTime readAt,
  List<CapturedFrame> frames,
  List<NfcMetadataIssue> metadataIssues,
) {
  final card = view.felicaResult;
  if (card == null || !card.cardProductType.isOctopusFamily) return null;
  final system = card.systemResults.isEmpty ? card : card.systemResults[0x8008];
  if (system == null || !system.systemCodes.contains(0x8008)) return null;
  final idm = _idm(system.idm);
  if (idm == null) return null;
  return PendingCardSave(
    pendingSaveId: attemptId,
    readAt: readAt,
    fingerprint: 'felica:octopus:idm:$idm',
    identity: CardArchiveIdentity(
      cardType: CardTypes.octopus,
      officialName: system.displayName,
      identificationSource: CardIdentificationSources.parserOnly,
    ),
    sessionDataJson: CardSessionSnapshot(
      parseVersion: kTripParseVersion,
      context: const ArchiveContext(
        systemId: 'felica_octopus',
        applicationId: 'felica-system:8008/service:0117',
        minorUnitDigits: 2,
        observedFields: {
          'cardNumber': false,
          'balanceFen': false,
          'transactionCount': false,
        },
      ),
      extensions: {
        'captureAttemptId': attemptId,
        'felicaSystems': card.systemResults.isEmpty
            ? {'8008': captureFelicaResult(system, includeFrames: true)}
            : captureFelicaSystems(card),
      },
      rawEvidence: [
        for (final issue in metadataIssues)
          {
            'kind': 'native_metadata_issue',
            'sessionId': attemptId,
            ...issue.toJson(),
          },
        for (final frame in frames) frame.toJson(),
      ],
    ).encode(),
  );
}

/// A scan stages evidence in memory. Only accepting the pending save writes it.
PendingCardSave? withOctopusPurse(
  PendingCardSave item,
  OctopusBalanceResult result,
  OctopusCardNumberFormat format, {
  String? verifiedTuPayload,
}) {
  final idm = _idm(result.idmHex);
  final purse = result.purseValue;
  final payload = verifiedTuPayload ?? item.sessionDataJson;
  if (idm == null || purse == null || payload == null) return null;
  if (CardSessionSnapshot.decodeResult(payload).status !=
      SnapshotDecodeStatus.supported) {
    return null;
  }
  final amount = purse.minorFor(format);
  final root = jsonDecode(payload) as Map<String, dynamic>;
  final context = root['context'];
  if (root['v'] != 3 ||
      root['captureAttemptId'] != item.pendingSaveId ||
      context is! Map<String, dynamic>) {
    return null;
  }
  final standalone = context['systemId'] == 'felica_octopus';
  if (standalone && item.fingerprint != 'felica:octopus:idm:$idm') return null;

  final systems = root['felicaSystems'];
  final system = systems is Map ? systems['8008'] : null;
  if (system is Map && _idm(system['idm']) == idm) {
    final blocks = system['rawBlocks'];
    if (blocks is List) {
      for (final block in blocks.whereType<Map<String, dynamic>>()) {
        if (block['label'] != '0117 / 0' || block['error'] != null) continue;
        final bytes = block['bytes'];
        if (bytes is! List ||
            bytes.length != OctopusBalanceReader.blockSize ||
            !bytes.every((b) => b is int && b >= 0 && b <= 255) ||
            OctopusBalanceReader.decodeBalanceBlock(bytes.cast<int>()).raw !=
                purse.raw) {
          return null;
        }
      }
    }
    final wallets = system['wallets'];
    if (wallets is List) {
      for (final wallet in wallets.whereType<Map<String, dynamic>>()) {
        if (wallet['kind'] != FelicaWalletKind.octopusHkd.name ||
            wallet['currency'] != 'HKD') {
          continue;
        }
        wallet.addAll({
          'balanceMinorUnits': amount,
          'balanceText': const FelicaWallet(
            walletId: 'octopus.main',
            name: '八达通钱包',
            currency: 'HKD',
            fractionDigits: 2,
          ).formatAmount(amount),
          'readState': FelicaWalletReadState.success.name,
          'note': null,
          'errorMessage': null,
        });
      }
    }
  } else if (verifiedTuPayload == null) {
    return null;
  }
  root['octopusPurse'] = {
    'idm': idm,
    'raw': purse.raw,
    'format': format.label,
    'amountMinor': amount,
    'capturedAt': result.readAt.toUtc().toIso8601String(),
  };
  if (standalone) {
    context['currencyCode'] = 'HKD';
    (context['observedFields'] as Map)['balanceFen'] = true;
  }
  return PendingCardSave(
    pendingSaveId: item.pendingSaveId,
    readAt: item.readAt,
    fingerprint: item.fingerprint,
    identity: item.identity,
    cardNumber: item.cardNumber,
    balanceFen: standalone ? amount : item.balanceFen,
    currencyCode: standalone ? 'HKD' : item.currencyCode,
    transactionCount: item.transactionCount,
    sessionDataJson: jsonEncode(root),
  );
}

Future<OctopusCardNumberFormat?> readSavedOctopusFormat(
  CardRepository repository,
  String idmHex,
) async {
  final idm = _idm(idmHex);
  if (idm == null) return null;
  final db = repository.db;
  final fingerprint = Variable<String>('felica:octopus:idm:$idm');
  int? latestReadAt;
  DateTime? latestPurseAt;
  var latestIsSummary = false;
  final choices = <OctopusCardNumberFormat>{};

  Future<void> collect(
    String captures, {
    required bool summary,
    List<Variable> bindings = const [],
  }) async {
    final since = latestReadAt;
    final rows = await db
        .customSelect(
          '''
      WITH captures(payload, read_at) AS ($captures), valid AS (
        SELECT CASE WHEN json_valid(payload) THEN payload END AS snapshot, read_at
        FROM captures
        WHERE ${since == null ? 'read_at IS NOT NULL' : 'read_at >= ?'}
          AND instr(payload, '"octopusPurse"') > 0
      )
      SELECT read_at, json_extract(snapshot, '\$.octopusPurse') AS purse
      FROM valid WHERE json_extract(snapshot, '\$.v') = 3
        AND json_type(snapshot, '\$.context') = 'object'
        AND json_type(snapshot, '\$.parseVersion') = 'integer'
        AND json_extract(snapshot, '\$.parseVersion') >= 1
        AND upper(json_extract(snapshot, '\$.octopusPurse.idm')) = ?
      ORDER BY read_at DESC
    ''',
          variables: [
            ...bindings,
            if (since != null) Variable<int>(since),
            Variable<String>(idm),
          ],
        )
        .get();
    for (final row in rows) {
      final readAt = row.read<int>('read_at');
      if (latestReadAt != null && readAt < latestReadAt!) break;
      final entry = jsonDecode(row.read<String>('purse'));
      if (entry is! Map) continue;
      final raw = entry['raw'];
      final date = entry['capturedAt'];
      if (raw is! int || raw < 0 || raw > 0xFFFFFFFF || date is! String) {
        continue;
      }
      final purseAt = DateTime.tryParse(date);
      if (purseAt == null) continue;
      for (final format in OctopusCardNumberFormat.values) {
        if (format.label != entry['format'] ||
            OctopusPurseValue(raw).minorFor(format) != entry['amountMinor']) {
          continue;
        }
        // Rank by scan time, purse observation time and finally the current
        // saved envelope. Conflicting evidence at the same rank stays ambiguous.
        final order = readAt != latestReadAt
            ? 1
            : purseAt.compareTo(latestPurseAt!);
        if (order < 0 || (order == 0 && latestIsSummary && !summary)) continue;
        if (order > 0 || (summary && !latestIsSummary)) choices.clear();
        latestReadAt = readAt;
        latestPurseAt = purseAt;
        latestIsSummary = summary;
        choices.add(format);
      }
    }
  }

  return db.transaction(() async {
    const summaries = 'SELECT session_data_json, last_read_at FROM saved_cards';
    await collect(
      '$summaries WHERE card_fingerprint = ?',
      summary: true,
      bindings: [fingerprint],
    );
    // TU, multi-system and imported cards can use an unrelated fingerprint.
    // Only a validated observation can rule out strictly older payloads.
    await collect(
      '$summaries WHERE card_fingerprint <> ?',
      summary: true,
      bindings: [fingerprint],
    );
    // Put each card first so SQLite can seek (card_id, read_at) in its index.
    await collect('''
      SELECT b.payload_json, b.read_at FROM saved_cards s
      CROSS JOIN card_read_batches b WHERE b.card_id = s.id
    ''', summary: false);
    return choices.length == 1 ? choices.single : null;
  });
}
