import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';

ArchiveBatchEvidence localBatch(String id, CardSessionSnapshot snapshot) =>
    ArchiveBatchEvidence(
      id: id,
      readAt: 0,
      storedParseVersion: 1,
      origin: 'nfc',
      timeSource: 'captured',
      issues: const [],
      decoded: CardSessionSnapshot.decodeResult(snapshot.encode()),
    );

ArchiveHistoryResult localHistory(List<ArchiveBatchEvidence> batches) =>
    ArchiveHistoryResult(
      card: null,
      batches: batches,
      localCardRecords: ArchiveHistory.projectLocalCardRecords(batches),
    );
