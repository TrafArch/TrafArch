import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_document_store.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';

CardArchiveDocument _document(String id) {
  final card = SavedCard(
    id: id,
    cardFingerprint: 'test-$id',
    cardType: 'china_tunion',
    identificationSource: 'unknown',
    createdAt: 100,
    updatedAt: 100,
    lastReadAt: 100,
  );
  return CardArchiveDocument(
    card: card,
    batches: [
      CardReadBatch(
        id: 'batch-$id',
        cardId: id,
        cardFingerprint: card.cardFingerprint,
        readAt: 100,
        parseVersion: 1,
        payloadJson: CardSessionSnapshot(
          extensions: {'captureAttemptId': 'private-$id'},
        ).encode(),
      ),
    ],
    fieldObservationTimes: const {},
    importedRecords: [
      {'station': 'station-$id'},
    ],
  );
}

void main() {
  late sqlite.Database memory;
  late AppDatabase db;
  late CardRepository repo;
  final a = _document('A');
  final b = _document('B');
  final misplaced = b.batches.single.copyWith(id: 'orphan', cardId: 'A');

  void open() {
    db = AppDatabase(
      NativeDatabase.opened(memory, closeUnderlyingOnClose: false),
    );
    repo = CardRepository(db);
  }

  setUp(() async {
    memory = sqlite.sqlite3.openInMemory();
    open();
    await repo.importDocuments([a, b]);
    // Legacy writers can index a batch outside the complete document.
    await db.into(db.cardReadBatches).insert(misplaced);
  });
  tearDown(() async {
    await db.close();
    memory.close();
  });

  void expectUntouched({required int dirty}) {
    final row = memory
        .select(
          "SELECT payload_json, dirty FROM archive_documents WHERE card_id='A'",
        )
        .single;
    expect(row['payload_json'], a.encode());
    expect(row['dirty'], dirty);
    final batch = memory
        .select("SELECT * FROM card_read_batches WHERE id='orphan'")
        .single;
    expect(batch['card_fingerprint'], b.card.cardFingerprint);
    expect(batch['payload_json'], misplaced.payloadJson);
  }

  test('批次归属错位时首次读取、导出都不能返回另一张卡的原文', () async {
    await expectLater(repo.getArchiveRows('A'), throwsFormatException);
    await expectLater(
      repo.exportDocumentPayloads(cardIds: {'A'}),
      throwsFormatException,
    );
    expectUntouched(dirty: 1);
    expect((await repo.getArchiveRows('B')).batches, b.batches);
  });

  for (final missing in [false, true]) {
    test('卡包、详情与读卡关联不使用指纹不同的孤立批次，缺少完整档案=$missing', () async {
      if (missing) {
        await db.customStatement(
          "DELETE FROM archive_documents WHERE card_id='A'",
        );
      }
      final rows = await repo.watchAllArchiveRows().first;
      expect(rows.singleWhere((r) => r.card!.id == 'B').batches, b.batches);
      for (final selected in [
        rows.singleWhere((r) => r.card!.id == 'A'),
        (await repo.watchArchiveRowsForDetail('A').first).single,
        (await repo
                .watchArchiveRowsForRead(
                  fingerprint: a.card.cardFingerprint,
                  tuReaderFingerprints: {},
                )
                .first)
            .single,
      ]) {
        expect(
          selected.batches.map((batch) => batch.id),
          isNot(contains('orphan')),
        );
        expect(selected.documentReadIssue, isA<FormatException>());
      }
      expect(await repo.watchBatches('A').first, a.batches);
    });
  }

  test('档案为干净状态时再次保存也会先检查全部批次的指纹', () async {
    await ArchiveDocumentStore(db).put(a);
    expect((await repo.getArchiveRows('A')).batches, a.batches);
    await expectLater(
      repo.saveIdentity(
        fingerprint: a.card.cardFingerprint,
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
        balanceFen: 300,
        currencyCode: 'CNY',
      ),
      throwsFormatException,
    );
    expectUntouched(dirty: 0);
    expect(await repo.cardByFingerprint(a.card.cardFingerprint), a.card);
    expect(memory.select('SELECT id FROM card_read_batches'), hasLength(3));
  });

  test('重新开库只隔离错位卡，正常卡仍可读取，合法的旧批次仍补回', () async {
    final legacy = b.batches.single.copyWith(
      id: 'legacy-scalar-v6:last_read_at:valid',
      readAt: 50,
      payloadJson: '{opaque legacy',
    );
    await db.into(db.cardReadBatches).insert(legacy);
    await db.close();
    open();
    expect((await repo.getAllCards()).map((card) => card.id), ['A', 'B']);
    expect((await repo.getArchiveRows('B')).batches, [...b.batches, legacy]);
    expectUntouched(dirty: 1);
    await expectLater(repo.getArchiveRows('A'), throwsFormatException);
    await (db.delete(
      db.cardReadBatches,
    )..where((row) => row.id.equals('orphan'))).go();
    final restored = await repo.getArchiveRows('A');
    expect(restored.batches, a.batches);
    expect(restored.importedRecords, a.importedRecords);
  });
}
