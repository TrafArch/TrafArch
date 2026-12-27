import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';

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

  test('混合备份新增卡逐行保留重复记录和扩展，不能占用待合并卡的旧批次', () async {
    final local = cards.first;
    final partial = local.copyWith(batches: const []);
    final fresh = _document(999);
    final incoming = fresh.copyWith(
      importedRecords: [
        for (var i = 0; i < 1000; i++)
          {'amount': '-1.00', if (i.isEven) 'station': null, 'future': i % 3},
      ],
      batchExtensions: {
        fresh.batches.single.id: {'extra': '保留批次扩展'},
      },
    );
    final collision = incoming.copyWith(
      batches: [fresh.batches.single.copyWith(id: local.batches.single.id)],
    );
    await expectLater(
      repository.previewImportDocuments([partial, collision]),
      throwsFormatException,
    );
    await expectLater(
      repository.importDocuments([partial, collision]),
      throwsFormatException,
    );
    expect(trace.writes, 0);
    for (final result in [
      await repository.previewImportDocuments([partial, incoming]),
      await repository.importDocuments([partial, incoming]),
    ]) {
      expect(result.insertedCards, 1);
      expect(result.mergedCards, 1);
      expect(result.addedRecords, incoming.importedRecords.length);
      expect(result.skippedRecords, 0);
      expect(result.addedBatches, 1);
    }
    final restored = await repository.exportDocuments(
      cardIds: {incoming.card.id},
    );
    expect(restored.single.toJson(), incoming.toJson());
    final again = await repository.previewImportDocuments([incoming]);
    expect(again.addedRecords, 0);
    expect(again.skippedRecords, incoming.importedRecords.length);
  });

  test('同卡仅一侧有字段明细时保留原顺序和笔数，只统计文件里的记录', () async {
    final original = cards.first;
    final rows = original.copyWith(
      importedRecords: const [
        {'amount': '-3.00'},
        {'amount': '-2.00', 'station': null},
        {'amount': '-3.00'},
      ],
    );
    for (final input in [rows, original]) {
      final result = await repository.importDocuments([input]);
      expect(result.addedRecords, input.importedRecords.length);
      expect(result.skippedRecords, 0);
      final saved = await repository.exportDocuments(
        cardIds: {original.card.id},
      );
      expect(saved.single.importedRecords, rows.importedRecords);
    }
  });

  for (final foreignBatch in [false, true]) {
    test('指纹命中时不读取同 ID 的另一张卡，批次也属于该卡=$foreignBatch', () async {
      final selected = cards.first;
      final other = cards.last;
      final incoming = selected.copyWith(
        card: selected.card.copyWith(
          id: other.card.id,
          customName: const Value('恢复的名称'),
        ),
        batches: [
          selected.batches.single.copyWith(
            cardId: other.card.id,
            id: foreignBatch
                ? other.batches.single.id
                : selected.batches.single.id,
          ),
        ],
      );
      final preview = repository.previewImportDocuments([incoming]);
      if (foreignBatch) {
        await expectLater(preview, throwsFormatException);
      } else {
        expect((await preview).mergedCards, 1);
      }
      expect(trace.returnedUnselectedSnapshot, isFalse);
      expect(trace.writes, 0);
      trace.reset();
      final restoring = repository.importDocuments([incoming]);
      if (foreignBatch) {
        await expectLater(restoring, throwsFormatException);
        expect(trace.writes, 0);
      } else {
        expect((await restoring).skippedBatches, 1);
        final merged = (await repository.exportDocuments(
          cardIds: {selected.card.id},
        )).single;
        expect(merged.card.customName, '恢复的名称');
        expect(merged.batches, selected.batches);
      }
      expect(trace.returnedUnselectedSnapshot, isFalse);
      expect(
        (await repository.exportDocuments(cardIds: {other.card.id}))
            .single
            .toJson(),
        other.toJson(),
      );
    });
  }

  test('无匹配指纹时仅凭同名卡片 ID 不得取回其他卡片的原文', () async {
    final source = _document(999);
    final id = cards.last.card.id;
    final unrelated = source.copyWith(
      card: source.card.copyWith(id: id),
      batches: [source.batches.single.copyWith(cardId: id)],
    );
    await expectLater(
      repository.previewImportDocuments([unrelated]),
      throwsFormatException,
    );
    expect(trace.returnedUnselectedSnapshot, isFalse);
    expect(trace.writes, 0);
  });

  test('模拟行旅录首贴前的标识但缺少应用证据时不读取已绑定卡的原文', () async {
    const id = 'tu-reader-source';
    const fingerprint = 'tunion:0011:2233';
    final captured = _document(999);
    await repository.importDocuments([
      captured.copyWith(
        card: captured.card.copyWith(
          id: id,
          cardFingerprint: fingerprint,
          cardType: CardTypes.chinaTunion,
          lastReadAt: const Value(1),
        ),
        batches: [
          captured.batches.single.copyWith(
            cardId: id,
            cardFingerprint: fingerprint,
          ),
        ],
      ),
    ]);
    final pending = CardArchiveDocument(
      card: const SavedCard(
        id: id,
        cardFingerprint: id,
        cardType: CardTypes.importedTuReader,
        identificationSource: 'tu_reader',
        createdAt: 1,
        updatedAt: 1,
      ),
      batches: const [],
      fieldObservationTimes: const {},
    );
    trace.reset();
    await expectLater(
      repository.previewImportDocuments([pending]),
      throwsFormatException,
    );
    expect(trace.returnedUnselectedSnapshot, isFalse);
    expect(trace.writes, 0);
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

  test('行旅录核对所有来源归属和转义键名，损坏的旧档案不影响其他卡', () async {
    const source = 'source-A';
    const database = {
      source: [
        {
          'card': {'card_id': source},
          'apps': [],
          'raw': [],
        },
      ],
    };
    for (final index in [299, 300]) {
      final owner = cards[index].copyWith(
        cardExtensions: const {'tuReaderDatabase': database},
      );
      final payload = index == 299
          ? owner.encode()
          : owner
                .encode()
                .replaceFirst('"tuReaderDatabase"', r'"tu\u0052eaderDatabase"')
                .replaceFirst('"source-A"', r'"source-\u0041"');
      await db.customStatement(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [payload, owner.card.id],
      );
    }
    for (final (index, payload) in [
      (1, '{broken'),
      (2, r'{"card":{"tuReaderDatabase":"{\"source-A\":[]}"}}'),
      (3, '{"card":{"tuReaderDatabase":"not JSON"}}'),
    ]) {
      await db.customStatement(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [payload, cards[index].card.id],
      );
    }
    final incoming = _document(999).copyWith(
      batches: const [],
      cardExtensions: const {'tuReaderDatabase': database},
    );
    trace.reset();
    final preview = await repository.previewImportDocuments([incoming]);
    expect(preview.sourceConflicts, {
      (source: source, cardId: cards[299].card.id, added: false),
      (source: source, cardId: cards[300].card.id, added: false),
      (source: source, cardId: incoming.card.id, added: true),
    });
    expect(trace.selects, 2);
    await expectLater(repository.importDocuments([incoming]), throwsStateError);
    await expectLater(
      repository.applyImportedRecordPreview(
        [incoming],
        {incoming.card.id: null},
        unassignedSources: {source},
      ),
      throwsStateError,
    );
    expect(trace.returnedUnselectedSnapshot, isFalse);
    expect(trace.writes, 0);
  });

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
