import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_document_store.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  test('确认改名时原卡已删除不能报成功，撤回后仍可改名', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CardRepository(db);
    await repository.saveIdentity(
      fingerprint: 'tu:00123',
      identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      cardNumber: '00123',
    );
    final card = (await repository.getAllCards()).single;
    final deletion = await repository.deleteCardWithUndo(card.id);
    await expectLater(
      repository.renameCard(card.id, '迟到的改名'),
      throwsStateError,
    );
    expect(await repository.getAllCards(), isEmpty);
    expect(await repository.undoCardDeletion(deletion!), isTrue);
    expect((await repository.getAllCards()).single, card);
    await repository.renameCard(card.id, '新的名字');
    expect((await repository.getAllCards()).single.customName, '新的名字');
  });

  test('saving and renaming keep a versioned persisted JSON archive', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CardRepository(db);
    await repository.saveIdentity(
      fingerprint: 'tu:00123',
      identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      cardNumber: '00123',
      readAt: DateTime.fromMillisecondsSinceEpoch(100, isUtc: true),
    );
    final tables = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type='table'")
        .get();
    expect(
      tables.map((r) => r.read<String>('name')),
      contains('archive_documents'),
    );
    final card = await db.select(db.savedCards).getSingle();
    await repository.renameCard(card.id, '通勤 001');
    final stored = await db
        .customSelect('SELECT payload_json,dirty FROM archive_documents')
        .getSingle();
    final document = jsonDecode(stored.read<String>('payload_json')) as Map;
    expect(document['format'], 'trafarch.card');
    expect(document['version'], 1);
    expect(document['card']['cardNumber'], '00123');
    expect(document['card']['customName'], '通勤 001');
    expect(document['batches'], hasLength(1));
    expect(stored.read<int>('dirty'), 0);
    expect(db.schemaVersion, 8);
    await repository.deleteCard(card.id);
    expect(
      await db.customSelect('SELECT * FROM archive_documents').get(),
      isEmpty,
    );
  });

  Future<CardArchiveDocument> withUnindexedBatch(CardRepository repo) async {
    await repo.saveIdentity(
      fingerprint: 'test:old-index',
      identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      readAt: DateTime.fromMillisecondsSinceEpoch(300),
    );
    final original = (await repo.exportDocuments()).single;
    final older = original.batches.single.copyWith(
      id: 'previous-capture',
      payloadJson: '{"v":99,"data":"retained"}',
      readAt: 100,
    );
    final complete = original.copyWith(
      batches: [...original.batches, older],
      batchExtensions: {
        older.id: {'note': '保留原批次'},
      },
      fieldObservationTimes: {...original.fieldObservationTimes, 'future': 100},
    );
    // A clean canonical document can contain more than the legacy indexes.
    await ArchiveDocumentStore(repo.db).put(complete);
    return complete;
  }

  test('批次索引不完整时，改名和清除名称保留档案独有的批次、扩展和观察时间', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    for (final name in ['通勤', null]) {
      await repo.renameCard(complete.card.id, name);
      final saved = (await repo.exportDocuments()).single;
      expect(saved.card.customName, name);
      expect(saved.batches, complete.batches);
      expect(saved.batchExtensions, complete.batchExtensions);
      expect(saved.fieldObservationTimes, complete.fieldObservationTimes);
    }
  });

  for (final undo in [false, true]) {
    test('同卡再次保存保留完整档案中尚未索引的批次，删除撤回=$undo', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = CardRepository(db);
      final complete = await withUnindexedBatch(repo);
      if (undo) {
        final deletion = await repo.deleteCardWithUndo(complete.card.id);
        expect(await repo.undoCardDeletion(deletion!), isTrue);
        expect(
          (await repo.exportDocuments()).single.encode(),
          complete.encode(),
        );
      }
      await repo.saveIdentity(
        fingerprint: complete.card.cardFingerprint,
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
        balanceFen: 123,
        currencyCode: 'CNY',
        readAt: DateTime.fromMillisecondsSinceEpoch(400),
      );
      final saved = (await repo.exportDocuments()).single;
      expect(saved.card.balanceFen, 123);
      expect(saved.batches, hasLength(3));
      expect(saved.batches, containsAll(complete.batches));
      expect(saved.batchExtensions, complete.batchExtensions);
      expect(saved.fieldObservationTimes['future'], 100);
      expect(await repo.watchBatches(saved.card.id).first, saved.batches);
    });
  }

  test('恢复备份时完整档案独有的同 ID 批次也必须核对原文', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    final conflict = complete.copyWith(
      batches: [
        complete.batches.last.copyWith(payloadJson: '{"v":99,"data":"other"}'),
      ],
    );
    await expectLater(
      repo.previewImportDocuments([conflict]),
      throwsFormatException,
    );
    await expectLater(repo.importDocuments([conflict]), throwsFormatException);
    expect((await repo.exportDocuments()).single.encode(), complete.encode());
    expect(await repo.watchBatches(complete.card.id).first, hasLength(1));
    for (final report in [
      await repo.previewImportDocuments([complete]),
      await repo.importDocuments([complete]),
    ]) {
      expect(report.skippedBatches, 2);
      expect(report.addedBatches, 0);
    }
    final restored = (await repo.exportDocuments()).single;
    expect(restored.batches, complete.batches);
    expect(restored.batchExtensions, complete.batchExtensions);
    expect(await repo.watchBatches(complete.card.id).first, complete.batches);
  });

  CardArchiveDocument otherOwner(CardArchiveDocument complete) =>
      CardArchiveDocument(
        card: complete.card.copyWith(
          id: 'second',
          cardFingerprint: 'test:second',
        ),
        batches: [
          complete.batches.last.copyWith(
            cardId: 'second',
            cardFingerprint: 'test:second',
            payloadJson: '{"v":99,"data":"other"}',
          ),
        ],
        fieldObservationTimes: const {},
      );

  test('撤回期间另一个备份占用档案独有批次时保留新卡，解除冲突后可重试', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    final deletion = (await repo.deleteCardWithUndo(complete.card.id))!;
    final other = otherOwner(complete);
    await repo.importDocuments([other]);
    await expectLater(repo.undoCardDeletion(deletion), throwsFormatException);
    expect((await repo.exportDocuments()).single.encode(), other.encode());
    await repo.deleteCard(other.card.id);
    expect(await repo.undoCardDeletion(deletion), isTrue);
    expect((await repo.exportDocuments()).single.encode(), complete.encode());
  });

  for (final raw in [
    '{"format":"other","version":1,"batches":[{"id":"previous-capture"}]}',
    '{"format":"trafarch.card","version":true,"batches":[{"id":"previous-capture"}]}',
    '{"format":"trafarch.card","version":99,"batches":[{"id":"previous-capture"}]}',
    '{"format":"trafarch.card","version":1,"batches":{"extra":{"id":"previous-capture"}}}',
  ]) {
    test('核对其他卡批次时不误认未知格式或非列表字段 $raw', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = CardRepository(db);
      final complete = await withUnindexedBatch(repo);
      await db.customStatement(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [raw, complete.card.id],
      );
      final other = otherOwner(complete);
      expect((await repo.previewImportDocuments([other])).insertedCards, 1);
      expect((await repo.importDocuments([other])).insertedCards, 1);
      final restored = await db
          .customSelect('SELECT payload_json FROM archive_documents')
          .get();
      expect(restored.map((r) => r.read<String>('payload_json')), contains(raw));
      expect(await repo.watchBatches(other.card.id).first, other.batches);
    });
  }

  test('撤回时不把损坏或未来版本档案里的同名字段解释为当前批次', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    final id = complete.card.id;
    for (final raw in [
      '{broken',
      '{"format":"trafarch.card","version":true,"batches":[{"id":"previous-capture"}]}',
      '{"format":"trafarch.card","version":99,"batches":[{"id":"previous-capture"}]}',
      '{"format":"trafarch.card","version":1,"batches":{"extra":{"id":"previous-capture"}}}',
    ]) {
      await db.customStatement(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [raw, id],
      );
      final deletion = (await repo.deleteCardWithUndo(id))!;
      final other = otherOwner(complete);
      await repo.importDocuments([other]);
      expect(await repo.undoCardDeletion(deletion), isTrue);
      final restored = await db
          .customSelect('SELECT payload_json FROM archive_documents')
          .get();
      expect(restored.map((r) => r.read<String>('payload_json')), contains(raw));
      await repo.deleteCard(other.card.id);
    }
  });

  for (final (rawId, textId) in [
    (true, '1'),
    (1, '1'),
    ([1], '[1]'),
    ({'n': 1}, '{"n":1}'),
  ]) {
    test('恢复和撤回时不把非文本批次 ID $rawId 当成另一张卡的文本 ID', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = CardRepository(db);
      final complete = await withUnindexedBatch(repo);
      final other = otherOwner(complete);
      final incoming = other.copyWith(
        batches: [other.batches.single.copyWith(id: textId)],
      );
      // The exact same spelling as a genuine text ID still reserves it.
      await ArchiveDocumentStore(db).put(
        complete.copyWith(
          batches: [complete.batches.last.copyWith(id: textId)],
        ),
      );
      await expectLater(
        repo.previewImportDocuments([incoming]),
        throwsFormatException,
      );
      final raw = jsonEncode({
        'format': CardArchiveDocument.format,
        'version': CardArchiveDocument.version,
        'batches': [
          'not JSON',
          {'id': rawId},
        ],
      });
      await db.customStatement(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [raw, complete.card.id],
      );
      expect((await repo.previewImportDocuments([incoming])).insertedCards, 1);
      expect((await repo.importDocuments([incoming])).insertedCards, 1);
      final deleted = await repo.deleteCardWithUndo(complete.card.id);
      expect(await repo.undoCardDeletion(deleted!), isTrue);
      expect(await repo.watchBatches(incoming.card.id).first, incoming.batches);
      final stored = await db
          .customSelect('SELECT payload_json FROM archive_documents')
          .get();
      expect(stored.map((r) => r.read<String>('payload_json')), contains(raw));
    });
  }

  test('数值版本 1.0 和转义的字段名、批次 ID 仍阻止跨卡恢复和撤回', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    final raw = complete
        .encode()
        .replaceFirst('"version":1', '"version":1.0')
        .replaceFirst('"batches"', r'"\u0062atches"')
        .replaceFirst(
          '"id":"previous-capture"',
          r'"i\u0064":"previous-\u0063apture"',
        );
    expect(CardArchiveDocument.decode(raw).toJson(), complete.toJson());
    await db.customStatement(
      'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
      [raw, complete.card.id],
    );
    final other = otherOwner(complete);
    await expectLater(
      repo.previewImportDocuments([other]),
      throwsFormatException,
    );
    await expectLater(repo.importDocuments([other]), throwsFormatException);
    final deleted = await repo.deleteCardWithUndo(complete.card.id);
    await repo.importDocuments([other]);
    await expectLater(repo.undoCardDeletion(deleted!), throwsFormatException);
    expect((await repo.exportDocuments()).single.toJson(), other.toJson());
  });

  test('恢复备份不能占用另一张卡未入索引的批次，也不能借补齐操作覆盖它', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    final other = otherOwner(complete);
    await expectLater(
      repo.previewImportDocuments([other]),
      throwsFormatException,
    );
    await expectLater(repo.importDocuments([other]), throwsFormatException);
    expect((await repo.getAllCards()).single, complete.card);

    // Also simulate an existing cross-card collision in the old indexes.
    final partial = complete.copyWith(batches: [complete.batches.first]);
    await ArchiveDocumentStore(db).put(partial);
    await repo.importDocuments([other]);
    await ArchiveDocumentStore(db).put(complete);
    await expectLater(
      repo.previewImportDocuments([partial]),
      throwsFormatException,
    );
    await expectLater(repo.importDocuments([partial]), throwsFormatException);
    expect(await repo.watchBatches(other.card.id).first, other.batches);
    expect(
      (await repo.exportDocuments()).map((doc) => doc.encode()),
      unorderedEquals([complete.encode(), other.encode()]),
    );
  });

  test('恢复备份中只存在于旧索引的相同批次，原文和扩展都回到完整档案', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    await repo.importDocuments([complete]);
    final partial = complete.copyWith(batches: [complete.batches.first]);
    await ArchiveDocumentStore(db).put(partial);
    expect(await repo.watchBatches(complete.card.id).first, complete.batches);
    await repo.importDocuments([partial]);
    expect((await repo.exportDocuments()).single.batches, partial.batches);
    final restoredReport = await repo.importDocuments([complete]);
    final restored = (await repo.exportDocuments()).single;
    expect(restored.batches, complete.batches);
    expect(restored.batchExtensions, complete.batchExtensions);
    expect(restoredReport.addedBatches, 1);
    expect((await repo.importDocuments([complete])).addedBatches, 0);
  });

  test('与档案独有批次完全相同的读取仍复用原来的 ID 和首次时间', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    await repo.saveIdentity(
      fingerprint: complete.card.cardFingerprint,
      identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      sessionDataJson: complete.batches.last.payloadJson,
      readAt: DateTime.fromMillisecondsSinceEpoch(400),
    );
    final saved = (await repo.exportDocuments()).single;
    expect(saved.card.lastReadAt, 400);
    expect(saved.batches, complete.batches);
    expect(saved.batchExtensions, complete.batchExtensions);
    expect(await repo.watchBatches(saved.card.id).first, saved.batches);
  });

  test('同 ID 批次的索引和原文冲突时，同卡保存回滚并保留两处证据', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CardRepository(db);
    final complete = await withUnindexedBatch(repo);
    final index = (await repo.watchBatches(complete.card.id).first).single;
    final conflicting = complete.copyWith(
      batches: [
        index.copyWith(payloadJson: '{"v":99,"data":"conflict"}'),
        complete.batches.last,
      ],
    );
    await ArchiveDocumentStore(db).put(conflicting);
    await expectLater(
      repo.saveIdentity(
        fingerprint: complete.card.cardFingerprint,
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
        balanceFen: 123,
        currencyCode: 'CNY',
      ),
      throwsFormatException,
    );
    expect((await repo.exportDocuments()).single.encode(), conflicting.encode());
    expect(await repo.watchBatches(complete.card.id).first, [index]);
    expect((await repo.getAllCards()).single, complete.card);
  });

  test(
    'v6 migration preserves raw malformed evidence and observation times',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'trafarch-json-v7-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/archive.sqlite');
      var db = AppDatabase(NativeDatabase(file));
      final repository = CardRepository(db);
      await repository.saveIdentity(
        fingerprint: 'cu:0007',
        identity: const CardArchiveIdentity(cardType: 'city_union'),
        cardNumber: '0007',
        sessionDataJson: '{bad legacy raw',
        balanceFen: 0,
        currencyCode: null,
        readAt: DateTime.fromMillisecondsSinceEpoch(200, isUtc: true),
      );
      final card = await db.select(db.savedCards).getSingle();
      final batch = await db.select(db.cardReadBatches).getSingle();
      await db.customStatement('DROP TABLE IF EXISTS archive_documents');
      await db.customStatement('PRAGMA user_version=6');
      await db.close();
      db = AppDatabase(NativeDatabase(file));
      try {
        final stored = await db
            .customSelect('SELECT payload_json FROM archive_documents')
            .getSingle();
        final document = jsonDecode(stored.read<String>('payload_json')) as Map;
        expect(document['card'], card.toJson());
        expect(document['batches'], [batch.toJson()]);
        expect(document['fieldObservationTimes']['balanceFen'], 200);
        expect(document['card']['sessionDataJson'], '{bad legacy raw');
        expect(document['card']['currencyCode'], isNull);
        final before = stored.read<String>('payload_json');
        await db.close();
        db = AppDatabase(NativeDatabase(file));
        expect(
          (await db
                  .customSelect('SELECT payload_json FROM archive_documents')
                  .getSingle())
              .read<String>('payload_json'),
          before,
        );
      } finally {
        await db.close();
      }
    },
  );

  test(
    'legacy direct index writes refresh before canonical history reads',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = CardRepository(db);
      await repository.saveIdentity(
        fingerprint: 'tu:999',
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      );
      final card = await db.select(db.savedCards).getSingle();
      await (db.update(db.savedCards)..where((t) => t.id.equals(card.id)))
          .write(const SavedCardsCompanion(customName: Value('外部旧写入')));
      final history = await repository.getArchiveRows(card.id);
      expect(history.card!.customName, '外部旧写入');
      final stored = await db
          .customSelect('SELECT payload_json,dirty FROM archive_documents')
          .getSingle();
      expect(
        (jsonDecode(stored.read<String>('payload_json'))
            as Map)['card']['customName'],
        '外部旧写入',
      );
      expect(stored.read<int>('dirty'), 0);
    },
  );
}
