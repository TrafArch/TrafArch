import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/card_read_coordinator.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';

void main() {
  test('同一发现同时提供两种接口时先读八达通，再探交通联合', () async {
    final events = <String>[];
    const idm = [1, 2, 3, 4, 5, 6, 7, 8];
    final outcome = await const CardReadCoordinator().read(
      NfcScanResult(
        uid: '0102030405060708',
        isoDepConnected: true,
        felicaConnected: true,
        technologies: const ['NfcF', 'IsoDep'],
        nfcFSystemCode: '8008',
        timestamp: DateTime.utc(2026, 12, 11),
      ),
      felica: (frame) async {
        events.add('F${frame[1]}');
        return switch (frame[1]) {
          0 => [20, 1, ...idm, 4, 0x3b, ...List.filled(6, 0), 0x80, 8],
          12 => [13, 13, ...idm, 1, 0x80, 8],
          6 => [29, 7, ...idm, 0, 0, 1, 0, 0, 1, 0x5e, ...List.filled(12, 0)],
          _ => throw StateError('unexpected FeliCa command'),
        };
      },
      apdu: (_) async {
        events.add('A');
        return [0x6a, 0x82];
      },
      onStage: (_) {},
      onProgress: (_) {},
    );
    expect(events.take(4), ['F0', 'F12', 'F6', 'A']);
    expect(outcome, isA<FelicaReadOutcome>());
  });
}
