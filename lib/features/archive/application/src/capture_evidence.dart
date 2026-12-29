import '../../../../platform/nfc/nfc_models.dart';
import '../../../../protocols/felica/models/felica_models.dart';
import '../../../scan/domain/captured_frame.dart';

List<Map<String, Object?>> archiveFelicaStatuses(FelicaScanResult card) => [
  for (final status in card.statuses)
    {
      'stage': status.stage,
      'state': status.state.name,
      'message': status.message,
      'rawResponse': status.rawResponse,
      'failure': status.transportFailure?.toString(),
    },
];

/// Preserve original order. Only Suica and Amusement IC include per-frame
/// FeliCa diagnostics and block evidence at the top level of the snapshot.
Iterable<Map<String, dynamic>> archiveEvidence(
  String attemptId,
  List<CapturedFrame> frames,
  List<NfcMetadataIssue> metadataIssues, {
  FelicaScanResult? felica,
}) sync* {
  for (final issue in metadataIssues) {
    yield {
      'kind': 'native_metadata_issue',
      'sessionId': attemptId,
      ...issue.toJson(),
    };
  }
  for (final frame in frames) {
    yield frame.toJson();
  }
  if (felica == null) return;
  for (final frame in felica.frames) {
    yield {
      'kind': 'felica_frame',
      'stage': frame.stage,
      'command': frame.command,
      'response': frame.response,
      'error': frame.error?.toString(),
      'failure': frame.transportFailure?.toString(),
    };
  }
  for (final block in felica.rawBlocks) {
    yield {
      'kind': 'felica_block',
      'label': block.label,
      'bytes': block.bytes,
      'error': block.error,
    };
  }
}
