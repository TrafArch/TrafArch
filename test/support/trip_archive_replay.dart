import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';

CuArchiveProjection projectCuBatches(List<ArchiveBatchEvidence> batches) =>
    projectCuArchive(ArchiveHistoryResult(card: null, batches: batches));

ArchiveTripProjection projectTripHistory(ArchiveHistoryResult history) =>
    presentArchiveTrips(
      history.records,
      batches: history.batches,
      onDiagnostics: (_) {},
    );

/// Inspect the staged capture before closing its isolated in-memory repository.
Future<T> withStagedTrips<T>(
  ScanPresentation view,
  String batch,
  DateTime capturedAt, {
  int? transactionCount,
  required T Function(String, CardSessionSnapshot) inspect,
}) async {
  final database = AppDatabase(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
  final controller = ArchiveController(CardRepository(database));
  try {
    controller.stage(view, batch, capturedAt, const []);
    expect(controller.pending, isNotNull);
    if (transactionCount != null) {
      expect(controller.pending!.transactionCount, transactionCount);
    }
    final encoded = controller.pending!.sessionDataJson!;
    final restored = CardSessionSnapshot.decode(encoded)!;
    expect(restored.encode(), encoded);
    return inspect(encoded, restored);
  } finally {
    controller.dispose();
    await database.close();
  }
}

/// Preserve all four source sections and their captured provenance paths.
List<ArchiveHistoryRecord> restoredTripRecords(
  CardSessionSnapshot restored,
  String batch,
) {
  final json = jsonDecode(restored.encode()) as Map<String, dynamic>;
  final provenance = json['recordProvenance'] as Map;
  return <ArchiveHistoryRecord>[
    for (final section in const {
      'trips': ArchiveRecordKind.transaction,
      'rails': ArchiveRecordKind.rail,
      'buses': ArchiveRecordKind.bus,
      'cycle': ArchiveRecordKind.process,
    }.entries)
      for (final (index, fields) in (json[section.key] as List).indexed)
        ArchiveHistoryRecord(
          kind: section.value,
          fields: fields as Map<String, dynamic>,
          context: restored.context,
          cardCityCode: restored.cardCityCode,
          sources: [
            ArchiveRecordSource(
              batch,
              '${section.key}[$index]',
              restored.parseVersion,
              provenance['${section.key}[$index]'],
            ),
          ],
        ),
  ];
}
