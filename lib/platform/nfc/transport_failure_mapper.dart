import 'package:flutter/services.dart';

import '../../protocols/transport/transport_failure.dart';
import 'nfc_models.dart';

/// Android can deliver tag metadata even when the connection attempt failed.
/// Optional metadata and MIFARE probes are independent of those connections.
TransportFailure? mapNfcConnectionFailure(NfcScanResult tag) {
  if (tag.isoDepConnected || tag.felicaConnected) return null;
  for (final issue in tag.metadataIssues) {
    switch (issue.stage) {
      case 'ISO-DEP':
        return const TransportFailure(
          kind: TransportFailureKind.disconnected,
          code: 'TAG_NOT_CONNECTED',
          message: 'ISO-DEP 未连接',
        );
      case 'NFC-F connect':
        return const TransportFailure(
          kind: TransportFailureKind.disconnected,
          code: 'FELICA_NOT_CONNECTED',
          message: 'NFC-F 未连接',
        );
    }
  }
  return null;
}

/// Native codes are interpreted only at the platform boundary. A generic
/// TRANSCEIVE_FAILED does not establish that the card physically left.
TransportFailure mapNfcFailure(Object error, StackTrace stack) {
  if (error is! PlatformException) return TransportFailure.from(error, stack);
  final details = error.details;
  final exception = details is Map ? details['exception']?.toString() : null;
  final kind = switch (error.code) {
    // Android retires the registered session when NFC is switched off.
    // Preserve the adapter code for the UI, but never reacquire a radio.
    'NFC_STOPPED' || 'NFC_DISABLED' => TransportFailureKind.cancelled,
    'STALE_SESSION' => TransportFailureKind.staleSession,
    'TAG_NOT_CONNECTED' ||
    'FELICA_NOT_CONNECTED' => TransportFailureKind.disconnected,
    'NFC_BUSY' => TransportFailureKind.resourceLimit,
    'BAD_ARGUMENT' => TransportFailureKind.malformedFrame,
    _ =>
      exception == 'android.nfc.TagLostException'
          ? TransportFailureKind.tagLost
          : TransportFailureKind.unknown,
  };
  return TransportFailure(
    kind: kind,
    message: error.message ?? error.code,
    code: error.code,
    details: details,
    cause: error,
    stackTrace: stack,
  );
}
