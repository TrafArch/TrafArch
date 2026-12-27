import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';

class _TransferReads extends QueryInterceptor {
  var selects = 0;
  var writes = 0;
  var returnedUnselectedSnapshot = false;

  void reset() {
    selects = 0;
    writes = 0;
    returnedUnselectedSnapshot = false;
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String sql,
    List<Object?> args,
  ) {
    writes++;
    return super.runInsert(executor, sql, args);
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String sql,
    List<Object?> args,
  ) {
    writes++;
    return super.runCustom(executor, sql, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    writes++;
    return super.runBatched(executor, statements);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    selects++;
    if (rows.any(
      (row) => row.values.whereType<String>().any(
        (value) => value.contains('unselected-capture'),
      ),
    )) {
      returnedUnselectedSnapshot = true;
    }
    return rows;
  }
}

CardArchiveDocument _document(int index) {
  final card = SavedCard(
    id: 'card-$index',
    cardFingerprint: 'test:$index',
    cardType: 'test',
    identificationSource: 'unknown',
    createdAt: 1,
    updatedAt: index,
    sessionDataJson: index == 0 ? 'selected' : 'unselected-capture-$index',
  );
  return CardArchiveDocument(
    card: card,
    batches: [
      CardReadBatch(
        id: 'batch-$index',
        cardId: card.id,
        cardFingerprint: card.cardFingerprint,
        readAt: 1,
        parseVersion: 1,
        payloadJson: card.sessionDataJson!,
      ),
    ],
    fieldObservationTimes: const {},
    cardExtensions: {'evidence': index},
  );
}

void main() {
  late _TransferReads trace;
  late AppDatabase db;
  late CardRepository repository;
  final cards = List.generate(301, _document);
  setUp(() async {
    trace = _TransferReads();
    db = AppDatabase(NativeDatabase.memory().interceptWith(trace));
    repository = CardRepository(db);
    addTearDown(db.close);
    await repository.importDocuments(cards);
    trace.reset();
  });

  test('单卡导出只读取选择的快照，完整备份批量取齐有序档案', () async {
    final selected = await repository.exportDocuments(
      cardIds: {'card-0', 'missing'},
    );
    expect(selected.single.cardExtensions['evidence'], 0);
    expect(trace.returnedUnselectedSnapshot, isFalse);
    trace.reset();
    final all = await repository.exportDocuments();
    expect(all, hasLength(301));
    expect(all.first.card.id, 'card-300');
    expect(all.last.batches.single.payloadJson, 'selected');
    expect(trace.selects, lessThanOrEqualTo(1));
  });

  test('重复导入的大批卡和批次可在少量查询中完整核对冲突', () async {
    final result = await repository.previewImportDocuments(cards);
    expect(result.mergedCards, 301);
    expect(result.skippedBatches, 301);
    expect(trace.selects, lessThanOrEqualTo(3));
    final conflicting = cards.last.copyWith(
      batches: [cards.last.batches.single.copyWith(payloadJson: 'different')],
    );
    await expectLater(
      repository.importDocuments([...cards.take(300), conflicting]),
      throwsFormatException,
    );
    expect(
      (await repository.exportDocuments(cardIds: {'card-300'}))
          .single
          .batches
          .single
          .payloadJson,
      'unselected-capture-300',
    );
  });

  for (final mergeExisting in [false, true]) {
    test('预览备份 ID 冲突时不把其他卡片的流水原文带出数据库 $mergeExisting', () async {
      final target = mergeExisting ? cards.first : _document(999);
      final conflict = target.copyWith(
        batches: [
          target.batches.single.copyWith(id: cards.last.batches.single.id),
        ],
      );
      await expectLater(
        repository.previewImportDocuments([conflict]),
        throwsFormatException,
      );
      expect(trace.returnedUnselectedSnapshot, isFalse);
      expect(trace.writes, 0);
    });
  }

  test('批量导入分组写入，行旅录确认在同一事务内批量复核原档案', () async {
    final result = await repository.importDocuments(cards);
    expect(result.skippedBatches, 301);
    expect(trace.writes, lessThanOrEqualTo(8));
    final existing = await repository.exportDocuments();
    final expected = {for (final doc in existing) doc.card.id: doc.encode()};
    trace.reset();
    await repository.applyImportedRecordPreview(existing, expected);
    expect(trace.selects, 1);
    final first = existing.first;
    final last = existing.last;
    final updates = [
      first.copyWith(
        importedRecords: [
          {'note': 'new record'},
        ],
      ),
      ...existing.skip(1),
    ];
    await expectLater(
      repository.applyImportedRecordPreview(updates, {
        ...expected,
        last.card.id: null,
      }),
      throwsStateError,
    );
    expect(
      (await repository.exportDocuments(cardIds: {first.card.id})).single
          .encode(),
      first.encode(),
    );
  });

  test('后一组写入失败时回滚整个导入，修复存储后可重试', () async {
    final incoming = List.generate(130, (index) => _document(1000 + index));
    await db.customStatement("""
      CREATE TEMP TRIGGER reject_last BEFORE INSERT ON main.archive_documents
      WHEN NEW.card_id='card-1129' BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
    """);
    await expectLater(repository.importDocuments(incoming), throwsA(anything));
    final ids = {for (final doc in incoming) doc.card.id};
    expect(await repository.exportDocuments(cardIds: ids), isEmpty);
    await db.customStatement('DROP TRIGGER temp.reject_last');
    expect((await repository.importDocuments(incoming)).insertedCards, 130);
    expect(await repository.exportDocuments(cardIds: ids), hasLength(130));
  });
}
