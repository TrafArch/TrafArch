import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/card_read_coordinator.dart';
import 'package:transit_card_analyzer/features/scan/application/scan_controller.dart';
import 'package:transit_card_analyzer/platform/nfc/felica_channel.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';

ScanController testScan(
  NfcChannel channel,
  CardReadCoordinator coordinator, {
  DiagnosticRecorder? diagnostics,
}) {
  final scan = ScanController(
    channel: channel,
    felicaChannel: const MethodChannelFelicaChannel(),
    coordinator: coordinator,
    diagnostics: diagnostics,
  );
  addTearDown(scan.dispose);
  return scan;
}
