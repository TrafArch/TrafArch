import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart' show Size, SizedBox;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_transfer_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_card_info.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/archive_document_store.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_async.dart';
import 'support/online_reference_fixture.dart';
import 'support/test_database.dart';
import 'support/tu_scenario.dart';

class _ImportApp extends AppDependencies {
  _ImportApp(this._transfer)
    : super(
        database: _transfer.repository.db,
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      ) {
    super.archiveTransfer.dispose();
  }

  final ArchiveTransferController _transfer;

  @override
  ArchiveTransferController get archiveTransfer => _transfer;
}

final class _Picker implements ArchiveDocumentStore, ArchiveFilePicker {
  PickedArchiveFile? file;
  String? saved;

  @override
  Future<PickedArchiveFile?> openImport() async => file;

  @override
  Future<PickedArchiveDocument?> openJson() => throw UnimplementedError();

  @override
  Future<String?> saveJson(String fileName, String content) async {
    saved = content;
    return fileName;
  }
}

extension on CardArchiveDocument {
  Iterable<TuReaderFields> get readerHistory =>
      tuReaderStoredCards(cardExtensions, includeHistory: true);

  List<TuReaderFields> get readerApps =>
      tuReaderMatchedApplications(cardExtensions);
}

extension on Iterable<CardArchiveDocument> {
  CardArchiveDocument singleById(String id) =>
      singleWhere((d) => d.card.id == id);
  CardArchiveDocument get singleWithoutRows =>
      singleWhere((d) => d.importedRecords.isEmpty);
  CardArchiveDocument get singleWithRows =>
      singleWhere((d) => d.importedRecords.isNotEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Picker picker;
  late CardRepository repository;
  late ArchiveTransferController transfer;
  late Directory temp;
  KnowledgeBase? knowledge;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = CardRepository(db);
    picker = _Picker();
    knowledge = null;
    temp = Directory.systemTemp.createTempSync('trafarch-tu-reader-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => temp.path);
    transfer = ArchiveTransferController(
      repository,
      picker,
      knowledge: () => knowledge,
    );
  });
  tearDown(() async {
    transfer.dispose();
    knowledge?.close();
    await db.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await temp.delete(recursive: true);
  });

  Future<ArchiveImportPreview> previewOne([
    String exclude = 'unselected',
  ]) async {
    await transfer.pickImport();
    return transfer.previewTuReader(excluded: {exclude});
  }

  Future<void> importOne({String exclude = 'unselected'}) async {
    await transfer.confirmImport(await previewOne(exclude));
  }

  Future<CardArchiveDocument> singleDocument() async =>
      (await repository.exportDocuments()).single;

  Future<void> restore(String id, CardArchiveDocument document) async {
    await repository.deleteCard(id);
    await repository.importDocuments([document]);
  }

  Future<void> savePhysical(String fingerprint, int balance) =>
      repository.saveIdentity(
        fingerprint: fingerprint,
        identity: const CardArchiveIdentity(cardType: CardTypes.chinaTunion),
        balanceFen: balance,
      );

  void expectUnchanged(
    List<CardArchiveDocument> documents,
    CardArchiveDocument before,
  ) {
    expect(documents.singleById(before.card.id).toJson(), before.toJson());
  }

  PickedArchiveFile cardFixture({
    String aid = 'A000000632010105',
    String? hex,
    int readAt = 2,
    bool publicFile = true,
  }) => _createFixture(
    temp.createTempSync(),
    cardInfo: true,
    publicAid: aid,
    publicHex: hex,
    appReadAt: readAt,
    publicFile: publicFile,
  );

  Future<KnowledgeBase> cityReference() =>
      KnowledgeBase.load(stationScenario((data) => data.city('2900', '示例城市')));

