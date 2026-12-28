import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/trips/annual_footprints.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/gallery/annual_letter.dart';
import 'package:transit_card_analyzer/gallery/annual_letter_export.dart';

AnnualFootprintTrip _trip(
  String id, {
  required TripModeFilter mode,
  required List<AnnualFootprintEndpoint> endpoints,
}) => AnnualFootprintTrip(
  id: id,
  cards: const {'a': '甲卡'},
  clock: AnnualFootprintClock(DateTime.utc(2026, 7, 12)),
  mode: mode,
  endpoints: endpoints,
);

AnnualFootprintEndpoint _city(String id, String label) =>
    AnnualFootprintEndpoint(
      city: AnnualFootprintPlace(id: id, label: label),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('混合行程的来信首段、城市名单和列车次数与年度结果一致', () {
    final trips = <AnnualFootprintTrip>[
      for (var i = 0; i < 70; i++)
        _trip(
          'sh-$i',
          mode: i < 50 ? TripModeFilter.rail : TripModeFilter.bus,
          endpoints: [_city('tu:3100', '上海')],
        ),
      for (var i = 0; i < 35; i++)
        _trip(
          'hz-$i',
          mode: i < 30 ? TripModeFilter.rail : TripModeFilter.bus,
          endpoints: [_city('tu:3301', '杭州')],
        ),
      for (var i = 0; i < 21; i++)
        _trip(
          'nj-$i',
          mode: i < 16 ? TripModeFilter.rail : TripModeFilter.bus,
          endpoints: [_city('tu:3201', '南京')],
        ),
    ];
    final year = AnnualFootprints.fromTrips(trips).forYear(2026);
    final snapshot = AnnualLetterSnapshot.fromYear(year);
    expect(year.tripCount, 126);
    expect(snapshot.railCount, 96);
    expect(snapshot.cities.map((city) => city.label), ['上海', '杭州', '南京']);
    expect(
      annualLetterOpening(snapshot),
      '在 2026 年里，TrafArch 陪伴你走过了 3 座城市，乘坐了 96 次列车。',
    );
    expect(annualLetterCitySummary(snapshot), '去过 3 座城市');
    expect(annualLetterCityList(snapshot), '上海、杭州、南京');
    expect(annualLetterCardTitle(2026, ''), '我的年度足迹');
    expect(annualLetterCardTitle(2026, '小满'), '小满的年度足迹');
    expect(annualLetterPadCount(6), '06');
    expect(annualLetterPadCount(86), '86');
  });

  test('纯公交仍可制卡，信件改用乘车行程措辞', () {
    final year = AnnualFootprints.fromTrips([
      for (var i = 0; i < 16; i++)
        _trip(
          'bus-$i',
          mode: TripModeFilter.bus,
          endpoints: [
            _city(i < 8 ? 'tu:3100' : 'tu:3301', i < 8 ? '上海' : '杭州'),
          ],
        ),
    ]).forYear(2026);
    final snapshot = AnnualLetterSnapshot.fromYear(year);
    expect(snapshot.railCount, 0);
    expect(
      annualLetterOpening(snapshot),
      '在 2026 年里，TrafArch 陪伴你走过了 2 座城市，记录了 16 趟乘车行程。',
    );
    expect(annualLetterAvailable(2026, snapshot.tripCount), isTrue);
    expect(annualLetterAvailable(2025, snapshot.tripCount), isFalse);
    expect(annualLetterSalutation, '亲爱的朋友：');
    expect(annualLetterIndented('正文'), '　　正文');
    expect(annualLetterDate(2026), '2026 年 12 月 31 日');
    expect(annualLetterClosing, '此致');
    expect(annualLetterClosingSalute, '敬礼');
  });

  test('跨城一趟计入两座城市，列车只计一次', () {
    final year = AnnualFootprints.fromTrips([
      _trip(
        'cross',
        mode: TripModeFilter.rail,
        endpoints: [_city('tu:3100', '上海'), _city('tu:3301', '杭州')],
      ),
    ]).forYear(2026);
    final snapshot = AnnualLetterSnapshot.fromYear(year);
    expect(snapshot.cityCount, 2);
    expect(snapshot.railCount, 1);
  });

  test('地区占位名不进入图片名单，并给出待确认提示', () {
    final year = AnnualFootprints.fromTrips([
      _trip(
        'named',
        mode: TripModeFilter.rail,
        endpoints: [_city('tu:3201', '南京')],
      ),
      _trip(
        'coded',
        mode: TripModeFilter.bus,
        endpoints: [_city('tu:0001', '地区 0001')],
      ),
    ]).forYear(2026);
    final snapshot = AnnualLetterSnapshot.fromYear(year);
    expect(annualLetterCitySummary(snapshot), '在 2 处地区留下足迹');
    expect(annualLetterCityList(snapshot), '南京\n另有 1 处地区名称待确认');
    expect(
      annualLetterOpening(snapshot),
      '在 2026 年里，TrafArch 陪伴你在 2 处地区留下了足迹，乘坐了 1 次列车。',
    );
  });

  test('没有城市身份时保留列车次数', () {
    final year = AnnualFootprints.fromTrips([
      _trip('rail', mode: TripModeFilter.rail, endpoints: const []),
    ]).forYear(2026);
    final snapshot = AnnualLetterSnapshot.fromYear(year);
    expect(annualLetterCitySummary(snapshot), '暂未识别到乘车城市');
    expect(annualLetterOpening(snapshot), '在 2026 年里，TrafArch 陪伴你乘坐了 1 次列车。');
  });

  test('昵称按字素计数，空白可保存，超限给出提示', () {
    expect(normalizeAnnualLetterNickname('  小满\n '), '小满');
    expect(annualLetterNicknameError(''), isNull);
    expect(annualLetterNicknameError('小满'), isNull);
    expect(annualLetterGraphemeCount('👨‍👩‍👧‍👦'), 1);
    expect(annualLetterNicknameError('一二三四五六七八九十一二三四五六七八九十'), isNull);
    expect(annualLetterNicknameError('一二三四五六七八九十一二三四五六七八九十一'), '昵称最多 20 个字符');
  });

  test('基础卡片高度至少覆盖插画和统计区', () {
    final snapshot = AnnualLetterSnapshot.fromYear(
      AnnualFootprints.fromTrips([
        _trip(
          'nj',
          mode: TripModeFilter.rail,
          endpoints: [_city('tu:3201', '南京')],
        ),
      ]).forYear(2026),
    );
    final layout = AnnualLetterCardLayout.measure(
      snapshot: snapshot,
      nickname: '小满',
      night: false,
    );
    expect(layout.height, greaterThanOrEqualTo(annualLetterCardMinHeight));
    expect(layout.title, '小满的年度足迹');
    expect(layout.cityLines, isNotEmpty);
    expect(annualLetterFileName(2026, night: false), 'TrafArch-2026-Day.png');
    expect(annualLetterFileName(2026, night: true), 'TrafArch-2026-Night.png');
  });

  test('纪念车票导出图顶部插画铺满', () async {
    final snapshot = AnnualLetterSnapshot.fromYear(
      AnnualFootprints.fromTrips([
        for (var i = 0; i < 50; i++)
          _trip(
            'sh-$i',
            mode: TripModeFilter.rail,
            endpoints: [_city('tu:3100', '上海')],
          ),
        for (var i = 0; i < 20; i++)
          _trip(
            'hz-$i',
            mode: TripModeFilter.rail,
            endpoints: [_city('tu:3301', '杭州')],
          ),
        for (var i = 0; i < 16; i++)
          _trip(
            'nj-$i',
            mode: TripModeFilter.rail,
            endpoints: [_city('tu:3201', '南京')],
          ),
      ]).forYear(2026),
    );
    final art = await loadAnnualLetterArtPair();
    addTearDown(art.dispose);
    final day = await encodeAnnualLetterPng(
      snapshot: snapshot,
      nickname: '',
      night: false,
      art: art,
    );
    final night = await encodeAnnualLetterPng(
      snapshot: snapshot,
      nickname: '小满',
      night: true,
      art: art,
    );
    expect(day, isNotEmpty);
    expect(night, isNotEmpty);

    Future<ui.Image> decode(List<int> bytes) async {
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
      final frame = await codec.getNextFrame();
      return frame.image;
    }

    final dayImage = await decode(day);
    addTearDown(dayImage.dispose);
    expect(dayImage.width, annualLetterCardWidth.round());
    expect(
      dayImage.height,
      greaterThanOrEqualTo(annualLetterCardMinHeight.round()),
    );
    final pixels = await dayImage.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    expect(pixels, isNotNull);
    int sample(int x, int y) {
      final offset = (y * dayImage.width + x) * 4;
      return pixels!.getUint32(offset);
    }

    // 顶部左右应落在插画上，不再留出 SVG 纸边。
    expect(sample(40, 80), isNot(0));
    expect(sample(dayImage.width - 40, 80), isNot(0));
    expect(sample(40, 80), isNot(sample(40, dayImage.height - 40)));
  });
}
