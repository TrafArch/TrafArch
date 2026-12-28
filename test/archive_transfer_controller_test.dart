import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_transfer_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_display_index.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_document_store.dart'
    as archive;
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/platform/storage/archive_document_store.dart';

ArchiveDisplayData _projectImport(
  ArchiveDisplayKey key,
  CardArchiveDocument doc,
) {
  return ArchiveDisplayData(
    identities: {doc.card.cardFingerprint},
    header: key.id,
    body: Uint8List.fromList(utf8.encode(key.revision)),
    annual: Uint8List.fromList([doc.importedRecords.length]),
  );
}

ArchiveDisplayData _failedImport(
  ArchiveDisplayKey key,
  CardArchiveDocument doc,
) => throw StateError('worker failed');

void main() {
  late AppDatabase db;
  late CardRepository repository;
  late _Documents store;
  late ArchiveTransferController controller;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = CardRepository(db);
    store = _Documents();
    controller = ArchiveTransferController(repository, store);
  });
  tearDown(() async {
    if (!controller.disposed) controller.dispose();
    await controller.finishWrites();
    await db.close();
  });

  Future<ArchiveImportPreview> planLarge() async {
    store.next = PickedArchiveDocument(
      name: 'large.json',
      content: _rows().replaceAll('001号站', '长名称' * 1700),
    );
    return (await controller.pickImport())!;
  }

  test('预览可提前投影，取消不落库，导入提交时展示索引已与修订一致', () async {
    final cancelled = await planLarge();
    cancelled.prepareDisplays(_projectImport);
    controller.discardPreview(cancelled);
    expect(await repository.getAllCards(), isEmpty);
    final preview = await planLarge();
    preview.prepareDisplays(_projectImport);
    expect(await repository.getAllCards(), isEmpty);
    await controller.confirmImport(preview);
    final card = (await repository.getAllCards()).single;
    final index = repository.displayIndex;
    expect(await index.pending(), isEmpty);
    final view = (await index.read(card.id))!;
    expect(utf8.decode(view.body), view.key.revision);
    expect((await index.forReport()).single.body, [2]);
    expect(
      (await repository.exportDocuments()).single.importedRecords,
      hasLength(2),
    );
  });

  test('确认前本机改名使预览投影失效，后台故障也不能阻止正常导入', () async {
    final first = await planLarge();
    first.prepareDisplays(_failedImport);
    await controller.confirmImport(first);
    final card = (await repository.getAllCards()).single;
    expect(await repository.displayIndex.pending(), hasLength(1));
    final next = await planLarge();
    next.prepareDisplays(_projectImport);
    await repository.renameCard(card.id, '改名后');
    await controller.confirmImport(next);
    expect((await repository.getAllCards()).single.customName, '改名后');
    expect(await repository.displayIndex.read(card.id), isNull);
    expect(await repository.displayIndex.pending(), hasLength(1));
  });

  test('字段导入示例仅将通勤卡的一笔确定扣款计入消费统计', () async {
    final sample = await File('docs/examples/trafarch-records.example.json')
        .readAsString();
    for (var i = 0; i < 2; i++) {
      store.next = PickedArchiveDocument(name: 'example.json', content: sample);
      await controller.confirmImport((await controller.pickImport())!);
    }
    final cards = await repository.getAllCards();
    expect(cards, hasLength(2));
    for (final card in cards) {
      final spending = projectGalleryArchiveSpending(
        await ArchiveHistory(repository).load(card.id),
      );
      if (card.officialName == '示例通勤卡') {
        expect(spending.format(spending.total), '¥3.00');
        expect(spending.entries, hasLength(1));
        expect(spending.daily, {DateTime.utc(2026, 10, 26): 300});
      } else {
        expect(card.officialName, '示例城市一卡通');
        expect(spending.entries, isEmpty);
      }
    }
  });

  test('格式文档中的五字段示例不含来源和记录类型，导入后仍统计三元扣款', () async {
    final formatGuide = await File('docs/JSON_ARCHIVE_FORMAT.md')
        .readAsString();
    final example = RegExp(r'```json\s*([\s\S]*?)\s*```')
        .firstMatch(formatGuide)!
        .group(1)!;
    store.next = PickedArchiveDocument(
      name: 'five-fields.json',
      content: example,
    );
    await controller.confirmImport((await controller.pickImport())!);
    final card = (await repository.getAllCards()).single;
    final history = await ArchiveHistory(repository).load(card.id);
    expect(history.importedRecords.single.keys.toSet(), {
      'time',
      'entry_station',
      'exit_station',
      'amount',
      'currency',
    });
    final spending = projectGalleryArchiveSpending(history);
    expect(spending.format(spending.total), '¥3.00');
    expect(spending.daily, {DateTime.utc(2026, 10, 26): 300});
  });

  const fields = {
    ArchiveExportField.cardName,
    ArchiveExportField.amount,
    ArchiveExportField.currency,
  };
  const first = {'card_name': 'A', 'amount': '-1.00', 'currency': 'CNY'};
  const second = {'card_name': 'B', 'amount': '-2.00', 'currency': 'CNY'};
  const third = {'card_name': 'A', 'amount': '-3.00', 'currency': 'CNY'};

  Future<ArchiveImportPreview> previewRows(
    List<Map<String, String>> rows, {
    Set<ArchiveExportField> selected = fields,
  }) async {
    store.next = PickedArchiveDocument(
      name: 'fields.json',
      content: jsonEncode({
        'format': 'trafarch.records',
        'version': 1,
        'exportedAt': '2026-10-26T12:00:00Z',
        'fields': [for (final f in selected) f.key],
        'records': rows,
      }),
    );
    return (await controller.pickImport())!;
  }

  for (final large in [false, true]) {
    test('跨卡批次 ID 冲突时禁止生成无法恢复的完整备份，大文件=$large', () async {
      await controller.confirmImport(await previewRows([first, second]));
      final cards = await repository.exportDocuments();
      final a = cards.singleWhere((d) => d.card.officialName == 'A');
      final b = cards.singleWhere((d) => d.card.officialName == 'B');
      final batch = CardReadBatch(
        id: 'same-id',
        cardId: b.card.id,
        cardFingerprint: b.card.cardFingerprint,
        readAt: 100,
        parseVersion: 1,
        payloadJson: '{"v":99,"capture":"B"}',
      );
      await repository.importDocuments([b.copyWith(batches: [batch])]);
      final full = ArchiveExportOptions(mode: ArchiveExportMode.fullBackup);
      await controller.export(options: full);
      expect(CardArchiveBundle.decode(store.saved!).cards, hasLength(2));
      store.saved = null;
      // The old index has B's batch only, but A's complete archive owns
      // a separate capture under the same ID.
      await archive.ArchiveDocumentStore(db).put(
        a.copyWith(
          batches: [
            batch.copyWith(
              cardId: a.card.id,
              cardFingerprint: a.card.cardFingerprint,
              payloadJson: '{"v":99,"capture":"A"}',
            ),
          ],
          extensions: {...a.extensions, if (large) 'text': 'x' * 65536},
        ),
      );
      await expectLater(
        controller.export(options: full),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            '导出提示',
            allOf(contains('批次'), contains('分卡')),
          ),
        ),
      );
      expect(store.saved, isNull);
      expect(controller.busy, isFalse);

      final originals = await repository.exportDocuments();
      expect(originals, hasLength(2));
      final files = <String>[];
      for (final original in originals) {
        await controller.export(options: full, cardIds: {original.card.id});
        files.add(store.saved!);
      }
      await controller.export(options: ArchiveExportOptions(fields: fields));
      expect(
        (jsonDecode(store.saved!) as Map)['records'],
        unorderedEquals([first, second]),
      );

      // Each backup must still restore its original evidence on its own.
      for (final original in originals) {
        await repository.deleteCard(original.card.id);
      }
      for (final (i, file) in files.indexed) {
        store.next = PickedArchiveDocument(name: 'single.json', content: file);
        await controller.confirmImport((await controller.pickImport())!);
        final restored = (await repository.exportDocuments()).single;
        expect(restored.encode(), originals[i].encode());
        await repository.deleteCard(restored.card.id);
      }
    });
  }

  for (final mismatch in ['id', 'fingerprint']) {
    test('所选卡片与档案原文的 $mismatch 不符时，单卡导出不能写出其他卡片的记录', () async {
      await controller.confirmImport(await previewRows([first, second]));
      final cards = await repository.exportDocuments();
      final selected = cards.singleWhere((d) => d.card.officialName == 'A');
      final other = cards.singleWhere((d) => d.card.officialName == 'B');
      final mixed = other.copyWith(
        extensions: {
          ...other.extensions,
          if (mismatch == 'fingerprint') 'extra': 'x' * 65536,
        },
        card: other.card.copyWith(
          id: mismatch == 'id' ? other.card.id : selected.card.id,
          cardFingerprint: mismatch == 'fingerprint'
              ? other.card.cardFingerprint
              : selected.card.cardFingerprint,
        ),
      );
      // Simulate a stale legacy index in the in-memory test database only.
      await db.customStatement(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [mixed.encode(), selected.card.id],
      );
      for (final mode in ArchiveExportMode.values) {
        await expectLater(
          controller.export(
            options: ArchiveExportOptions(mode: mode),
            cardIds: {selected.card.id},
          ),
          throwsFormatException,
        );
        // All-card exports carry the indexed owner to the decoder, including
        // in a worker isolate. Validation must still precede the file picker.
        await expectLater(
          controller.export(options: ArchiveExportOptions(mode: mode)),
          throwsFormatException,
        );
        expect(store.saved, isNull);
      }
      await expectLater(
        ArchiveHistory(repository).load(selected.card.id),
        throwsFormatException,
      );
      await expectLater(
        repository.renameCard(selected.card.id, '新名字'),
        throwsFormatException,
      );
      final unchanged = await repository.watchCard(selected.card.id).first;
      expect(unchanged!.customName, isNull);
      await controller.export(
        options: ArchiveExportOptions(fields: fields),
        cardIds: {other.card.id},
      );
      expect((jsonDecode(store.saved!) as Map)['records'], [second]);
    });
  }

  test('跨卡交错的字段文件再次按卡导出导入，三笔交易不会翻倍', () async {
    await controller.confirmImport(await previewRows([first, second, third]));
    final before = await repository.getAllCards();
    expect(before, hasLength(2));
    await controller.export(options: ArchiveExportOptions(fields: fields));
    store.next = PickedArchiveDocument(
      name: 'again.json',
      content: store.saved!,
    );
    final again = (await controller.pickImport())!;
    expect(again.result.insertedCards, 0);
    expect(again.result.mergedCards, 2);
    expect(again.result.addedRecords, 0);
    await controller.confirmImport(again);
    final swapped = await previewRows([second, first, third]);
    expect((await controller.confirmImport(swapped)).insertedCards, 0);
    final cards = await repository.exportDocuments();
    expect(
      cards.map((d) => d.card.id),
      unorderedEquals(before.map((c) => c.id)),
    );
    expect(cards.expand((d) => d.importedRecords), hasLength(3));
    final history = await ArchiveHistory(repository).loadAll();
    expect(
      history.map((h) => projectGalleryArchiveSpending(h).total),
      unorderedEquals([400, 200]),
    );
  });

  test('卡内顺序、重复次数、金额或所选字段变化时仍按不同文件处理', () async {
    await controller.confirmImport(await previewRows([first, second, third]));
    for (final rows in [
      [third, second, first],
      [first, second, third, first],
      [
        first,
        {...second, 'amount': '-2.10'},
        third,
      ],
    ]) {
      expect((await previewRows(rows)).result.insertedCards, 2);
    }
    final changed = await previewRows(
      [first, second, third],
      selected: {...fields, ArchiveExportField.entryStation},
    );
    expect(changed.result.insertedCards, 2);
  });

  test('原文件再次导入能沿用旧版交错行顺序生成的两张卡和自定义名', () async {
    // The former v1 namespace included the exact A, B, A input order.
    const a =
        '8bac0d2606c51db8bc0102e70444e83b8ca3cc3595fd936ab63b3febc343000b';
    const b =
        'f60e79e0642f137fa7d689d34b0808ce73bcfaac8e560d7ab762921786123602';
    await repository.importDocuments([
      for (final key in [a, b])
        CardArchiveDocument(
          card: SavedCard(
            id: 'json-$key',
            cardFingerprint: 'json-import:v1:$key',
            cardType: CardTypes.importedJson,
            identificationSource: 'json_import',
            customName: '旧版${key == a ? '通勤卡' : '备用卡'}',
            createdAt: 1,
            updatedAt: 1,
          ),
          fieldObservationTimes: const {},
          batches: const [],
          importedRecords: key == a ? [first, third] : [second],
          extensions: const {'importOrigin': 'selected_records'},
        ),
    ]);
    final preview = await previewRows([first, second, third]);
    expect(preview.result.insertedCards, 0);
    expect((await controller.confirmImport(preview)).skippedRecords, 3);
    final saved = await repository.getAllCards();
    expect(saved.map((c) => c.customName), unorderedEquals(['旧版通勤卡', '旧版备用卡']));
    expect(saved.map((c) => c.id), unorderedEquals(['json-$a', 'json-$b']));
  });

  test('selected JSON previews without writing, imports and reexports only selected fields', () async {
    store.next = PickedArchiveDocument(name: 'records.json', content: _rows());
    final preview = (await controller.pickImport())!;
    expect(preview.isPartial, isTrue);
    expect(preview.recordCount, 2);
    expect(await repository.getAllCards(), isEmpty);
    await controller.confirmImport(preview);
    final card = (await repository.getAllCards()).single;
    final history = await ArchiveHistory(repository).load(card.id);
    expect(history.importedRecords, hasLength(2));
    expect(history.importedRecords.first['card_number'], '000123');
    expect(history.batches, isEmpty);
    await controller.export(
      options: ArchiveExportOptions(
        fields: {ArchiveExportField.entryStation, ArchiveExportField.amount},
      ),
    );
    final output = jsonDecode(store.saved!) as Map<String, dynamic>;
    expect(output['format'], 'trafarch.records');
    final records = output['records'] as List;
    expect(records, hasLength(2));
    expect(records.first.keys.toSet(), {'entry_station', 'amount'});
    expect(records.first['entry_station'], '001号站');
    expect(store.saved, isNot(contains('000123')));
  });

  test(
    'repeat imports are idempotent while equal rows in one file survive',
    () async {
      for (var i = 0; i < 2; i++) {
        store.next = PickedArchiveDocument(name: 'same.json', content: _rows());
        await controller.confirmImport((await controller.pickImport())!);
      }
      final card = (await repository.getAllCards()).single;
      expect(
        (await ArchiveHistory(repository).load(card.id)).importedRecords,
        hasLength(2),
      );
    },
  );

  test('完整备份中的非文本值不会阻断其他记录按字段导出或泄露未选字段', () async {
    store.next = PickedArchiveDocument(name: 'records.json', content: _rows());
    await controller.confirmImport((await controller.pickImport())!);
    final backup = ArchiveExportOptions(mode: ArchiveExportMode.fullBackup);
    await controller.export(options: backup);
    final file = jsonDecode(store.saved!) as Map<String, dynamic>;
    final rows = file['cards'].single['importedRecords'] as List;
    rows[1] = {
      'entry_station': 12,
      'amount': -2.5,
      'time': true,
      'station_code': '0008',
      'card_number': '000123',
      'source': '未选来源',
    };
    await repository.deleteCard((await repository.getAllCards()).single.id);
    store.next = PickedArchiveDocument(
      name: 'backup.json',
      content: jsonEncode(file),
    );
    final preview = (await controller.pickImport())!;
    expect(preview.recordCount, 2);
    await controller.confirmImport(preview);
    await controller.export(
      options: ArchiveExportOptions(
        fields: {
          ArchiveExportField.entryStation,
          ArchiveExportField.amount,
          ArchiveExportField.time,
          ArchiveExportField.stationCode,
        },
      ),
    );
    final selected = jsonDecode(store.saved!) as Map<String, dynamic>;
    expect(selected['records'], [
      {'entry_station': '001号站', 'amount': '2.50'},
      {
        'entry_station': null,
        'amount': null,
        'time': null,
        'station_code': '0008',
      },
    ]);
    expect(store.saved, isNot(contains('000123')));
    expect(store.saved, isNot(contains('未选来源')));
    await controller.export(options: backup);
    expect(jsonDecode(store.saved!)['cards'].single['importedRecords'], rows);
  });

  test('full backup restores imported rows into a clean database', () async {
    store.next = PickedArchiveDocument(name: 'rows.json', content: _rows());
    await controller.confirmImport((await controller.pickImport())!);
    const originalName = '东\uFEFF站';
    final source = (await repository.getAllCards()).single;
    await repository.renameCard(source.id, originalName);
    await controller.export(
      options: ArchiveExportOptions(mode: ArchiveExportMode.fullBackup),
    );
    final target = AppDatabase(NativeDatabase.memory());
    final targetStore = _Documents()
      ..next = PickedArchiveDocument(
        name: 'backup.json',
        content: '\uFEFF${store.saved!}',
      );
    final targetRepository = CardRepository(target);
    final restore = ArchiveTransferController(targetRepository, targetStore);
    try {
      final preview = (await restore.pickImport())!;
      expect(preview.isPartial, isFalse);
      await restore.confirmImport(preview);
      final restored = (await targetRepository.getAllCards()).single;
      expect(restored.customName, originalName);
      expect(
        (await ArchiveHistory(targetRepository).load(restored.id))
            .importedRecords,
        hasLength(2),
      );
    } finally {
      restore.dispose();
      await restore.finishWrites();
      await target.close();
    }
  });

  test('large offline files keep all 1000 rows through preview, field export and backup', () async {
    final input = jsonDecode(_rows()) as Map<String, dynamic>;
    input['records'] = [
      for (var i = 0; i < 1000; i++)
        {
          'card_number': '0088',
          'entry_station': '测试换乘站第$i站（原始记录）',
          'amount': '2.50',
        },
    ];
    final content = jsonEncode(input);
    expect(utf8.encode(content).length, greaterThan(65536));
    store.next = PickedArchiveDocument(name: 'volume.json', content: content);
    final preview = (await controller.pickImport())!;
    expect(preview.recordCount, 1000);
    await controller.confirmImport(preview);
    await controller.export(
      options: ArchiveExportOptions(fields: {ArchiveExportField.entryStation}),
    );
    final rows = (jsonDecode(store.saved!) as Map)['records'] as List;
    expect(rows, hasLength(1000));
    expect(rows.last, {'entry_station': '测试换乘站第999站（原始记录）'});
    await controller.export(
      options: ArchiveExportOptions(mode: ArchiveExportMode.fullBackup),
    );
    store.next = PickedArchiveDocument(
      name: 'complete.json',
      content: store.saved!,
    );
    final full = (await controller.pickImport())!;
    expect(full.result.skippedRecords, 1000);
    expect(full.isPartial, isFalse);
  });

  test(
    'cancel, malformed JSON, future version and stale preview never write',
    () async {
      expect(await controller.pickImport(), isNull);
      store.next = const PickedArchiveDocument(name: 'bad.json', content: '{');
      await expectLater(controller.pickImport(), throwsFormatException);
      store.next = const PickedArchiveDocument(
        name: 'future.json',
        content: '{"format":"trafarch.archive","version":99,"cards":[]}',
      );
      await expectLater(controller.pickImport(), throwsFormatException);
      store.next = PickedArchiveDocument(name: 'good.json', content: _rows());
      final first = (await controller.pickImport())!;
      store.next = PickedArchiveDocument(name: 'good.json', content: _rows());
      final latest = (await controller.pickImport())!;
      await expectLater(controller.confirmImport(first), throwsStateError);
      expect(await repository.getAllCards(), isEmpty);
      await controller.confirmImport(latest);
      await expectLater(controller.confirmImport(latest), throwsStateError);
    },
  );

  test('busy and disposal cannot start a late database import', () async {
    final pending = Completer<PickedArchiveDocument?>();
    store.pending = pending.future;
    final opening = controller.pickImport();
    expect(controller.busy, isTrue);
    await expectLater(controller.pickImport(), throwsStateError);
    controller.dispose();
    pending.complete(
      PickedArchiveDocument(name: 'late.json', content: _rows()),
    );
    await expectLater(opening, throwsStateError);
    await controller.finishWrites();
    expect(await repository.getAllCards(), isEmpty);
  });

  test(
    'cards without records require full backup before opening save picker',
    () async {
      await repository.saveIdentity(
        fingerprint: 'empty-card',
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      );
      await expectLater(
        controller.export(options: ArchiveExportOptions()),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('完整备份'),
          ),
        ),
      );
      expect(store.saved, isNull);
      await controller.export(
        options: ArchiveExportOptions(mode: ArchiveExportMode.fullBackup),
      );
      expect((jsonDecode(store.saved!) as Map)['cards'], hasLength(1));
    },
  );

  test(
    'unsupported backup envelope metadata is rejected without data loss',
    () async {
      await repository.saveIdentity(
        fingerprint: 'source',
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
      );
      await controller.export(
        options: ArchiveExportOptions(mode: ArchiveExportMode.fullBackup),
      );
      final json = jsonDecode(store.saved!) as Map<String, dynamic>;
      json['futureMetadata'] = {'001': 'kept'};
      store.next = PickedArchiveDocument(
        name: 'extended.json',
        content: jsonEncode(json),
      );
      await expectLater(
        controller.pickImport(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('扩展'),
          ),
        ),
      );
      expect((await repository.getAllCards()).single.cardFingerprint, 'source');
    },
  );

  test('大文件中最后一条记录损坏时保留原档案且不产生可确认的预览', () async {
    await repository.saveIdentity(
      fingerprint: 'untouched',
      identity: const CardArchiveIdentity(cardType: 'test'),
    );
    final input = jsonDecode(_rows()) as Map<String, dynamic>;
    input['records'] = [
      {'card_number': '123', 'entry_station': '长' * 24000, 'amount': '2.50'},
      {'card_number': '456', 'amount': 12},
    ];
    store.next = PickedArchiveDocument(
      name: 'invalid.json',
      content: jsonEncode(input),
    );
    await expectLater(controller.pickImport(), throwsFormatException);
    expect(
      (await repository.getAllCards()).single.cardFingerprint,
      'untouched',
    );
    expect(controller.busy, isFalse);
  });
}

String _rows() => jsonEncode({
  'format': 'trafarch.records',
  'version': 1,
  'exportedAt': '2026-10-26T12:00:00Z',
  'fields': ['card_number', 'entry_station', 'amount'],
  'records': List.generate(
    2,
    (_) => {
      'card_number': '000123',
      'entry_station': '001号站',
      'amount': '2.50',
    },
  ),
});

class _Documents implements ArchiveDocumentStore {
  PickedArchiveDocument? next;
  Future<PickedArchiveDocument?>? pending;
  String? saved;
  @override
  Future<PickedArchiveDocument?> openJson() async => pending ?? next;
  @override
  Future<String?> saveJson(String fileName, String content) async {
    saved = content;
    return 'content://exports/$fileName';
  }
}
