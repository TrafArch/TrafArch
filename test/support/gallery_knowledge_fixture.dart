import 'dart:convert';
import 'dart:io';

import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_knowledge_index.dart';

import 'tu_scenario.dart';

/// Generate enough fictitious content to exercise lazy lists and scrolling.
GalleryRecord galleryKnowledgeFixture() {
  final root = jsonDecode(
    File('assets/gallery/fixtures.json').readAsStringSync(),
  ) as GalleryRecord;
  final systems = root['knowledge']['systems'] as Map;
  for (final system in systems.entries) {
    final tu = system.key == 'tu';
    final item = system.value as Map;
    item['source'] = '示例数据';
    item['regions'] = [
      for (var i = 0; i < 18; i++)
        {
          'code': '${(tu ? 1000 : 2000) + i}',
          'name': '示例城市$i',
          'province': '测试省',
          'entries': 24,
          'lineCount': 24,
          'lines': [
            for (var line = 1; line <= 24; line++)
              {
                'name': '$line号线',
                'stations': ['$line号站'],
              },
          ],
        },
    ];
  }
  return root;
}

/// Search exercises real SQLite indexing but never reads local release files.
GalleryKnowledgeIndex gallerySearchFixture({int stationsBeforeTerminus = 0}) {
  final dir = Directory.systemTemp.createTempSync('test-knowledge-');
  try {
    final fixture = stationScenario((data) {
      data.city('1000', '北京');
      data.city('2900', '上海');
      data.city('5840', '示例市');
      for (var i = 1; i <= 24; i++) {
        final line = i.toString().padLeft(2, '0');
        data.add('1000', '1000${line}0001', 'M0.i0.a', '$i号线', '站$i');
      }
      for (var i = 0; i < stationsBeforeTerminus; i++) {
        data.add('2900', '29000010${1000 + i}', 'M0.i0.a', '10号线', '中途站$i');
      }
      data.add(
        '2900',
        '290000100018',
        'M0.i0.a',
        '10号线',
        '示例终点',
        prefix: '29000010',
      );
      data.add('5840', '51802', 'M0.y.b', '', '', owner: '5180');
    });
    return GalleryKnowledgeIndex.fromPaths({
      for (final (id, bytes) in [('TU', fixture.tu), ('CU', fixture.cu)])
        id: (File.fromUri(
          dir.uri.resolve('$id.sqlite'),
        )..writeAsBytesSync(bytes)).path,
    });
  } finally {
    dir.deleteSync(recursive: true);
  }
}
