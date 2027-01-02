import 'package:drift/native.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_transfer_controller.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/platform/storage/archive_document_store.dart';

/// Sends the selected fields through the same export, preview and import as
/// the archive detail screen. The imported record has its own card identity.
Future<ArchiveHistoryResult> reimportArchiveFields(
  String snapshot, {
  Set<ArchiveExportField> fields = ArchiveExportOptions.defaultFields,
  List<String> previousSnapshots = const [],
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final repository = CardRepository(db);
  const card = SavedCard(
    id: 'capture',
    cardFingerprint: 'synthetic-capture',
    cardType: 'china_tunion',
    identificationSource: 'test',
    createdAt: 1,
    updatedAt: 1,
  );
  try {
    await repository.importDocuments([
      CardArchiveDocument(
        card: card,
        fieldObservationTimes: const {},
        batches: [
          for (final (i, payload) in [...previousSnapshots, snapshot].indexed)
            CardReadBatch(
              id: 'read-$i',
              cardId: card.id,
              cardFingerprint: card.cardFingerprint,
              readAt: i + 1,
              parseVersion: 1,
              payloadJson: payload,
            ),
        ],
      ),
    ]);
    return await reimportSavedArchiveFields(
      repository,
      card.id,
      fields: fields,
    );
  } finally {
    await db.close();
  }
}

/// Export an already populated wallet, including its linked TU-Reader rows.
Future<ArchiveHistoryResult> reimportSavedArchiveFields(
  CardRepository repository,
  String cardId, {
  Set<ArchiveExportField> fields = ArchiveExportOptions.defaultFields,
}) async {
  final controller = ArchiveTransferController(repository, _MemoryDocuments());
  try {
    await controller.export(options: ArchiveExportOptions(fields: fields));
    await controller.confirmImport((await controller.pickImport())!);
    final imported = (await repository.getAllCards()).singleWhere(
      (item) => item.id != cardId,
    );
    return await ArchiveHistory(repository).load(imported.id);
  } finally {
    controller.dispose();
    await controller.finishWrites();
  }
}

class _MemoryDocuments implements ArchiveDocumentStore {
  PickedArchiveDocument? file;

  @override
  Future<String?> saveJson(String fileName, String content) async {
    file = PickedArchiveDocument(name: fileName, content: content);
    return fileName;
  }

  @override
  Future<PickedArchiveDocument?> openJson() async => file;
}
