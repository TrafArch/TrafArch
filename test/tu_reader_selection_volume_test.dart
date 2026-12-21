import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_import.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';

class _CountedDocument extends CardArchiveDocument {
  _CountedDocument(int index, {String? source})
    : super(
        card: SavedCard(
          id: 'local-$index',
          cardFingerprint: 'fp-$index',
          cardType: 'other',
          customName: '档案 $index',
          identificationSource: 'unknown',
          createdAt: 1,
          updatedAt: 1,
        ),
        batches: const [],
        fieldObservationTimes: const {},
        cardExtensions: {
          if (source != null) 'tuReaderDatabase': {source: []},
        },
      );

  int reads = 0;
  @override
  Map<String, dynamic> get cardExtensions {
    reads++;
    return super.cardExtensions;
  }
}

void main() {
  test('1000 个导入来源各自查询目标时只索引一次档案', () {
    final docs = [
      for (var i = 0; i < 1000; i++) _CountedDocument(i),
      _CountedDocument(1000, source: 'known'),
      _CountedDocument(1001, source: 'ambiguous'),
      _CountedDocument(1002, source: 'ambiguous'),
    ];
    final selection = TuReaderImport(const [], docs);
    for (var i = 0; i < 1000; i++) {
      expect(selection.existingTarget('src-$i'), isNull);
      expect(selection.cardNames['local-$i'], '档案 $i');
    }
    expect(selection.cardNames, hasLength(1000));
    expect(selection.existingTarget('known'), 'local-1000');
    expect(() => selection.existingTarget('ambiguous'), throwsFormatException);
    final reads = docs.fold(0, (count, doc) => count + doc.reads);
    expect(reads, lessThanOrEqualTo(2 * docs.length));
  });

  testWidgets('补导前列明实卡冲突且不能勾选，仍可选择同批次其他卡', (tester) async {
    TuReaderFields sample(String suffix) => {
      'card': {'card_id': 'known'},
      'apps': [
        {'app_id': 2, 'selected_aid': 'A000000632010105'},
      ],
      'raw': [
        {
          'app_id': 2,
          'sfi': '0x15',
          'rec_no': 0,
          'hex':
              '02002900000000000101031047700123456789${suffix}20240828203111160000',
        },
      ],
    };
    final selection = TuReaderImport(
      [
        TuReaderCard('known', '同名卡', const [], sample('02')),
        const TuReaderCard('new', '新卡', [], {}),
      ],
      [
        _CountedDocument(1).copyWith(
          cardExtensions: {
            'tuReaderDatabase': {
              'known': [
                sample('01'),
                {'apps': [], 'raw': []},
              ],
            },
          },
        ),
      ],
    );
    TuReaderCardChoices? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showTuReaderCardSelection(context, selection);
              },
              child: const Text('选择备份'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('选择备份'));
    await tester.pumpAndSettle();
    expect(find.textContaining('序列号'), findsOneWidget);
    final tile = tester.widget<CheckboxListTile>(
      find.widgetWithText(CheckboxListTile, '同名卡'),
    );
    expect(tile.onChanged, isNull);
    expect(tile.value, isFalse);
    await tester.tap(find.text('匹配并预览'));
    await tester.pumpAndSettle();
    expect(result!.excluded, {'known'});
  });

  testWidgets('同一文件中的来源去掉空格后重名时隔离两张卡，其他卡可选择或取消', (tester) async {
    TuReaderCard card(String raw) =>
        TuReaderCard(raw.trim(), '来源 $raw', const [], {
          'card': {'card_id': raw},
          'apps': [],
          'raw': [],
        });
    final selection = TuReaderImport([
      card('same'),
      card(' same '),
      card('ok'),
    ], const []);
    final plan = selection.plan(null);
    expect(plan.blockedCards, 2);
    expect(plan.documents, hasLength(1));
    expect(plan.unassignedSources, {'ok'});
    TuReaderCardChoices? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showTuReaderCardSelection(context, selection);
              },
              child: const Text('选择备份'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('选择备份'));
    await tester.pumpAndSettle();
    expect(find.textContaining('来源标识冲突'), findsNWidgets(2));
    await tester.tap(find.text('来源 ok'));
    await tester.pumpAndSettle();
    final submit = find.widgetWithText(FilledButton, '匹配并预览');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(find.text('来源 ok'));
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(result!.excluded, {'same'});
  });

  testWidgets('千张来源卡和千个导入目标随滚动构建，取消选择保留原目标', (tester) async {
    final selection = TuReaderImport(
      [
        for (var i = 0; i < 1000; i++)
          TuReaderCard('src-$i', '来源 $i', const [], const {}),
      ],
      [
        for (var i = 0; i < 1000; i++) _CountedDocument(i),
        _CountedDocument(1000, source: 'src-0'),
      ],
    );
    TuReaderCardChoices? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showTuReaderCardSelection(context, selection);
              },
              child: const Text('选择备份'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('选择备份'));
    await tester.pumpAndSettle();
    final sources = find.byType(CheckboxListTile);
    expect(sources.evaluate().length, inInclusiveRange(2, 20));
    expect(find.text('来源 999'), findsNothing);
    expect(find.text('档案 0'), findsNothing);
    await tester.tap(find.text('导入到').first);
    await tester.pumpAndSettle();
    final options = find.byType(ListTile);
    expect(options.evaluate().length, inInclusiveRange(3, 28));
    expect(find.text('档案 999'), findsNothing);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).last);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('档案 999'));
    await tester.pumpAndSettle();
    expect(find.text('档案 999'), findsOneWidget);
    await tester.tap(find.text('导入到').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.text('档案 999'), findsOneWidget);
    await tester.tap(find.text('来源 0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匹配并预览'));
    await tester.pumpAndSettle();
    expect(result!.excluded, {'src-0'});
    expect(result!.targets, {'src-1': 'local-999'});
    await tester.tap(find.text('选择备份'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
}
