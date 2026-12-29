import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';

typedef SavedJourney = ({
  String encoded,
  ArchiveHistoryResult history,
  ArchiveHistoryResult restoredHistory,
});

/// Accept enriches currency and identity metadata. Check staged observations
/// before accepting, then compare full export/restore with persisted text.
Future<SavedJourney> saveAndRestoreJourney(
  ScanPresentation view, {
  required String attempt,
  required DateTime readAt,
  required void Function(CardSessionSnapshot) checkStaged,
  void Function(String staged, String encoded)? checkStored,
  void Function(String payload, String encoded)? checkRestored,
}) async {
  final database = AppDatabase(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
  final repository = CardRepository(database);
  final controller = ArchiveController(repository);
  try {
    controller.stage(view, attempt, readAt, const []);
    expect(controller.pending, isNotNull);
    final staged = controller.pending!.sessionDataJson!;
    checkStaged(CardSessionSnapshot.decode(staged)!);
    expect(await controller.accept(attempt), isTrue);
    final card = (await repository.getAllCards()).single;
    final history = await ArchiveHistory(repository).load(card.id);
    final encoded = history.batches.single.decoded.rawJson;
    checkStored?.call(staged, encoded);
    final rows = await repository.getArchiveRows(card.id);
    final restored = CardArchiveDocument.decode(
      CardArchiveDocument(
        card: rows.card!,
        batches: rows.batches,
        fieldObservationTimes: const {},
      ).encode(),
    );
    final payload = restored.batches.single.payloadJson;
    if (checkRestored == null) {
      expect(payload, encoded);
    } else {
      checkRestored(payload, encoded);
    }
    final restoredHistory = ArchiveHistory.project(
      ArchiveRows(card: restored.card, batches: restored.batches),
    );
    return (
      encoded: encoded,
      history: history,
      restoredHistory: restoredHistory,
    );
  } finally {
    controller.dispose();
    await database.close();
  }
}
