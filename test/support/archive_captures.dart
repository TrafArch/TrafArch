import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';

const cnyContext = ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2);
const tunionContext = ArchiveContext(
  systemId: 'tunion',
  applicationId: 'A000000632010105',
  currencyCode: 'CNY',
  minorUnitDigits: 2,
);
const tunionLocalContext = ArchiveContext(
  systemId: 'tunion',
  applicationId: 'A000000632010105',
  currencyCode: 'CNY',
  minorUnitDigits: 2,
  clockBasis: 'device-local-card-time-unverified',
);

/// Project the exact stored payloads without re-encoding or sorting them.
ArchiveHistoryResult historyFromCaptures(
  SavedCard card,
  List<String> payloads, {
  String prefix = 'read',
  required int Function(int) versionAt,
  int Function(int)? readAt,
}) => ArchiveHistory.project(
  ArchiveRows(
    card: card,
    batches: [
      for (var i = 0; i < payloads.length; i++)
        CardReadBatch(
          id: '$prefix-$i',
          cardId: card.id,
          cardFingerprint: card.cardFingerprint,
          readAt: readAt?.call(i) ?? i + 1,
          parseVersion: versionAt(i),
          payloadJson: payloads[i],
        ),
    ],
  ),
);

ArchiveHistoryResult batchHistory(List<ArchiveBatchEvidence> batches) =>
    ArchiveHistoryResult(card: null, batches: batches);

ArchiveHistoryResult capturedHistory(List<ArchiveBatchEvidence> batches) =>
    ArchiveHistoryResult(
      card: null,
      batches: batches,
      records: ArchiveHistory.projectRecords(batches),
    );

ArchiveBatchEvidence capturedBatch(
  String id,
  String payload, {
  int readAt = 1,
  String origin = 'test',
  String timeSource = 'captured',
}) => ArchiveBatchEvidence(
  id: id,
  readAt: readAt,
  storedParseVersion: 1,
  origin: origin,
  timeSource: timeSource,
  decoded: CardSessionSnapshot.decodeResult(payload),
  issues: const [],
);

ArchiveTripProjection projectCapturedTrips(ArchiveHistoryResult history) =>
    presentArchiveTrips(
      history.records,
      batches: history.batches,
      onDiagnostics: (_) {},
    );

String savedRecordFields(ArchiveHistoryResult history) =>
    jsonEncode([for (final record in history.records) record.fields]);

void expectPreservedCaptures(
  ArchiveHistoryResult history,
  List<String> payloads,
  String fieldsBefore,
) {
  expect(savedRecordFields(history), fieldsBefore);
  expect(history.batches, hasLength(payloads.length));
  for (final batch in history.batches) {
    final index = int.parse(batch.id.split('-').last);
    expect(batch.decoded.rawJson, payloads[index]);
    expect(batch.decoded.snapshot!.encode(), payloads[index]);
  }
}

/// Deliberately omit batch context for callers with only the record projection.
ArchiveTripProjection projectRecordsOnly(ArchiveHistoryResult history) =>
    presentArchiveTrips(history.records, onDiagnostics: (_) {});

/// Intentionally omit source batches for tests of aggregate records only.
ArchiveTripProjection presentRecordsOnly(List<ArchiveHistoryRecord> records) =>
    presentArchiveTrips(records, onDiagnostics: (_) {});
