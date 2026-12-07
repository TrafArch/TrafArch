import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_calendar.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';

void main() {
  test('行程日期按卡内年月日与设备今天比较，昨天可跨年', () {
    final today = DateTime(2027, 1, 1, 0, 1);
    expect(galleryTripDateLabel(DateTime.utc(2027, 1, 1, 23), today), '今天');
    expect(galleryTripDateLabel(DateTime.utc(2026, 12, 31, 1), today), '昨天');
    expect(galleryTripDateLabel(DateTime(2026, 12, 30), today), '2026年12月30日');
    expect(galleryTripDateLabel(DateTime(2027, 1, 2), today), '1月2日');
    final march9 = DateTime(2026, 3, 9);
    expect(galleryTripDateLabel(DateTime(2026, 3, 8), march9), '昨天');
    expect(galleryTripDateLabel(DateTime(2026, 3, 7), march9), '3月7日');
  });

  final data = GalleryData(
    jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
        as GalleryRecord,
  );
  test('详情只给精确到月的有效期标注未记录日', () {
    for (final (valid, label) in [
      ('2029-12-31', '2029-12-31'),
      ('2029-12', '2029-12（未记录日）'),
      ('未知', '未知'),
      ('—', '未知'),
    ]) {
      final card = GalleryCard.fromJson({...data.cards.first, 'valid': valid});
      expect(card.validityLabel, label);
    }
  });
  test(
    'wallet read date removes clock precision without rewriting the source',
    () {
      for (final (original, expected) in [
        ('今天 09:41', '今天'),
        ('昨天 20:12', '昨天'),
        ('10月20日 18:03', '10月20日'),
        ('2026-11-09 09:41:05', '2026-11-09'),
        ('2026-11-09T09:41:05+08:00', '2026-11-09'),
        ('2026-11-09', '2026-11-09'),
        ('未记录', '未记录'),
        ('09:41', '日期未记录'),
        ('', '日期未记录'),
      ]) {
        final card = GalleryCard.fromJson({
          ...data.cards.first,
          'when': original,
        });
        expect(card.readDateLabel, expected);
        expect(card.when, original);
      }
    },
  );
}
