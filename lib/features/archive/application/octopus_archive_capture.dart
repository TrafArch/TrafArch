import '../../../platform/nfc/nfc_models.dart';
import '../../../protocols/felica/felica.dart';
import '../../../protocols/octopus/octopus_balance.dart';
import '../../../protocols/octopus/octopus_balance_reader.dart';
import '../../scan/domain/captured_frame.dart';
import '../../scan/domain/scan_presentation.dart';
import '../../transit_analysis/tunion_analysis_models.dart';
import '../domain/card_archive_identity.dart';
import '../domain/card_fingerprint.dart';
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
  final system = view.octopusSystem;
  if (system == null) return null;
  final result = view.octopusBalance;
  final idm = _idm(system.idm);
  if (idm == null || CardFingerprint.isPlaceholderIdm(idm)) return null;
  return PendingCardSave(
    pendingSaveId: attemptId,
    readAt: readAt,
    fingerprint: 'felica:octopus:idm:$idm',
    identity: CardArchiveIdentity(
      cardType: CardTypes.octopus,
      officialName: system.displayName,
      identificationSource: CardIdentificationSources.parserOnly,
    ),
    balanceFen: result?.balanceMinor,
    currencyCode: result?.balanceMinor == null ? null : 'HKD',
    sessionDataJson: CardSessionSnapshot(
      parseVersion: kTripParseVersion,
      context: ArchiveContext(
        systemId: 'felica_octopus',
        applicationId: 'felica-system:8008/service:0117',
        currencyCode: 'HKD',
        minorUnitDigits: 2,
        observedFields: {
          'cardNumber': false,
          'balanceFen': result?.balanceMinor != null,
          'transactionCount': false,
        },
      ),
      extensions: {
        'captureAttemptId': attemptId,
        if (view.applications.isNotEmpty)
          'applicationEvidence': [
            for (final application in view.applications) application.toJson(),
          ],
        if (result != null) 'octopusPurse': captureOctopusPurse(result),
        'felicaSystems': captureFelicaSystems(card),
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

/// Raw tenths and the product rule travel together. Display preferences are
/// applied later so changing a switch never changes captured evidence.
Map<String, Object?> captureOctopusPurse(OctopusBalanceResult result) {
  final purse = result.purseValue;
  return {
    'version': 2,
    'idm': result.idmHex,
    'raw': purse.raw,
    'issueType': purse.issueType.name,
    'reserveMinor': purse.reserveMinor,
    'amountMinor': purse.balanceMinor,
    'capturedAt': result.readAt.toUtc().toIso8601String(),
  };
}
