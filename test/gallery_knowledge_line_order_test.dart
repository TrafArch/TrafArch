import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_knowledge_index.dart';

void main() {
  test('city projection only sorts single numbered metro lines, stably', () {
    const source = [
      '11号线',
      '机场联络线',
      '地鐵 ０２ 號線（支線）',
      '2', // TU 太原公交原名，不参与排序。
      '1号线',
      '1/2号线', // 复合标注无法归到单个号码。
      '10号线',
      '2号线',
      '亦庄T1线',
      '9号线',
      '快速公交1线',
      '2号线东支线',
      '松江有轨电车1号线',
      'S1线',
    ];
    final rawLines = [
      for (final name in source)
        {
          'name': name,
          'stations': ['$name 西站', '$name 东站'],
        },
    ];
    for (final system in ['TU', 'CU']) {
      final view = GalleryKnowledgeCityView.fromRegion(system, {
        'code': '0009',
        'lines': rawLines,
      });
      expect(view.lines.map((line) => line.name), [
        '1号线',
        '机场联络线',
        '地鐵 ０２ 號線（支線）',
        '2',
        '2号线',
        '1/2号线',
        '2号线东支线',
        '9号线',
        '亦庄T1线',
        '10号线',
        '快速公交1线',
        '11号线',
        '松江有轨电车1号线',
        'S1线',
      ], reason: system);
      expect(view.code, '0009');
      expect(view.lineCount, source.length);
      for (final line in view.lines) {
        expect(line.stations.map((station) => station.name), [
          '${line.name} 西站',
          '${line.name} 东站',
        ]);
      }
    }
    expect(rawLines.map((line) => line['name']), source);
  });
}
