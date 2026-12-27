import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/card_read_coordinator.dart';
import 'package:transit_card_analyzer/features/scan/application/scan_controller.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/platform/nfc/felica_channel.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';

class _PollingLink implements NfcChannel, FelicaChannel {
  _PollingLink(this.response);
  final List<int> response;

  @override
  Future<NfcScanResult?> scanOnce() async => NfcScanResult(
    isoDepConnected: false,
    felicaConnected: true,
    uid: '0102030405060708',
    technologies: const ['NfcF'],
    timestamp: DateTime(2026),
  );

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> bytes) async => response;
}

void main() {
  for (final (response, reason) in [
    ([2, 1], '响应过短'),
    (<int>[], '卡片无响应'),
    ([18, 7, ...List.filled(16, 1)], '非预期响应码'),
  ]) {
    test('Polling $reason 时保留原始读卡证据并报告失败', () async {
      final link = _PollingLink(response);
      var completed = false;
      final scan =
          ScanController(
              channel: link,
              felicaChannel: link,
              coordinator: const CardReadCoordinator(),
              logEvent: (_) {},
            )
            ..onCompleted = (_, _, _, _) async {
              completed = true;
            };
      addTearDown(scan.dispose);
      await scan.scanOnce();
      final card = (scan.outcome as FelicaReadOutcome).card;
      expect(card.statuses.last.message, contains(reason));
      expect(scan.frames.single.response, response);
      expect(scan.lostBeforeFirstResponse, isFalse);
      expect(scan.phase, ScanPhase.failed);
      expect(scan.error, contains(reason));
      expect(completed, isFalse);
    });
  }
}
