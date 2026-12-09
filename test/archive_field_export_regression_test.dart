import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_field_round_trip.dart';

const _wallet = ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2);

void main() {
  test('仅进站的轨道和公交应用记录不导出扣款，保留已完成票价', () async {
    final yesterday = DateTime.utc(2026, 10, 1);
    final today = DateTime.utc(2026, 10, 2);
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      rails: [
        TransitRecord(
          statusCode: 1,
          entryTime: today,
          exitTime: yesterday,
          exitAmountFen: 900,
        ),
        TransitRecord(statusCode: 2, exitTime: today, exitAmountFen: 300),
      ],
      buses: [
        BusTransitRecord(
          statusCode: 0,
          entryTime: today,
          transactionAmountFen: 150,
        ),
        BusTransitRecord(
          statusCode: 0,
          exitTime: today,
          transactionAmountFen: 200,
        ),
      ],
    ).encode();
    final history = await reimportArchiveFields(snapshot);
    final amounts = {
      for (final row in history.importedRecords)
        row['amount_raw']: row['amount'],
    };
    expect(amounts, {'900': null, '150': null, '300': '-3.00', '200': '-2.00'});
    final minimal = await reimportArchiveFields(
      snapshot,
      fields: {ArchiveExportField.amount, ArchiveExportField.currency},
    );
    expect(projectGalleryArchiveSpending(minimal).total, 500);
  });
}
