import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';

void main() {
  test(
    'TFT midnight keeps the card date and UTC instant after restore',
    () async {
      var selected = false;
      final scan = await LocalCardReader((command) async {
        final hex = LocalHex.bytesToHex(command);
        if (command[1] == 0xA4) {
          selected = hex == '00A404000DD156000015B9ABB9B2D3A6D3C3';
          return selected ? [0x90, 0] : [0x6A, 0x82];
        }
        if (selected && hex == '00B201C417') {
          // 00:01 on November 25 in Chengdu falls on November 24 in UTC.
          return LocalHex.hexToBytes(
            '00010000000000012309112233445566202611250001239000',
          );
        }
        return [0x6A, 0x82];
      }).scan();
      final app = scan.applications.singleWhere((app) => app.appId == 'tft');
      final restored = ApplicationEvidence.tryParse(app.toJson())!;
      for (final record in [app.trips.single, restored.trips.single]) {
        expect(record.timestamp.isUtc, isTrue);
        expect(record.timestamp, DateTime.utc(2026, 11, 24, 16, 1, 23));
        final card = describeLocalTrip(
          record,
          currencySymbol: '¥',
          profile: LocalTripProfile.tft,
        );
        expect(card.info.timeText, '2026-11-25 00:01:23');
        expect(card.dateText, '2026-11-25');
      }

      final legacy = restoreLocalTripRecord({
        'recordNumber': 1,
        'timestamp': DateTime(2026, 11, 25, 0, 1, 23).millisecondsSinceEpoch,
      }, profile: LocalTripProfile.tft)!;
      expect(
        describeLocalTrip(
          legacy,
          currencySymbol: '¥',
          profile: LocalTripProfile.tft,
        ).info.timeText,
        '2026-11-25 00:01:23',
      );
    },
  );
}
