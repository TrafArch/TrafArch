import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_projection_pages.dart';

void main() {
  test('整列校验与逐字节 CRC32 相同，支持非对齐视图和各种尾部长度', () {
    final endings = <int>{};
    for (var n = 0; n < 128 && endings.length < 8; n++) {
      final writer = ArchiveProjectionWriter();
      writer.add('records', n, (i) => [i, '测试数据-$i']);
      final blob = writer.finish({'count': n});
      endings.add(blob.length % 8);
      var crc = 0xffffffff;
      for (final byte in blob.skip(8)) {
        crc ^= byte;
        for (var bit = 0; bit < 8; bit++) {
          crc = (crc >>> 1) ^ (crc.isOdd ? 0xedb88320 : 0);
        }
      }
      expect(ByteData.sublistView(blob).getUint32(4), crc ^ 0xffffffff);
      final other = Uint8List(blob.length + 3)..setAll(3, blob);
      final pages = ArchiveProjectionPages.open(
        Uint8List.sublistView(other, 3),
      );
      expect(pages.metadata['count'], n);
    }
    expect(endings, hasLength(8));
  });

  test('超过旧整列展开限制仍能直接访问首尾，未滚到的票据不分配展示对象', () {
    const count = 2049;
    final writer = ArchiveProjectionWriter();
    final padding = 'x' * 9000;
    writer.add('ledger', count, (i) => [i, '第 $i 笔', padding]);
    writer.add('empty', 0, (_) => throw StateError('empty'));
    writer.add('last', 1, (_) => '尾段');
    final bytes = writer.finish({'id': 'cold', 'version': 2});
    final reader = ArchiveProjectionPages.open(bytes);
    expect(reader.metadata, {'id': 'cold', 'version': 2});
    final visited = <int>[];
    final rows = reader.rows<String>('ledger', (item) {
      final fields = item as List;
      visited.add(fields.first as int);
      expect((fields.last as String).length, 9000);
      return fields[1] as String;
    });
    expect(rows, hasLength(count));
    expect(visited, isEmpty);
    expect(rows.first, '第 0 笔');
    expect(rows.last, '第 2048 笔');
    expect(visited, isNot(contains(1024)));
    expect(visited.length, lessThan(100));
    expect(rows[1024], '第 1024 笔');
    expect(rows[1024], '第 1024 笔');
    expect(visited.where((n) => n == 1024), hasLength(1));
    expect(reader.rows('empty', (item) => item), isEmpty);
    expect(reader.rows('last', (item) => item).single, '尾段');
    expect(() => rows[-1], throwsRangeError);
    expect(() => rows[count], throwsRangeError);
    expect(() => rows[0] = '不应修改', throwsUnsupportedError);
    expect(() => rows.length = 0, throwsUnsupportedError);
  });

  test('未显示的分块、目录或校验值损坏时，在发布第一行之前拒绝整份结果', () {
    final writer = ArchiveProjectionWriter();
    writer.add('tickets', 350, (i) => [i, 'station $i']);
    final bytes = writer.finish({'revision': 'one'});
    for (final i in [0, 4, 8, 18, bytes.length ~/ 2, bytes.length - 1]) {
      final changed = Uint8List.fromList(bytes);
      changed[i] ^= 1;
      expect(() => ArchiveProjectionPages.open(changed), throwsFormatException);
    }
    for (final length in [0, 1, 8, 11, bytes.length - 1]) {
      expect(
        () => ArchiveProjectionPages.open(
          Uint8List.sublistView(bytes, 0, length),
        ),
        throwsFormatException,
      );
    }
    final reader = ArchiveProjectionPages.open(bytes);
    expect(() => reader.rows('other', (e) => e), throwsFormatException);
  });

  test('同一段的跨块顺序固定，长度和分段名称不可含糊', () {
    final writer = ArchiveProjectionWriter();
    expect(() => writer.add('bad', -1, (n) => n), throwsArgumentError);
    writer.add('rows', 113, (n) => n);
    expect(() => writer.add('rows', 2, (n) => n), throwsArgumentError);
    final reader = ArchiveProjectionPages.open(writer.finish({}));
    expect(reader.rows('rows', (e) => e), List.generate(113, (i) => i));
  });
}