  testWidgets('行旅录选卡取消不匹配，确认选卡后仅预览勾选的交易一次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 892);
    addTearDown(tester.view.reset);
    picker.file = _createFixture(temp, secondTransaction: true);
    var matches = 0;
    final app = _ImportApp(
      ArchiveTransferController(
        repository,
        picker,
        knowledge: () {
          matches++;
          return knowledge;
        },
      ),
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.pumpWidget(GalleryApp(liveApp: app));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    final import = find.text('导入卡片记录');
    await tester.scrollGalleryTo(import, 150);
    Future<void> openSelection() async {
      await tester.tap(import);
      await tester.waitForText('选择行旅录卡片', '应先显示可选择的行旅录卡片');
      await tester.pumpAndSettle();
      expect(app.archiveTransfer.busy, isFalse);
      expect(app.archiveTransfer.hasPendingImport, isTrue);
      expect(matches, 0);
    }

    await openSelection();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(app.archiveTransfer.hasPendingImport, isFalse);
    expect(matches, 0);
    await openSelection();
    await tester.tap(find.text('第二张卡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匹配并预览'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 张卡片 · 3 条交易'), findsOneWidget);
    expect(matches, 1);
    expect(await tester.runAsync(repository.getAllCards), isEmpty);
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(repository.getAllCards), hasLength(1));
    expect(app.archiveTransfer.hasPendingImport, isFalse);
    expect(matches, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  for (final reopen in [false, true]) {
    test('行旅录弹窗释放文件操作，旧选择不能替换新预览 重新选文件=$reopen', () async {
      picker.file = _createFixture(temp, secondTransaction: true);
      late ArchiveImportPreview current;
      final stale = await transfer.pickImportWithSelection((_) async {
        expect(transfer.busy, isFalse);
        await transfer.finishWrites();
        current = reopen
            ? (await transfer.pickImport())!
            : await transfer.previewTuReader();
        return (excluded: {'unselected'}, targets: <String, String>{});
      });
      expect(stale, isNull);
      expect(current.cardCount, 2);
      await transfer.confirmImport(current);
      expect(await repository.getAllCards(), hasLength(2));
    });
  }

  test('行旅录选卡异常或目标失效时释放档案并允许重试', () async {
    picker.file = _createFixture(temp);
    await expectLater(
      transfer.pickImportWithSelection((_) async => throw StateError('关闭')),
      throwsStateError,
    );
    expect(transfer.hasPendingImport, isFalse);
    await expectLater(
      transfer.pickImportWithSelection(
        (_) async =>
            (excluded: {'unselected'}, targets: {'card-fixture': 'missing'}),
      ),
      throwsFormatException,
    );
    expect(transfer.hasPendingImport, isFalse);
    expect(transfer.busy, isFalse);
    expect(await repository.getAllCards(), isEmpty);
  });

  test('行旅录全部来源冲突时保留原错误，不打开无法提交的选择框', () async {
    picker.file = _createFixture(temp, sourceId: ' unselected ');
    await expectLater(
      transfer.pickImportWithSelection((_) async => fail('没有可选卡片')),
      throwsA(
        isA<FormatException>().having((e) => e.message, '原因', contains('标识冲突')),
      ),
    );
    expect(transfer.hasPendingImport, isFalse);
    expect(await repository.getAllCards(), isEmpty);
  });

  Future<Iterable<Map>> exportRows(PickedArchiveFile file) async {
    picker.file = file;
    await transfer.confirmImport((await transfer.pickImport())!);
    await transfer.export(options: ArchiveExportOptions());
    final document = jsonDecode(picker.saved!) as Map;
    return (document['records'] as List).cast<Map>();
  }

  test('行旅录字段导出金额可直接按十进制解析', () async {
    final rows = await exportRows(_createFixture(temp, zeroFare: true));
    expect(
      rows.map((row) => row['amount']),
      unorderedEquals(['-2.10', '-2.10', '10.00', '0.00']),
    );
    expect(rows.map((row) => row['currency']).toSet(), {'CNY'});
  });

  test('默认字段往返保留两张行旅录卡的归属', () async {
    final rows = await exportRows(
      _createFixture(temp, secondTransaction: true),
    );
    expect(rows.map((row) => row['card_name']).toSet(), {'测试卡', '第二张卡'});
    picker.file = PickedArchiveFile(
      'records.json',
      Uint8List.fromList(utf8.encode(picker.saved!)),
    );
    final preview = (await transfer.pickImport())!;
    expect(preview.cardCount, 2);
  });

  test('退出行旅录预览解除文件与本机档案的引用，旧窗口不能关闭新预览', () async {
    picker.file = _createFixture(temp);
    final original = (await transfer.pickImport())!;
    final latest = await transfer.previewTuReader(excluded: {'unselected'});
    transfer.discardPreview(original);
    expect(transfer.hasPendingImport, isTrue);
    expect(transfer.tuReaderSelection, isNotNull);
    transfer.discardPreview(latest);
    expect(transfer.hasPendingImport, isFalse);
    expect(transfer.tuReaderSelection, isNull);
    await expectLater(transfer.confirmImport(latest), throwsStateError);
    await expectLater(transfer.previewTuReader(), throwsStateError);
    expect(await repository.getAllCards(), isEmpty);
  });

  for (final numbers in [
    [null, '00001'],
    ['00001', null],
  ]) {
    test('同一行旅录交易的应用卡号从缺失到补全不重复扣款 $numbers', () async {
      final files = [
        for (final number in numbers)
          _createFixture(temp.createTempSync(), applicationNumber: number),
      ];
      for (final (index, file) in [...files, ...files].indexed) {
        picker.file = file;
        final preview = await previewOne();
        expect(preview.result.addedRecords, index == 0 ? 3 : 0);
        await transfer.confirmImport(preview);
        final stored = await singleDocument();
        expect(stored.importedRecords, hasLength(3));
        final history = await ArchiveHistory(repository).load(stored.card.id);
        final spending = projectGalleryArchiveSpending(history);
        expect(spending.entries, hasLength(2));
        expect(spending.total, 420);
        for (final (i, row) in stored.importedRecords.indexed) {
          final originals = tuReaderOriginals(row);
          expect(originals, hasLength(index == 0 ? 1 : 2));
          expect(originals.map((r) => r['data']['row_id']).toSet(), {i + 1});
          if (index > 0) {
            expect(originals.map((r) => r['applicationNumber']).toSet(), {
              null,
              '00001',
            });
          }
        }
      }
    });
  }
  Future<CardArchiveDocument> collect({
    int row = 1,
    String? day = '20240828',
    bool extra = false,
    int second = 2,
    bool tu = false,
    int seen = 2,
  }) async {
    picker.file = _createFixture(
      temp.createTempSync(),
      firstRowId: row,
      firstDay: day,
      extraPayment: extra,
      secondRowId: second,
      tuWallet: tu,
      firstLastSeen: seen,
    );
    await importOne();
    return singleDocument();
  }

  for (final (tu, days) in [
    for (final tu in [false, true]) ...[
      (tu, [null, '20240828']),
      (tu, ['20240828', null]),
    ],
  ]) {
    test('行旅录同一钱包行的归档日期补齐前后不重复计费 TU=$tu $days', () async {
      Future<CardArchiveDocument> add(String? day) => collect(day: day, tu: tu);

      final first = await add(days.first);
      final second = await add(days.last);
      final history = await ArchiveHistory(repository).load(first.card.id);
      expect(projectGalleryArchiveSpending(history).total, 420);
      expect(second.importedRecords, hasLength(3));
      final observations = tuReaderOriginals(second.importedRecords.first);
      expect(observations.map((r) => r['data']['resolved_date']), days);
      expect(observations.map((r) => r['data']['row_id']), [1, 1]);
      expect(tuReaderOriginals(second.importedRecords[1]), hasLength(1));
      expect((await repository.importDocuments([first])).addedRecords, 0);
      expect((await add(days.first)).importedRecords, second.importedRecords);
      final conflict = await add('20240829');
      expect(conflict.importedRecords, hasLength(4));
    });
  }

  test('同笔交易换过行号后再补存缺日期的原行，双向恢复备份不增加扣款', () async {
    await collect(row: 1, day: '20240828');
    final before = await collect(row: 4, day: '20240828');
    final after = await collect(row: 1, day: null);
    final payment = after.importedRecords.first;
    final sources = tuReaderOriginals(payment);
    expect(sources.map((s) => s['data']['row_id']), [1, 4, 1]);
    expect(sources.map((s) => s['data']['resolved_date']), [
      '20240828',
      '20240828',
      null,
    ]);
    for (final backup in [before, after]) {
      final preview = await repository.previewImportDocuments([backup]);
      final result = await repository.importDocuments([backup]);
      final history = await ArchiveHistory(repository).load(before.card.id);
      expect(projectGalleryArchiveSpending(history).total, 420);
      expect(preview.addedRecords, 0);
      expect(result.addedRecords, 0);
      expect(history.importedRecords, after.importedRecords);
      await restore(before.card.id, before);
    }
    for (final change in [
      {'row_id': 7},
      {'app_id': 2},
      {'resolved_date': '20240829'},
    ]) {
      final other = {
        ...sources.last,
        'data': {...sources.last['data'] as Map, ...change},
      };
      final uncertain = after.copyWith(
        importedRecords: [
          {
            ...payment,
            'tu_reader_originals': jsonEncode([...sources.take(2), other]),
          },
        ],
      );
      expect(
        (await repository.previewImportDocuments([uncertain])).addedRecords,
        1,
      );
    }
  });

  for (final day in [null, '20240828']) {
    test('行旅录原行先补足日期证据再换行，只复用已观察到的归档日期 $day', () async {
      final other = day == null ? '20240828' : null;
      final first = await collect(row: 1, day: other);
      final unproven = await collect(row: 4, day: day);
      expect(unproven.importedRecords, hasLength(4));
      await restore(first.card.id, first);
      final supplemented = await collect(row: 1, day: day);
      expect(supplemented.importedRecords, hasLength(3));
      final moved = await collect(row: 4, day: day);
      final history = await ArchiveHistory(repository).load(first.card.id);
      expect(projectGalleryArchiveSpending(history).total, 420);
      expect(moved.importedRecords, hasLength(3));
      final sources = tuReaderOriginals(moved.importedRecords.first);
      expect(sources.map((s) => s['data']['row_id']), [1, 1, 4]);
      expect(sources.map((s) => s['data']['resolved_date']), [other, day, day]);
      expect(
        (await collect(row: 4, day: day)).importedRecords,
        moved.importedRecords,
      );
      expect((await repository.importDocuments([first])).addedRecords, 0);
      await restore(first.card.id, supplemented);
      final separate = await collect(row: 4, day: day, extra: true);
      expect(separate.importedRecords, hasLength(4));
      final payments = await ArchiveHistory(repository).load(first.card.id);
      expect(projectGalleryArchiveSpending(payments).total, 630);
      await restore(first.card.id, supplemented);
      final reordered = await collect(row: 5, day: null, second: 4);
      expect(reordered.importedRecords, hasLength(3));
      expect(
        tuReaderOriginals(reordered.importedRecords.first)
            .last['data']['row_id'],
        5,
      );
      expect(
        tuReaderOriginals(reordered.importedRecords[1]).last['data']['row_id'],
        4,
      );
    });
  }

  test('截断流水无法核实原始日期，不把另一份带日期的归档直接并入', () async {
    for (final day in [null, '20240828']) {
      picker.file = _createFixture(
        temp.createTempSync(),
        firstDay: day,
        truncatedFirst: true,
      );
      await importOne();
    }
    final stored = await singleDocument();
    expect(stored.importedRecords, hasLength(4));
    expect(
      stored.importedRecords.where(
        (row) => tuReaderOriginals(row).first['hex'] == '01',
      ),
      hasLength(2),
    );
  });

  for (final rematch in [false, true]) {
    test('未加载参考包时旧行旅录的缺失和非文本地点状态不阻断其余交易，重新匹配=$rematch', () async {
      picker.file = _createFixture(temp);
      await importOne();
      final original = await singleDocument();
      final older = original.copyWith(
        importedRecords: [
          {...original.importedRecords.first, 'tu_reader_status': false},
          Map.of(original.importedRecords[1])..remove('tu_reader_status'),
          original.importedRecords.last,
        ],
      );
      await restore(original.card.id, older);
      final ArchiveImportPreview preview;
      if (rematch) {
        knowledge = KnowledgeBase.empty();
        preview = await transfer.previewTuReaderRematch(older.card.id);
      } else {
        preview = await previewOne();
      }
      expect(preview.recordCount, 3);
      expect(preview.tuReaderPlan!.locations['unavailable'], 2);
      await transfer.confirmImport(preview);
      final saved = await singleDocument();
      expect(saved.importedRecords, older.importedRecords);
      final history = await ArchiveHistory(repository).load(saved.card.id);
      expect(projectGalleryArchiveSpending(history).total, 420);
    });
  }

  Future<CardArchiveDocument> linkPhysicalCard() async {
    await savePhysical('physical-fixture', 810);
    final physical = (await repository.getAllCards()).single;
    picker.file = _createFixture(temp);
    await transfer.pickImport();
    await transfer.confirmImport(
      await transfer.previewTuReader(
        excluded: {'unselected'},
        targets: {'card-fixture': physical.id},
      ),
    );
    return singleDocument();
  }

  PickedArchiveFile fullBackup(List<CardArchiveDocument> cards) =>
      PickedArchiveFile(
        'backup.json',
        Uint8List.fromList(
          utf8.encode(
            CardArchiveBundle(
              cards: cards,
              exportedAt: DateTime.utc(2026),
            ).encode(),
          ),
        ),
      );

  test('完整备份恢复时不能静默给同一行旅录来源新建第二份档案', () async {
    final original = await linkPhysicalCard();
    await repository.deleteCard(original.card.id);
    await importOne();
    final local = await singleDocument();
    picker.file = fullBackup([original]);
    final preview = (await transfer.pickImport())!;
    expect(preview.summary, contains('行旅录'));
    await expectLater(transfer.confirmImport(preview), throwsStateError);
    expect((await singleDocument()).toJson(), local.toJson());
    await expectLater(repository.importDocuments([original]), throwsStateError);
    await transfer.confirmImport(preview, keepBothSources: true);
    final both = await repository.exportDocuments();
    expect(both, hasLength(2));
    for (final doc in [local, original]) {
      expectUnchanged(both, doc);
    }
    final again = (await transfer.pickImport())!;
    expect(again.hasSourceConflicts, isFalse);
    expect((await transfer.confirmImport(again)).addedRecords, 0);
    for (final card in both) {
      await repository.deleteCard(card.card.id);
    }
    picker.file = fullBackup(both);
    final restore = (await transfer.pickImport())!;
    expect(restore.hasSourceConflicts, isFalse);
    expect((await transfer.confirmImport(restore)).insertedCards, 2);
  });

  test('完整备份预览后行旅录来源被别的卡占用，重新确认前不写入任何卡', () async {
    final original = await linkPhysicalCard();
    await repository.deleteCard(original.card.id);
    final other = original.copyWith(
      card: original.card.copyWith(id: 'plain', cardFingerprint: 'plain'),
      cardExtensions: const {},
      batches: const [],
      importedRecords: const [],
    );
    final sqlite = picker.file;
    picker.file = fullBackup([other, original]);
    final preview = (await transfer.pickImport())!;
    final another = ArchiveTransferController(
      repository,
      _Picker()..file = sqlite,
    );
    addTearDown(another.dispose);
    await another.pickImport();
    await another.confirmImport(
      await another.previewTuReader(excluded: {'unselected'}),
    );
    await expectLater(transfer.confirmImport(preview), throwsStateError);
    final stored = await singleDocument();
    expect(stored.card.id, isNot(original.card.id));
    expect(stored.importedRecords, hasLength(3));
  });

  test('保留两份只对预览过的行旅录关联生效，条数相同也要重新核对归属', () async {
    final original = await linkPhysicalCard();
    await repository.deleteCard(original.card.id);
    await importOne();
    final local = await singleDocument();
    picker.file = fullBackup([original]);
    final preview = (await transfer.pickImport())!;
    expect(preview.hasSourceConflicts, isTrue);
    await repository.deleteCard(local.card.id);
    final replacement = local.copyWith(
      card: local.card.copyWith(id: 'other', cardFingerprint: 'other'),
    );
    await repository.importDocuments([replacement]);
    await expectLater(
      transfer.confirmImport(preview, keepBothSources: true),
      throwsStateError,
    );
    expect((await singleDocument()).toJson(), replacement.toJson());
    final refreshed = (await transfer.pickImport())!;
    await transfer.confirmImport(refreshed, keepBothSources: true);
    expect(await repository.exportDocuments(), hasLength(2));
  });

  test('确认删除后同一张卡补导交易，摘要和批次数不变也不能按旧确认删除', () async {
    final original = await linkPhysicalCard();
    final id = original.card.id;
    final target = (await repository.deletionTarget(id))!;
    picker.file = _createFixture(temp.createTempSync(), zeroFare: true);
    await importOne();
    final changed = (await repository.deletionTarget(id))!;
    expect(changed.card, target.card);
    expect(changed.batchCount, target.batchCount);
    expect(original.importedRecords, hasLength(3));
    await expectLater(
      repository.deleteCardWithUndo(id, expected: target),
      throwsA(isA<ArchiveDeletionChanged>()),
    );
    final saved = await singleDocument();
    expect(saved.importedRecords, hasLength(4));
    expect(
      await repository.deleteCardWithUndo(id, expected: changed),
      isA<ArchiveCardDeletion>(),
    );
  });

  test('删除确认后仅预览同卡和导入别的卡片，不拦截原卡删除', () async {
    final original = await linkPhysicalCard();
    final id = original.card.id;
    final target = (await repository.deletionTarget(id))!;
    picker.file = _createFixture(temp.createTempSync(), zeroFare: true);
    await importOne(exclude: 'card-fixture');
    expect(await repository.deletionTarget(id), target);
    expect(
      await repository.deleteCardWithUndo(id, expected: target),
      isA<ArchiveCardDeletion>(),
    );
    expect((await singleDocument()).card.id, isNot(id));
  });

  for (final manual in [false, true]) {
    test('预览期间撤回已关联卡片，确认补导不能在另一档案重复入账 manual=$manual', () async {
      final original = await linkPhysicalCard();
      expect(original.importedRecords, hasLength(3));
      final deletion = (await repository.deleteCardWithUndo(original.card.id))!;
      if (manual) {
        await savePhysical('another-physical-card', 100);
      }
      final initial = (await transfer.pickImport())!;
      final preview = manual
          ? await transfer.previewTuReader(
              targets: {
                'card-fixture': (await repository.getAllCards()).single.id,
              },
            )
          : initial;
      expect(preview.cardCount, 2);
      expect(preview.result.addedRecords, 3);
      expect(await repository.undoCardDeletion(deletion), isTrue);
      await expectLater(
        transfer.confirmImport(preview),
        throwsA(
          isA<StateError>().having((e) => e.message, '原因', contains('重新预览')),
        ),
      );
      final remaining = await repository.exportDocuments();
      expect(remaining, hasLength(manual ? 2 : 1));
      expectUnchanged(remaining, original);
      expect(remaining.expand((d) => d.importedRecords), hasLength(3));
      final updated = (await transfer.pickImport())!;
      expect(updated.result.skippedRecords, 3);
      await transfer.confirmImport(updated);
      expect(
        (await repository.exportDocuments()).expand((d) => d.importedRecords),
        hasLength(3),
      );
    });
  }

  for (final (excluded, label) in [
    (null, '整批预览'),
    ('unselected', '仅补导已有来源'),
    ('card-fixture', '仅新增其他来源'),
  ]) {
    test('预览期间撤回同源旧卡，仅在补导目标不再唯一时阻止提交，$label', () async {
      final original = await linkPhysicalCard();
      final deletion = (await repository.deleteCardWithUndo(original.card.id))!;
      await importOne();
      final local = await singleDocument();
      picker.file = _createFixture(
        temp.createTempSync(),
        zeroFare: true,
        secondTransaction: true,
      );
      final preview = excluded == null
          ? (await transfer.pickImport())!
          : await previewOne(excluded);
      expect(preview.result.addedRecords, excluded == null ? 2 : 1);
      expect(preview.result.mergedCards, excluded == 'card-fixture' ? 0 : 1);
      expect(
        await repository.undoCardDeletion(deletion, keepBothSources: true),
        isTrue,
      );

      var ready = preview;
      if (excluded != 'card-fixture') {
        await expectLater(
          transfer.confirmImport(preview),
          throwsA(
            isA<StateError>().having((e) => e.message, '原因', contains('重新预览')),
          ),
        );
        final unchanged = await repository.exportDocuments();
        expect(unchanged, hasLength(2));
        expectUnchanged(unchanged, original);
        expectUnchanged(unchanged, local);
        ready = (await transfer.pickImport())!;
        expect(ready.tuReaderPlan!.blockedCards, 1);
        expect(ready.result.mergedCards, 0);
      }
      final result = await transfer.confirmImport(ready);
      expect(result.insertedCards, 1);
      expect(result.addedRecords, 1);
      final saved = await repository.exportDocuments();
      expect(saved, hasLength(3));
      expectUnchanged(saved, original);
      expectUnchanged(saved, local);
    });
  }

  test('行旅录来源已有多个档案时仅跳过该卡，其他来源仍能预览和导入', () async {
    final original = await linkPhysicalCard();
    final deletion = (await repository.deleteCardWithUndo(original.card.id))!;
    await importOne();
    expect(
      await repository.undoCardDeletion(deletion, keepBothSources: true),
      isTrue,
    );
    final before = await repository.exportDocuments();
    expect(before, hasLength(2));
    final preview = (await transfer.pickImport())!;
    expect(preview.cardCount, 1);
    expect(preview.summary, contains('跳过 1 张'));
    expect(
      transfer.tuReaderSelection!.blockedReasons['card-fixture'],
      contains('多个档案'),
    );
    expect(preview.result.addedRecords, 0);
    expect(preview.result.insertedCards, 1);
    await transfer.confirmImport(preview);
    final after = await repository.exportDocuments();
    expect(after, hasLength(3));
    for (final saved in before) {
      expectUnchanged(after, saved);
    }
    await transfer.pickImport();
    await expectLater(
      transfer.previewTuReader(excluded: {'unselected'}),
      throwsA(
        isA<FormatException>().having((e) => e.message, '原因', contains('多个档案')),
      ),
    );
  });

  for (final conflict in ['id', 'fingerprint']) {
    test('行旅录新建档案的默认 $conflict 已占用时不能误合并未关联旧卡', () async {
      picker.file = _createFixture(temp);
      final initial = (await transfer.pickImport())!;
      final proposal = initial.tuReaderPlan!.documents.singleWithRows;
      final reserved = proposal.card.id;
      final other = CardArchiveDocument(
        card: SavedCard(
          id: conflict == 'id' ? reserved : 'another',
          cardFingerprint: conflict == 'fingerprint' ? reserved : 'real-card',
          cardType: CardTypes.chinaTunion,
          officialName: '另一张实卡',
          identificationSource: 'catalog',
          createdAt: 1,
          updatedAt: 1,
        ),
        fieldObservationTimes: const {},
        batches: const [],
      );
      await repository.importDocuments([other]);
      final preview = await previewOne();
      expect(preview.result.insertedCards, 1);
      expect(preview.result.mergedCards, 0);
      final created = preview.tuReaderPlan!.documents.single;
      expect(created.card.id, isNot(reserved));
      expect(created.card.cardFingerprint, isNot(reserved));
      await transfer.confirmImport(preview);
      final again = await previewOne();
      expect(again.tuReaderPlan!.documents.single.card.id, created.card.id);
      expect(again.result.skippedRecords, 3);
      await transfer.confirmImport(again);
      final stored = await repository.exportDocuments();
      expect(stored, hasLength(2));
      expectUnchanged(stored, other);
      expect(stored.singleById(created.card.id).importedRecords, hasLength(3));
    });
  }

  for (final paddedFirst in [true, false]) {
    test('行旅录两份文件的不同来源原文不能按去空格后的标识混入同一卡 paddedFirst=$paddedFirst', () async {
      String source(bool padded) => padded ? ' card-fixture ' : 'card-fixture';
      picker.file = _createFixture(
        temp.createTempSync(),
        sourceId: source(paddedFirst),
      );
      await importOne();
      final old = await singleDocument();
      picker.file = _createFixture(
        temp.createTempSync(),
        sourceId: source(!paddedFirst),
      );
      final preview = (await transfer.pickImport())!;
      expect(preview.cardCount, 1);
      expect(preview.summary, contains('跳过 1 张'));
      expect(preview.result.addedRecords, 0);
      await transfer.confirmImport(preview);
      final documents = await repository.exportDocuments();
      expect(documents, hasLength(2));
      expectUnchanged(documents, old);
    });
  }

  test('行旅录来源标识含首尾空格时重复补导仍按原交易行去重并保留标识原文', () async {
    const sourceId = ' card-fixture ';
    for (final number in [null, '00001', '00001']) {
      picker.file = _createFixture(
        temp.createTempSync(),
        sourceId: sourceId,
        applicationNumber: number,
      );
      final preview = await previewOne();
      expect(preview.result.addedRecords, number == null ? 3 : 0);
      await transfer.confirmImport(preview);
    }
    final document = await singleDocument();
    expect(document.importedRecords, hasLength(3));
    final originals = document.importedRecords.expand(tuReaderOriginals);
    expect(originals.map((row) => row['cardId']), everyElement(sourceId));
    expect(originals.map((row) => row['data']['row_id']), [1, 1, 2, 2, 3, 3]);
    final evidence = document.cardExtensions['tuReaderDatabase'] as Map;
    final snapshots = evidence.values.single as List;
    expect(snapshots.map((s) => s['card']['card_id']), everyElement(sourceId));
  });

  test('两次导入的已知应用卡号冲突时不按行号或相同字节强行合并', () async {
    const numbers = [null, '00001', '00002'];
    for (final (i, number) in [...numbers, ...numbers].indexed) {
      picker.file = _createFixture(
        temp.createTempSync(),
        applicationNumber: number,
      );
      final preview = await previewOne();
      expect(preview.result.addedRecords, i == 0 || i == 2 ? 3 : 0);
      await transfer.confirmImport(preview);
    }
    final stored = await singleDocument();
    expect(stored.importedRecords, hasLength(6));
  });

  test('previews selected DB cards and preserves source data, multiplicity and reimports', () async {
    picker.file = _createFixture(temp);
    final originalPreview = (await transfer.pickImport())!;
    expect(originalPreview.cardCount, 2);
    expect(await repository.getAllCards(), isEmpty);
    final preview = await transfer.previewTuReader(excluded: {'unselected'});
    expect(preview.cardCount, 1);
    expect(preview.result.addedRecords, 3);
    expect(preview.tuReaderPlan!.rawCount, 1);
    expect(preview.tuReaderPlan!.locations, {
      'unavailable': 2,
      'not_applicable': 1,
    });
    await transfer.confirmImport(preview);
    final document = await singleDocument();
    expect(document.batches, isEmpty);
    expect(document.importedRecords, hasLength(3));
    expect(document.importedRecords.first['amount'], '-¥2.10');
    expect(document.importedRecords[2]['record_type'], '充值');
    expect(
      tuReaderOriginals(document.importedRecords.first).single['hex'],
      _debit,
    );
    final database = document.cardExtensions['tuReaderDatabase'] as Map;
    final snapshot = (database['card-fixture'] as List).single as Map;
    expect(snapshot['raw'], hasLength(1));
    expect(document.card.cardNumber, isNull);
    expect(document.card.balanceFen, isNull);
    final application = (snapshot['apps'] as List).single as Map;
    expect(application['app_card_number'], '00001');
    expect(application['balance_fen'], 0);
    expect(tuReaderWalletBalanceFen(document.cardExtensions), 0);
    expect(application['select_resp'], isNull);
    expect(application['read_at'], 0);
    expect(
      CardArchiveDocument.decode(document.encode()).cardExtensions,
      document.cardExtensions,
    );
    await repository.renameCard(document.card.id, '自定义名称');
    final repeat = (await transfer.pickImport())!;
    expect(repeat.result.addedRecords, 0);
    expect(repeat.result.skippedRecords, 3);
    await transfer.confirmImport(repeat);
    final repeated = (await repository.exportDocuments()).singleById(
      document.card.id,
    );
    expect(repeated.card.customName, '自定义名称');
    expect(repeated.importedRecords, hasLength(3));
  });

  void expectKnownIdentity(CardArchiveDocument stored, String fingerprint) {
    expect(tuReaderCardFingerprints(stored.cardExtensions), {fingerprint});
    expect(stored.readerApps.single['serial'], '03104770012345678901');
  }

  test('补导较早的空白公共信息不应丢失已核实的身份或原文', () async {
    Future<void> add({String? publicHex, int readAt = 2}) async {
      picker.file = cardFixture(hex: publicHex, readAt: readAt);
      await importOne(exclude: 'card-fixture');
    }

    await add();
    final before = await singleDocument();
    final fingerprint = tuReaderCardFingerprints(before.cardExtensions).single;
    await repository.renameCard(before.card.id, '我的卡');
    final blanks = ['00' * 30, '${'FF' * 30}9000', '9000', '', '  '];
    for (final raw in blanks) {
      await add(publicHex: raw, readAt: 1);
      final stored = await singleDocument();
      expectKnownIdentity(stored, fingerprint);
    }
    await savePhysical(fingerprint, 350);
    final saved = await singleDocument();
    expect(saved.card.id, before.card.id);
    expect(saved.card.customName, '我的卡');
    final history = saved.readerHistory;
    expect(history, hasLength(blanks.length + 1));
    expect(history.skip(1).map((s) => s['raw'][0]['hex']), blanks);
  });

  test('相同公共信息有无成功状态字不影响补导后首次贴卡，原文各自保留', () async {
    const body = '020029000000000001010310477001234567890120240828203111160000';
    final variants = [body, '${body}9000', '00' * 30];
    for (final (index, raw) in variants.indexed) {
      picker.file = cardFixture(hex: raw, readAt: 3 - index);
      await importOne(exclude: 'card-fixture');
    }
    final original = await singleDocument();
    final snapshots = original.readerHistory;
    expect(snapshots.map((s) => s['raw'][0]['hex']), variants);
    final known = tuReaderSnapshotFingerprints([snapshots.first]).single;
    expect(tuReaderCardFingerprints(original.cardExtensions), {known});
    await savePhysical(known, 350);
    final updated = await singleDocument();
    expect(updated.card.id, original.card.id);
  });
  TuReaderFields publicSnapshot(
    String aid,
    int at,
    List<String?> files, {
    String id = 't',
  }) => {
    'card': {'card_id': id},
    'apps': [
      {'app_id': 2, 'selected_aid': aid, 'read_at': at},
    ],
    'raw': [
      for (final file in files)
        {'app_id': 2, 'rec_no': 0, 'sfi': '0x15', 'hex': file},
    ],
  };
  test('单次行旅录内同一公共文件有无状态字可并存，正文中的 9000 仍属数据', () {
    const body = '020029000000000001010310477001234567890120240828203111169000';
    const aid = 'A000000632010105';
    final one = publicSnapshot(aid, 3, [body]);
    final both = publicSnapshot(aid, 2, [body, '${body}9000']);
    final known = tuReaderSnapshotFingerprints([one]).single;
    expect(tuReaderSnapshotFingerprints([both]), {known});
    for (final (application, hex) in [
      ('A00000000386980701', body),
      ('5041592E41505059', '${'01' * 68}9000'),
    ]) {
      final latest = publicSnapshot(application, 3, [hex]);
      final other = publicSnapshot(application, 2, ['${hex}9000']);
      final blank = publicSnapshot(application, 1, []);
      expect(tuReaderPublicInfoBody(application, hex), hex);
      expect(tuReaderCurrentSnapshot([latest, other, blank]), same(other));
    }
    for (final other in [
      body.substring(0, 56),
      '${body}6A82',
      '${body}009000',
    ]) {
      final blank = publicSnapshot(aid, 1, []);
      expect(
        tuReaderCurrentSnapshot([
          one,
          publicSnapshot(aid, 2, [other]),
          blank,
        ]),
        same(blank),
      );
    }
    final unknown = publicSnapshot('0102', 1, []);
    expect(
      tuReaderCurrentSnapshot([
        publicSnapshot('0102', 3, [body]),
        publicSnapshot('0102', 2, ['${body}9000']),
        unknown,
      ]),
      same(unknown),
    );
  });

  test('补导非空公共信息或更新的空白记录时不沿用旧身份', () {
    TuReaderFields snapshot(int at, String? hex) =>
        publicSnapshot('A000000632010105', at, [hex], id: 'card');
    final current = snapshot(2, '01' * 30);
    expect(
      tuReaderCurrentSnapshot([current, snapshot(1, null)]),
      same(current),
    );
    for (final next in [
      snapshot(1, '02' * 30),
      snapshot(1, 'not hex'),
      snapshot(1, '-'),
      snapshot(2, '00' * 30),
      snapshot(3, 'FF' * 30),
    ]) {
      expect(tuReaderCurrentSnapshot([current, next]), same(next));
    }
  });

  test('补导较早且缺公共信息的备份后首次贴卡沿用原档案和自定义名称', () async {
    final current = cardFixture();
    final older = cardFixture(publicFile: false, readAt: 1);
    Future<void> add(PickedArchiveFile file) async {
      picker.file = file;
      await importOne(exclude: 'card-fixture');
    }

    await add(current);
    final before = await singleDocument();
    final fingerprint = tuReaderCardFingerprints(before.cardExtensions).single;
    await repository.renameCard(before.card.id, '我的卡');
    for (final file in [older, current, older]) {
      await add(file);
      final stored = await singleDocument();
      expectKnownIdentity(stored, fingerprint);
      final snapshots = stored.readerHistory;
      expect(
        snapshots.map((s) => (s['raw'] as List).length),
        unorderedEquals([0, 2]),
      );
    }
    await savePhysical(fingerprint, 350);
    final saved = await singleDocument();
    expect(saved.card.id, before.card.id);
    expect(saved.card.cardFingerprint, fingerprint);
    expect(saved.card.customName, '我的卡');
    expect(saved.card.balanceFen, 350);
  });

  Future<void> expectInvalidDocuments(List<CardArchiveDocument> input) async {
    await expectLater(
      repository.previewImportDocuments(input),
      throwsFormatException,
    );
    await expectLater(repository.importDocuments(input), throwsFormatException);
  }

  Future<void> restorePair(List<CardArchiveDocument> input) async {
    final preview = await repository.previewImportDocuments(input);
    expect(preview.insertedCards, 1);
    expect(preview.mergedCards, 1);
    await repository.importDocuments(input);
  }

  test(
    'restores a two-card backup on either side of a first physical read',
    () async {
      picker.file = _createFixture(temp, cardInfo: true);
      await transfer.confirmImport((await transfer.pickImport())!);
      Future<List<CardArchiveDocument>> backup() async =>
          CardArchiveBundle.decode(
            CardArchiveBundle(
              exportedAt: DateTime.utc(2026),
              cards: await repository.exportDocuments(),
            ).encode(),
          ).cards;
      final before = await backup();
      final pending = before.singleWithoutRows;
      final other = before.singleWhere((doc) => doc.card.id != pending.card.id);
      final physical = tuReaderCardFingerprints(pending.cardExtensions).single;
      await repository.saveIdentity(
        fingerprint: physical,
        identity: const CardArchiveIdentity(
          cardType: CardTypes.chinaTunion,
          officialName: '实卡名称',
          identificationSource: 'catalog',
        ),
        balanceFen: 350,
      );
      final after = await backup();
      final captured = after.singleWhere(
        (doc) => doc.card.cardFingerprint == physical,
      );
      expect(captured.card.id, pending.card.id);
      expect(captured.card.officialName, '实卡名称');
      await repository.deleteCard(other.card.id);
      await restorePair(before);
      final restored = await backup();
      expectUnchanged(restored, other);
      final merged = restored.singleById(captured.card.id);
      expect(merged.card, captured.card);
      expect(merged.batches, captured.batches);
      expect((await repository.importDocuments(before)).insertedCards, 0);

      await restore(captured.card.id, pending);
      expect((await repository.previewImportDocuments(after)).mergedCards, 2);
      await repository.importDocuments(after);
      final upgraded = (await backup()).singleById(pending.card.id);
      expect(upgraded.card, captured.card);
      expect(upgraded.batches, captured.batches);

      final conflict = pending.copyWith(cardExtensions: const {});
      await expectInvalidDocuments([conflict]);
    },
  );

  Future<CardArchiveDocument> renamedImport() async {
    picker.file = cardFixture();
    await importOne(exclude: 'card-fixture');
    final id = (await singleDocument()).card.id;
    await repository.renameCard(id, '我的卡');
    final edited = await singleDocument();
    // The backup was renamed on a device whose clock was ahead of this read.
    final renamed = edited.copyWith(
      card: edited.card.copyWith(updatedAt: edited.card.createdAt + 3000),
    );
    await restore(id, renamed);
    return renamed;
  }

  Future<void> saveNamed(
    String fingerprint,
    int time,
    String name, [
    String source = CardIdentificationSources.cardCatalog,
  ]) => repository.saveIdentity(
    fingerprint: fingerprint,
    readAt: DateTime.fromMillisecondsSinceEpoch(time),
    identity: CardArchiveIdentity(
      cardType: CardTypes.chinaTunion,
      officialName: name,
      identificationSource: source,
      confidence: 0.9,
    ),
  );

  for (final reimport in [false, true]) {
    test('补存早于改名的行旅录首次贴卡只按实读时间更新识别，重复恢复=$reimport', () async {
      final pending = await renamedImport();
      if (reimport) {
        // Merging unbound backups also persists the inferred field times.
        await repository.importDocuments([pending]);
      }
      final fingerprint = tuReaderCardFingerprints(pending.cardExtensions)
          .single;
      final at = pending.card.createdAt + 1000;
      await saveNamed(fingerprint, at, '实卡名称');
      final first = await singleDocument();
      expect(first.card.id, pending.card.id);
      expect(first.card.cardFingerprint, fingerprint);
      expect(first.card.customName, '我的卡');
      expect(first.card.officialName, '实卡名称');
      expect(
        first.card.identificationSource,
        CardIdentificationSources.cardCatalog,
      );
      expect(first.card.identificationConfidence, 0.9);
      expect(first.card.lastReadAt, at);
      expect(first.card.updatedAt, pending.card.updatedAt);
      expect(first.fieldObservationTimes['officialName'], at);
      expect(first.fieldObservationTimes['identity'], at);

      await saveNamed(
        fingerprint,
        at + 1000,
        '新名称',
        CardIdentificationSources.cityCode,
      );
      await saveNamed(fingerprint, at + 500, '迟到的旧名称');
      final latest = await singleDocument();
      expect(latest.card.customName, '我的卡');
      expect(latest.card.officialName, '新名称');
      expect(
        latest.card.identificationSource,
        CardIdentificationSources.cityCode,
      );
      expect(latest.fieldObservationTimes['officialName'], at + 1000);
      expect(latest.fieldObservationTimes['identity'], at + 1000);
    });
  }

  test('补存首次贴卡只有卡种时保留导入名和来源，后续实读可补全', () async {
    final pending = await renamedImport();
    final fingerprint = tuReaderCardFingerprints(pending.cardExtensions).single;
    final at = pending.card.createdAt + 1000;
    await repository.saveIdentity(
      fingerprint: fingerprint,
      readAt: DateTime.fromMillisecondsSinceEpoch(at),
      identity: const CardArchiveIdentity(
        cardType: CardTypes.chinaTunion,
        identificationSource: CardIdentificationSources.parserOnly,
      ),
    );
    final partial = await singleDocument();
    expect(partial.card.cardFingerprint, fingerprint);
    expect(partial.card.officialName, pending.card.officialName);
    expect(partial.card.identificationSource, 'tu_reader');
    expect(partial.card.customName, '我的卡');

    await saveNamed(fingerprint, at + 500, '补全的名称');
    final known = await singleDocument();
    expect(known.card.officialName, '补全的名称');
    expect(
      known.card.identificationSource,
      CardIdentificationSources.cardCatalog,
    );
    expect(known.fieldObservationTimes['officialName'], at + 500);
    expect(known.fieldObservationTimes['identity'], at + 500);
  });

  test('未绑定行旅录缺少应用证据时首次贴卡另存，保留原档案', () async {
    final pending = await renamedImport();
    final fingerprint = tuReaderCardFingerprints(pending.cardExtensions).single;
    final missing = pending.copyWith(cardExtensions: const {});
    await restore(pending.card.id, missing);
    await saveNamed(fingerprint, pending.card.createdAt + 1000, '实卡名称');
    final cards = await repository.exportDocuments();
    expect(cards, hasLength(2));
    expectUnchanged(cards, missing);
  });

  for (final pendingLocal in [true, false]) {
    test('行旅录改名时间不覆盖首次贴卡的识别结果，未贴卡档案在本机=$pendingLocal', () async {
      picker.file = cardFixture();
      await importOne(exclude: 'card-fixture');
      final pending = await singleDocument();
      final id = pending.card.id;
      final fingerprint = tuReaderCardFingerprints(pending.cardExtensions)
          .single;
      final at = pending.card.createdAt + 1000;
      await saveNamed(fingerprint, at, '实卡名称');
      final first = await singleDocument();
      await saveNamed(
        fingerprint,
        at + 1000,
        '更新名称',
        CardIdentificationSources.cityCode,
      );
      final newer = await singleDocument();

      await restore(id, pending);
      await repository.renameCard(id, '我的卡');
      if (!pendingLocal) await repository.renameCard(id, null);
      final edited = await singleDocument();
      // The unbound copy was edited on a second device after both reads.
      final renamed = edited.copyWith(
        card: edited.card.copyWith(updatedAt: at + 2000),
      );
      await restore(id, pendingLocal ? renamed : first);
      picker.file = fullBackup([pendingLocal ? first : renamed]);
      await transfer.confirmImport((await transfer.pickImport())!);
      final merged = await singleDocument();
      expect(merged.card.customName, pendingLocal ? '我的卡' : isNull);
      expect(merged.card.cardFingerprint, fingerprint);
      expect(merged.batches, first.batches);
      expect(merged.card.officialName, '实卡名称');
      expect(
        merged.card.identificationSource,
        CardIdentificationSources.cardCatalog,
      );
      expect(merged.card.identificationConfidence, 0.9);
      expect(merged.fieldObservationTimes['officialName'], at);
      expect(merged.fieldObservationTimes['identity'], at);

      await repository.importDocuments([newer]);
      final updated = await singleDocument();
      expect(updated.card.officialName, '更新名称');
      expect(
        updated.card.identificationSource,
        CardIdentificationSources.cityCode,
      );
      expect(updated.card.customName, pendingLocal ? '我的卡' : isNull);
    });
  }

  test('uses a downloaded CU terminal index, then applies a rematch on confirmation', () async {
    picker.file = _createFixture(temp);
    final preview = (await transfer.pickImport())!;
    await transfer.confirmImport(preview);
    final original = (await repository.exportDocuments()).singleWithRows;
    expect(original.importedRecords.first['tu_reader_status'], 'unavailable');
    knowledge = await KnowledgeBase.load(StationFixtureBundle());
    expect(knowledge!.loadIssues, isEmpty);
    final rematch = await transfer.previewTuReaderRematch(original.card.id);
    expect(rematch.tuReaderPlan!.locations['station'], 2);
    expect(
      (await repository.exportDocuments(cardIds: {original.card.id})).single
          .encode(),
      original.encode(),
    );
    await transfer.confirmImport(rematch);
    final updated = (await repository.exportDocuments(
      cardIds: {original.card.id},
    )).single;
    final first = updated.importedRecords.first;
    expect(first['station'], '测试站');
    expect(first['line'], '测试线');
    expect(first['tu_reader_reference'], knowledge!.packageVersions['CU']);
    expect(
      tuReaderOriginals(first),
      tuReaderOriginals(original.importedRecords.first),
    );
  });

  for (final rematch in [true, false]) {
    final action = rematch ? '重新匹配' : '补导原文件';
    test('行旅录$action保留逐笔扩展，恢复旧备份不重复记账', () async {
      picker.file = _createFixture(temp);
      final preview = await previewOne();
      final original = preview.tuReaderPlan!.documents.single;
      final first = original.importedRecords.first;
      final backup = original.copyWith(
        importedRecords: [
          {...first, 'unknown': 'future', 'note': '去程'},
          ...original.importedRecords.skip(1),
        ],
      );
      await repository.importDocuments([backup]);
      knowledge = await KnowledgeBase.load(StationFixtureBundle());
      if (rematch) {
        await transfer.confirmImport(
          await transfer.previewTuReaderRematch(backup.card.id),
        );
      } else {
        await importOne();
      }
      final after = await singleDocument();
      final row = after.importedRecords.first;
      expect(row['station'], '测试站');
      expect(row['tu_reader_originals'], first['tu_reader_originals']);
      expect(row['unknown'], 'future');
      expect(row['note'], '去程');
      expect((await repository.importDocuments([backup])).addedRecords, 0);
      expect((await singleDocument()).importedRecords, after.importedRecords);
    });
  }
  Future<void> expectExtraRecords(
    CardArchiveDocument source,
    Map<String, dynamic> extended,
  ) async {
    final first = source.importedRecords.first;
    final extra = source.copyWith(
      importedRecords: [
        extended,
        first,
        {...extended, 'unknown': 'future'},
        {...extended, 'tu_reader_amount_fen': -211},
      ],
    );
    expect((await repository.importDocuments([extra])).addedRecords, 3);
    expect((await repository.importDocuments([extra])).addedRecords, 0);
    expect((await singleDocument()).importedRecords, hasLength(6));
  }

  test('行旅录补导只增加观察后，双向恢复备份均保留每笔交易且不重复入账', () async {
    final before = await collect(seen: 2);
    final after = await collect(seen: 3);
    final id = before.card.id;
    expect(before.importedRecords, hasLength(3));
    expect(after.importedRecords, hasLength(3));
    final extended = after.importedRecords.first;
    expect(tuReaderOriginals(extended).map((s) => s['data']['last_seen_at']), [
      2,
      3,
    ]);
    for (final backup in [before, after]) {
      final preview = await repository.previewImportDocuments([backup]);
      final result = await repository.importDocuments([backup]);
      final history = await ArchiveHistory(repository).load(id);
      expect(projectGalleryArchiveSpending(history).total, 420);
      expect(preview.skippedRecords, 3);
      expect(preview.addedRecords, 0);
      expect(result.addedRecords, 0);
      final merged = await singleDocument();
      expect(merged.importedRecords, after.importedRecords);
      await restore(id, before);
    }

    final observed = tuReaderOriginals(before.importedRecords.first).single;
    final later = tuReaderOriginals(extended).last;
    for (final other in [
      {...later, 'cardId': 'unrelated'},
      {...later, 'applicationNumber': 'different'},
      {...later, 'hex': _credit},
      tuReaderOriginals(before.importedRecords[1]).single,
      observed,
      null,
    ]) {
      final uncertain = before.copyWith(
        importedRecords: [
          {
            ...extended,
            'tu_reader_originals': jsonEncode([observed, other]),
          },
        ],
      );
      final preview = await repository.previewImportDocuments([uncertain]);
      expect(preview.addedRecords, 1, reason: other.toString());
    }
    final ambiguous = before.copyWith(importedRecords: [extended, extended]);
    expect(
      (await repository.previewImportDocuments([ambiguous])).addedRecords,
      2,
    );

    // Reserve exact matches even when a superset appears first.
    await expectExtraRecords(before, extended);
  });

  Future<void> verifyRematchBackups(
    CardArchiveDocument before,
    CardArchiveDocument after, {
    required bool checkSpending,
  }) async {
    final id = before.card.id;
    for (final backup in [before, after]) {
      final preview = await repository.previewImportDocuments([backup]);
      expect(preview.addedRecords, 0);
      expect(preview.skippedRecords, 3);
      expect((await repository.importDocuments([backup])).addedRecords, 0);
      expect((await singleDocument()).importedRecords, after.importedRecords);
      if (checkSpending) {
        final history = await ArchiveHistory(repository).load(id);
        expect(projectGalleryArchiveSpending(history).total, 420);
      }
      await restore(id, before);
    }
  }

  test('行旅录截断交易重新匹配后恢复前后备份，原文只保留一份', () async {
    picker.file = _createFixture(temp, truncatedFirst: true);
    await importOne();
    final before = await singleDocument();
    final id = before.card.id;
    final raw = before.importedRecords.first;
    expect(raw['tu_reader_status'], 'unavailable');
    expect(raw['tu_reader_amount_fen'], isNull);
    knowledge = await KnowledgeBase.load(StationFixtureBundle());
    await transfer.confirmImport(await transfer.previewTuReaderRematch(id));
    final after = await singleDocument();
    final unmatched = after.importedRecords.first;
    expect(unmatched['tu_reader_status'], 'unknown');
    expect(unmatched['tu_reader_originals'], raw['tu_reader_originals']);
    await verifyRematchBackups(before, after, checkSpending: false);
    final different = after.copyWith(
      importedRecords: [
        {...unmatched, 'station': '独立站点'},
        {...unmatched, 'extra': '保留扩展'},
        {...unmatched, 'tu_reader_amount_fen': -210},
      ],
    );
    expect((await repository.importDocuments([different])).addedRecords, 3);
  });

  test(
    'full backups across a location rematch count each payment once',
    () async {
      picker.file = _createFixture(temp);
      await importOne();
      final before = await singleDocument();
      final id = before.card.id;
      knowledge = await KnowledgeBase.load(StationFixtureBundle());
      await transfer.confirmImport(await transfer.previewTuReaderRematch(id));
      final after = await singleDocument();
      expect(after.importedRecords.first['station'], '测试站');
      await verifyRematchBackups(before, after, checkSpending: true);

      final first = after.importedRecords.first;
      await expectExtraRecords(after, first);
      final corrupt = after.copyWith(
        importedRecords: [
          {...before.importedRecords.first, 'tu_reader_originals': '[]'},
          {...first, 'tu_reader_originals': '[]'},
        ],
      );
      await repository.importDocuments([
        corrupt.copyWith(importedRecords: [corrupt.importedRecords.first]),
      ]);
      expect((await repository.importDocuments([corrupt])).addedRecords, 1);
    },
  );

  test(
    'recognizes card information and reparses cards with no transactions',
    () async {
      picker.file = _createFixture(temp, cardInfo: true);
      final preview = (await transfer.pickImport())!;
      expect(preview.tuReaderPlan!.matchedApplications, 2);
      await transfer.confirmImport(preview);
      final original = (await repository.exportDocuments()).singleWithoutRows;
      final initial = original.readerApps.single;
      expect(initial['protocol'], 'TU');
      expect(initial['serial'], '03104770012345678901');
      expect(initial['effectiveDate'], '2024-08-28');
      expect(initial['expiryDate'], '2031-11-16');
      expect(initial['balanceFen'], 300);
      expect(initial['cityName'], isNull);

      await repository.renameCard(original.card.id, '自定义卡名');
      knowledge = await cityReference();
      final rematch = await transfer.previewTuReaderRematch(original.card.id);
      expect(rematch.name, contains('卡片资料有更新'));
      expect(rematch.recordCount, 0);
      await transfer.confirmImport(rematch);

      final matched = (await repository.exportDocuments(
        cardIds: {original.card.id},
      )).single;
      final app = matched.readerApps.single;
      expect(app['cityName'], '示例城市');
      expect(app['referenceVersion'], knowledge!.packageVersions['TU']);
      expect(matched.card.id, original.card.id);
      expect(matched.card.customName, '自定义卡名');
      expect(matched.card.cardNumber, isNull);
      expect(
        matched.cardExtensions['tuReaderDatabase'],
        original.cardExtensions['tuReaderDatabase'],
      );
    },
  );
  CardArchiveDocument withUnknownFields(
    CardArchiveDocument original, {
    bool future = false,
  }) {
    final app = original.readerApps.single;
    return original.copyWith(
      cardExtensions: {
        ...original.cardExtensions,
        'tuReaderCardInfo': [
          {
            ...app,
            'unknown': {
              'note': '春游',
              if (future) 'future': [2, null],
            },
          },
        ],
      },
    );
  }

  Future<CardArchiveDocument> seedExtended({
    String publicAid = 'A000000632010105',
    String? publicHex,
  }) async {
    picker.file = cardFixture(aid: publicAid, hex: publicHex);
    final documents = (await transfer.pickImport())!.tuReaderPlan!.documents;
    final original = documents.singleWithoutRows;
    final extended = withUnknownFields(original);
    await repository.importDocuments([extended]);
    return singleDocument();
  }

  Future<ArchiveImportPreview> previewPublic(String aid, String hex) async {
    picker.file = cardFixture(aid: aid, hex: hex, readAt: 3);
    return (await transfer.pickImport())!;
  }

  const appyInfo =
      'FFFFFFFFFFFFFFFF5100009534635882030002FFFFFFFF202406212034123120240621438188010100000000052B000101015100009534635882030000000000FF8000FFFFFF';
  test('岭南通补导同来源不同卡号，仅跳过卡号冲突的 PAY.APPY', () async {
    final stored = await seedExtended(
      publicAid: tuReaderAppyAid,
      publicHex: appyInfo,
    );
    expect(tuReaderCardFingerprints(stored.cardExtensions), hasLength(1));
    final other = appyInfo.replaceAll('9534635882', '9534635883');
    final preview = await previewPublic(tuReaderAppyAid, '${other}9000');
    expect(preview.cardCount, 1);
    expect(preview.result.insertedCards, 1);
    expect(preview.result.mergedCards, 0);
    expect(preview.summary, contains('跳过 1 张'));
    await transfer.confirmImport(preview);
    final documents = await repository.exportDocuments();
    expect(documents, hasLength(2));
    expectUnchanged(documents, stored);
  });

  test('岭南通补导同一卡号或卡号不可用时不误报冲突', () async {
    await seedExtended(publicAid: tuReaderAppyAid, publicHex: appyInfo);
    for (final info in [
      '${appyInfo}9000',
      appyInfo.replaceAll('9534635882', '0000000000'),
      appyInfo.replaceAll('9534635882', 'FFFFFFFFFF'),
      appyInfo.substring(0, 60),
    ]) {
      final preview = await previewPublic(tuReaderAppyAid, info);
      expect(preview.cardCount, 2);
      expect(preview.result.mergedCards, 1);
    }
  });

  const publicInfo =
      '020029000000000001010310477001234567890120240828203111160000';
  for (final (protocol, aid, body, city) in [
    ('TU', 'A000000632010105', publicInfo, '示例城市'),
    (
      'CU',
      'A00000000386980701',
      publicInfo.replaceRange(0, 8, '86980009'),
      '测试城市',
    ),
  ]) {
    final newCity = protocol == 'CU' ? body.replaceRange(4, 8, '1000') : body;
    for (final (change, hex, cityChanged) in [
      ('缺少公共信息', null, false),
      ('公共信息全空', 'FF' * 30, false),
      ('城市码改变', newCity, true),
    ]) {
      test('行旅录 $protocol 缺包时保留同一身份的匹配，较新应用$change时不沿用旧资料', () async {
        knowledge = await cityReference();
        final stored = await seedExtended(publicAid: aid, publicHex: body);
        final matched = stored.readerApps.single;
        expect(matched['cityName'], city);
        if (protocol == 'CU') expect(matched['officialName'], '示例交通卡');
        expect(matched['referenceVersion'], isNotNull);
        knowledge!.close();
        knowledge = protocol == 'TU' ? null : KnowledgeBase.empty();

        Future<CardArchiveDocument> add(PickedArchiveFile file) async {
          picker.file = file;
          await importOne(exclude: 'card-fixture');
          return singleDocument();
        }

        final older = await add(
          cardFixture(aid: aid, readAt: 1, publicFile: false),
        );
        expect(older.readerApps.single, matched);
        final same = await add(
          cardFixture(aid: aid, readAt: 3, hex: '${body}9000'),
        );
        expect(same.readerApps.single, matched);
        final changed = await add(
          _createFixture(
            temp.createTempSync(),
            cardInfo: true,
            appReadAt: 4,
            publicAid: aid,
            publicFile: hex != null,
            publicHex: hex,
            managementCity: cityChanged ? '1000' : '2900',
          ),
        );
        final info = changed.readerApps.single;
        expect(changed.readerHistory, hasLength(4));
        expect(info['unknown'], {'note': '春游'});
        if (cityChanged) {
          expect(info['serial'], matched['serial']);
          expect(info['cityCode'], '1000');
        } else {
          expect(info['serial'], isNull);
        }
        expect(info['cityName'], isNull);
        expect(info['officialName'], isNull);
        expect(
          info['identificationSource'],
          cityChanged ? CardIdentificationSources.parserOnly : isNull,
        );
        expect(info['referenceVersion'], isNull);
        expect(info['referenceHash'], isNull);
      });
    }
  }

  for (final (aid, body, start, length, issuer) in [
    ('A000000632010105', publicInfo, 0, 16, '0200300000000000'),
    ('A00000000386980701', publicInfo, 0, 4, '0400'),
    (tuReaderAppyAid, appyInfo, 96, 8, '02005200'),
  ]) {
    test('补导同号应用发卡方明确不同时不能覆盖原卡 $aid', () async {
      final stored = await seedExtended(publicAid: aid, publicHex: body);
      Future<ArchiveImportPreview> withIssuer(String value) =>
          previewPublic(aid, body.replaceRange(start, start + length, value));

      for (final fill in ['0', 'F']) {
        final incomplete = await withIssuer(fill * length);
        expect(incomplete.result.mergedCards, 1);
        expect(incomplete.cardCount, 2);
      }
      final conflict = await withIssuer(issuer);
      expect(conflict.result.mergedCards, 0);
      expect(conflict.result.insertedCards, 1);
      expect(conflict.summary, contains('跳过 1 张'));
      await transfer.confirmImport(conflict);
      final documents = await repository.exportDocuments();
      expectUnchanged(documents, stored);
    });
  }

  test('来源和应用相同但实卡序列号不同，跳过冲突卡并保留其他卡片', () async {
    final stored = await seedExtended();
    final preview = await previewPublic(
      'A000000632010105',
      '020029000000000001010310477001234567890220240828203111160000',
    );
    expect(preview.cardCount, 1);
    expect(preview.summary, contains('跳过 1 张'));
    expect(preview.result.insertedCards, 1);
    expect(preview.result.mergedCards, 0);
    await transfer.confirmImport(preview);
    final documents = await repository.exportDocuments();
    expect(documents, hasLength(2));
    expectUnchanged(documents, stored);

    await transfer.pickImport();
    await expectLater(
      transfer.previewTuReader(excluded: {'card-fixture'}),
      throwsA(
        isA<FormatException>().having((e) => e.message, '原因', contains('序列号')),
      ),
    );
    expect(transfer.hasPendingImport, isFalse);
  });

  test('补导暂缺应用的资料不显示过期卡号，应用重新出现后能找回扩展', () async {
    final stored = await seedExtended();
    Future<CardArchiveDocument> add(PickedArchiveFile file) async {
      picker.file = file;
      await importOne(exclude: 'card-fixture');
      return singleDocument();
    }

    final incomplete = await add(_createFixture(temp.createTempSync()));
    expect(incomplete.readerApps, isEmpty);
    expect(tuReaderCardFingerprints(incomplete.cardExtensions), isEmpty);
    expect(incomplete.readerHistory, hasLength(2));
    knowledge = KnowledgeBase.empty();
    await transfer.confirmImport(
      await transfer.previewTuReaderRematch(stored.card.id),
    );
    final preserved = await singleDocument();
    await repository.deleteCard(stored.card.id);
    await repository.importDocuments([preserved]);
    final completed = await add(cardFixture(readAt: 3));
    final info = completed.readerApps.single;
    expect(info['serial'], '03104770012345678901');
    expect(info['unknown'], {'note': '春游'});
    expect(completed.card.id, stored.card.id);
  });

  test('重新解析卡片资料保留应用扩展，仍可从原备份恢复其他卡', () async {
    picker.file = _createFixture(temp, cardInfo: true);
    final documents = (await transfer.pickImport())!.tuReaderPlan!.documents;
    final original = documents.singleWithoutRows;
    final other = documents.singleWhere((d) => d.card.id != original.card.id);
    final extended = withUnknownFields(original, future: true);
    final backup = [extended, other];
    await repository.importDocuments(backup);
    knowledge = await cityReference();
    await transfer.confirmImport(
      await transfer.previewTuReaderRematch(extended.card.id),
    );
    await repository.deleteCard(other.card.id);
    final matched = await singleDocument();
    final info = matched.readerApps.single;
    expect(info['cityName'], '示例城市');
    expect(info['unknown'], {
      'note': '春游',
      'future': [2, null],
    });
    expect(
      matched.cardExtensions['tuReaderDatabase'],
      original.cardExtensions['tuReaderDatabase'],
    );
    await expectLater(
      repository.importDocuments([other, original]),
      throwsFormatException,
    );
    final restored = await repository.importDocuments(backup);
    expect(restored.insertedCards, 1);
    final again = (await repository.exportDocuments()).singleById(
      original.card.id,
    );
    expect(again.cardExtensions, matched.cardExtensions);
  });

  Future<List<CardArchiveDocument>> importAt(int at) async {
    picker.file = cardFixture(readAt: at);
    await transfer.confirmImport((await transfer.pickImport())!);
    return repository.exportDocuments();
  }

  for (final olderFirst in [false, true]) {
    test('行旅录仅补导读取时间后可从完整备份恢复另一张卡，旧档案在本机=$olderFirst', () async {
      final before = await importAt(2);
      final after = await importAt(3);
      final older = before.singleWithoutRows;
      final newer = after.singleWithoutRows;
      final other = before.singleWithRows;
      await repository.deleteCard(other.card.id);
      if (olderFirst) {
        await restore(newer.card.id, older);
      }
      final input = olderFirst ? after : before;
      await restorePair(input);
      final restored = await repository.exportDocuments();
      final merged = restored.singleById(older.card.id);
      expect(merged.cardExtensions, newer.cardExtensions);
      expect(merged.readerHistory.map((s) => s['apps'].single['read_at']), [
        2,
        3,
      ]);
      expectUnchanged(restored, other);
      expect((await repository.importDocuments(input)).addedRecords, 0);
      expect(
        (await repository.exportDocuments())
            .singleById(older.card.id)
            .cardExtensions,
        newer.cardExtensions,
      );
    });
  }

  test('行旅录补导历史分叉、应用或未知字段冲突时拒绝整批恢复', () async {
    final before = await importAt(2);
    final after = await importAt(3);
    final local = after.singleWithoutRows;
    final other = before.singleWithRows;
    await repository.deleteCard(other.card.id);
    final snapshots = local.readerHistory.toList();
    final last = snapshots.last;
    final app = last['apps'].single as Map<String, dynamic>;
    Map<String, dynamic> snapshot(Map<String, dynamic> change) => {
      ...last,
      'apps': [
        {...app, 'read_at': 4, ...change},
      ],
    };
    final info = local.readerApps.single;
    for (final conflictFields in [
      for (final history in [
        [snapshots.first, snapshot({})],
        [
          ...snapshots,
          snapshot({'balance_fen': 999}),
        ],
        [
          ...snapshots,
          snapshot({'app_card_number': 'other'}),
        ],
        [
          ...snapshots,
          snapshot({'read_at': '4'}),
        ],
        [
          ...snapshots,
          snapshot({
            'unknown': {'read_at': 4},
          }),
        ],
        [
          ...snapshots,
          {...snapshot({}), 'raw': []},
        ],
      ])
        {
          'tuReaderDatabase': {'unselected': history},
        },
      {
        'tuReaderDatabase': {
          'another-source': [...snapshots, snapshot({})],
        },
      },
      {
        'tuReaderDatabase': {
          'unselected': [...snapshots, snapshot({})],
        },
        'tuReaderCardInfo': [
          {...info, 'referenceVersion': 'next'},
        ],
      },
    ]) {
      final conflict = local.copyWith(
        cardExtensions: {...local.cardExtensions, ...conflictFields},
      );
      final input = [other, conflict];
      await expectInvalidDocuments(input);
      expect((await singleDocument()).encode(), local.encode());
    }
  });

  test('restores other cards across a card information rematch', () async {
    picker.file = _createFixture(temp, cardInfo: true);
    await transfer.confirmImport((await transfer.pickImport())!);
    final before = await repository.exportDocuments();
    final original = before.singleWithoutRows;
    final other = before.singleWhere((d) => d.card.id != original.card.id);
    await repository.renameCard(original.card.id, '春游');
    knowledge = await cityReference();
    await transfer.confirmImport(
      await transfer.previewTuReaderRematch(original.card.id),
    );
    await repository.deleteCard(other.card.id);
    final matched = await singleDocument();
    final info = original.readerApps.single;
    for (final change in [
      {'serial': '03104770012345678902'},
      {'balanceFen': 301},
      {'unknown': 'preserve'},
      {'cityName': 123},
    ]) {
      final conflict = original.copyWith(
        cardExtensions: {
          ...original.cardExtensions,
          'tuReaderCardInfo': [
            {...info, ...change},
          ],
        },
      );
      await expectLater(
        repository.importDocuments([other, conflict]),
        throwsFormatException,
      );
    }
    final differentSource = original.copyWith(
      cardExtensions: {
        ...original.cardExtensions,
        'tuReaderDatabase': other.cardExtensions['tuReaderDatabase'],
      },
    );
    await expectLater(
      repository.importDocuments([other, differentSource]),
      throwsFormatException,
    );
    expect((await singleDocument()).toJson(), matched.toJson());
    await restorePair(before);
    final restored = await repository.exportDocuments();
    expectUnchanged(restored, other);
    final merged = restored.singleById(original.card.id);
    expect(merged.card.customName, '春游');
    expect(merged.cardExtensions, matched.cardExtensions);
    expect(merged.readerApps.single['cityName'], '示例城市');

    await restore(merged.card.id, original);
    await repository.importDocuments([matched]);
    final upgraded = (await repository.exportDocuments()).singleById(
      original.card.id,
    );
    expect(upgraded.cardExtensions, matched.cardExtensions);
  });

  test('rejects non-TrafArch JSON and CSV without writing', () async {
    for (final (name, source) in [
      (
        'transactions.json',
        '[{"displayDateTime":"2026-11-28 12:00:00","transitType":"公交","hex":"AB"}]',
      ),
      ('transactions.csv', '序号,交易时间,类型\n1,2026-11-28 12:00:00,公交'),
    ]) {
      picker.file = PickedArchiveFile(
        name,
        Uint8List.fromList(utf8.encode(source)),
      );
      await expectLater(transfer.pickImport(), throwsFormatException);
      expect(await repository.getAllCards(), isEmpty);
    }
  });

  final fixtures = Platform.environment['TA_TU_READER_SAMPLES'];
  if (fixtures != null) {
    test(
      'provided database restores five cards and can be imported twice',
      () async {
        knowledge = await KnowledgeBase.load(StationFixtureBundle());
        expect(knowledge!.loadIssues, isEmpty);
        final file = File('$fixtures/transitu-data.db');
        picker.file = PickedArchiveFile(
          'transitu-data.db',
          await file.readAsBytes(),
        );
        final first = (await transfer.pickImport())!;
        expect(first.cardCount, 5);
        expect(first.result.addedRecords, 49);
        expect(first.tuReaderPlan!.rawCount, 505);
        await transfer.confirmImport(first);
        final repeat = (await transfer.pickImport())!;
        expect(repeat.result.addedRecords, 0);
        expect(repeat.result.skippedRecords, 49);
        await transfer.confirmImport(repeat);
        expect(await repository.getAllCards(), hasLength(5));
        final cards = await repository.exportDocuments();
        expect(
          cards.map((card) => tuReaderCardFingerprints(card.cardExtensions)),
          everyElement(isNotEmpty),
        );
        expect(
          cards.map((card) => tuReaderApplicationBrands(card.cardExtensions)),
          unorderedEquals([
            {'tu'},
            {'tu'},
            {'cu'},
            {'tu', 'cu'},
            {'tu', 'lingnan'},
          ]),
        );
        final balances = cards.map(
          (card) => tuReaderWalletBalanceFen(card.cardExtensions),
        );
        expect(balances.every((wallet) => wallet != null), isTrue);
        expect(balances.where((balance) => balance == 0), hasLength(1));
        final applications = cards.expand((card) => card.readerApps).toList();
        expect(applications, hasLength(27));
        expect(
          applications.where(
            (app) =>
                app['protocol'] == 'TU' &&
                app['serial'] != null &&
                app['officialName'] != null,
          ),
          isNotEmpty,
        );
        expect(
          applications.where(
            (app) =>
                app['protocol'] == 'CU' &&
                app['serial'] != null &&
                app['referenceVersion'] != null,
          ),
          hasLength(2),
        );
        expect(
          applications.where(
            (app) =>
                app['applicationName'] == 'PAY.APPY' &&
                app['cardNumber'] != null,
          ),
          hasLength(1),
        );
        expect(
          applications.where(
            (app) =>
                app['applicationName'] == 'PAY.TICL' &&
                app['balanceFen'] != null,
          ),
          hasLength(1),
        );
        expect(
          cards.fold(0, (sum, card) => sum + card.importedRecords.length),
          49,
        );
      },
    );
  }
}

const _debit = '0001000000000000D20920001102340020240828120000';
const _credit = '0002000000000003E80220001102340020240828130000';

PickedArchiveFile _createFixture(
  Directory directory, {
  String sourceId = 'card-fixture',
  bool cardInfo = false,
  bool publicFile = true,
  String publicAid = 'A000000632010105',
  String? publicHex,
  String managementCity = '2900',
  int appReadAt = 2,
  int firstLastSeen = 2,
  int firstRowId = 1,
  int secondRowId = 2,
  bool extraPayment = false,
  String? firstDay = '20240828',
  bool tuWallet = false,
  bool truncatedFirst = false,
  bool secondTransaction = false,
  bool zeroFare = false,
  String? applicationNumber = '00001',
}) {
  final file = File('${directory.path}/fixture.db');
  final source = sqlite3.open(file.path);
  try {
    source.execute('''
      CREATE TABLE cards (card_id TEXT PRIMARY KEY, name TEXT, card_type TEXT, chip_uid TEXT, gradient_start_color INTEGER, gradient_end_color INTEGER, created_at INTEGER, last_read_at INTEGER);
      CREATE TABLE card_app (app_id INTEGER PRIMARY KEY, card_id TEXT, selected_aid TEXT, app_card_number TEXT, select_resp TEXT, balance_fen INTEGER, balance_resp TEXT, read_at INTEGER);
      CREATE TABLE transactions_archive (row_id INTEGER PRIMARY KEY, app_id INTEGER, sfi TEXT, hex TEXT, resolved_date TEXT, content_hash TEXT, first_seen_at INTEGER, last_seen_at INTEGER);
      CREATE TABLE raw_records (row_id INTEGER PRIMARY KEY, app_id INTEGER, sfi TEXT, hex TEXT, rec_no INTEGER, content_hash TEXT, first_seen_at INTEGER, last_seen_at INTEGER);
      INSERT INTO transactions_archive VALUES
        ($secondRowId,1,'0x18','$_debit','20240828','test-hash',1,2),
        (3,1,'0x1A','$_credit','20240828','test-hash',1,2);
      INSERT INTO raw_records VALUES (1,1,'0x18','$_debit',1,'test-hash',1,2);
    ''');
    source.execute(
      "INSERT INTO transactions_archive VALUES (?,1,'0x18',?,?,'test-hash',1,?)",
      [firstRowId, truncatedFirst ? '01' : _debit, firstDay, firstLastSeen],
    );
    if (extraPayment) {
      source.execute(
        "INSERT INTO transactions_archive VALUES (6,1,'0x18',?,?,'test-hash',1,2)",
        [_debit, firstDay == null ? '20240828' : null],
      );
    }
    source.execute(
      "INSERT INTO cards VALUES (?,'测试卡',?,NULL,0,0,0,0), ('unselected','第二张卡','CU',NULL,0,0,0,0)",
      [sourceId, tuWallet ? 'TU' : 'CU'],
    );
    source.execute('INSERT INTO card_app VALUES (1,?,?,?,NULL,0,NULL,0)', [
      sourceId,
      tuWallet ? 'A000000632010105' : 'A00000000386980701',
      applicationNumber,
    ]);
    if (zeroFare) {
      source.execute(
        "INSERT INTO transactions_archive VALUES (5,1,'0x18',?,'20240828','test-hash',1,2)",
        [_debit.replaceRange(10, 18, '00000000')],
      );
    }
    if (secondTransaction) {
      source.execute("""
        INSERT INTO card_app VALUES (2,'unselected','A00000000386980701','00002',NULL,0,NULL,0);
        INSERT INTO transactions_archive VALUES (4,2,'0x18','$_debit','20240828','test-hash',1,2);
      """);
    }
    if (cardInfo) {
      const public =
          '020029000000000001010310477001234567890120240828203111160000';
      source.execute(
        "INSERT INTO card_app VALUES (2,'unselected',?,'00002','9000',321,'0000012C',?)",
        [publicAid, appReadAt],
      );
      if (publicFile) {
        source.execute(
          """
        INSERT INTO raw_records VALUES
          (2,2,'0x15',?1,0,'test-hash',1,2),
          (3,2,'0x17',?2,0,'test-hash',1,2);
      """,
          [
            publicHex ?? public,
            '000000000000${managementCity}000100${'00' * 49}',
          ],
        );
      }
    }
  } finally {
    source.close();
  }
  return PickedArchiveFile('fixture.db', file.readAsBytesSync());
}
