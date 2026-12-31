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

  test('同一趟两端在同一城市时，已核实的城市名优先于地区占位名', () {
    final year = AnnualFootprints.fromTrips([
      _trip(
        'one',
        mode: TripModeFilter.rail,
        endpoints: [_city('tu:3100', '地区 3100'), _city('tu:3100', '上海')],
      ),
    ]).forYear(2026);
    final snapshot = AnnualLetterSnapshot.fromYear(year);
    expect(year.cities.single.count, 1);
    expect(annualLetterCityList(snapshot), '上海');
    expect(annualLetterCitySummary(snapshot), '去过 1 座城市');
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

  test('昼夜纪念车票顶部铺满插画，页脚使用 TrafArch 应用图标', () async {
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
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    }

    final iconPixels = (await art.icon.toByteData())!;
    int iconPixel(int x, int y) =>
        iconPixels.getUint32((y * art.icon.width + x) * 4);

    for (final png in [day, night]) {
      final image = await decode(png);
      addTearDown(image.dispose);
      expect(image.width, annualLetterCardWidth.round());
      expect(
        image.height,
        greaterThanOrEqualTo(annualLetterCardMinHeight.round()),
      );
      final pixels = (await image.toByteData())!;
      int sample(int x, int y) => pixels.getUint32((y * image.width + x) * 4);

      // Both top corners show the scene inside the SVG card.
      final footerColor = sample(40, image.height - 100);
      expect(sample(40, 80), isNot(footerColor));
      expect(sample(image.width - 40, 80), isNot(footerColor));

      // Sample flat areas of the official icon's background and route stroke.
      final iconTop = image.height - 181;
      expect(sample(125, iconTop + 15), iconPixel(256, 85));
      expect(sample(125, iconTop + 26), iconPixel(256, 147));

      // Check the rendered PNG, not just the layout constants. Both lines
      // should be visible with a clear strip of background between them.
      void expectTwoCenteredLines(int left) {
        final inkRows = <int>[
          for (var y = iconTop - 12; y < iconTop + 104; y++)
            if (Iterable.generate(
              120,
              (i) => sample(left + i, y),
            ).any((pixel) => pixel != footerColor))
              y,
        ];
        final gaps = [
          for (var i = 1; i < inkRows.length; i++)
            if (inkRows[i] - inkRows[i - 1] > 6)
              inkRows[i] - inkRows[i - 1] - 1,
        ];
        expect(gaps, hasLength(1));
        expect((inkRows.first + inkRows.last) / 2, closeTo(iconTop + 46, 5));
      }

      expectTwoCenteredLines(210);
      final right = image.width - annualLetterCardInset.round();
      expectTwoCenteredLines(right - 120);
      // Allow for glyph side bearings instead of assuming a painted edge.
      for (final center in [iconTop + 24, iconTop + 68]) {
        final columns = [
          for (var x = right - 150; x < right + 20; x++)
            if (Iterable.generate(
              36,
              (i) => sample(x, center - 18 + i),
            ).any((pixel) => pixel != footerColor))
              x,
        ];
        expect(columns.last, inInclusiveRange(right - 8, right - 1));
        expect(columns.first, inInclusiveRange(right - 120, right - 112));
      }
    }
  });

  test('昼夜卡片导出的 PNG 两侧票孔和圆角透出同一背景', () async {
    const snapshot = AnnualLetterSnapshot(
      year: 2026,
      tripCount: 1,
      railCount: 1,
      cities: [AnnualLetterCity(label: '上海', named: true)],
    );
    final assets = await loadAnnualLetterArtPair();
    addTearDown(assets.dispose);
    for (final night in [true, false]) {
      final bytes = await encodeAnnualLetterPng(
        snapshot: snapshot,
        nickname: '小满',
        night: night,
        art: assets,
      );
      final codec = await ui.instantiateImageCodec(bytes);
      addTearDown(codec.dispose);
      final image = (await codec.getNextFrame()).image;
      addTearDown(image.dispose);
      final pixels = (await image.toByteData())!;
      int sample(int x, int y) => pixels.getUint32((y * image.width + x) * 4);
      final dividerY = image.height - annualLetterFooterHeight.round();
      expect(sample(2, 2), 0);
      for (final x in [10, image.width - 10]) {
        expect(sample(x, dividerY), sample(2, 2), reason: '夜间 $night，票孔 x=$x');
        expect(sample(x, dividerY - 48) & 0xff, 255);
        expect(sample(x, dividerY + 48) & 0xff, 255);
      }
    }
  });

  test('纪念车票插画等比居中裁切', () async {
    const snapshot = AnnualLetterSnapshot(
      year: 2026,
      tripCount: 0,
      railCount: 0,
      cities: [],
    );
    final layout = AnnualLetterCardLayout.measure(
      snapshot: snapshot,
      nickname: '',
      night: false,
    );
    final assets = await loadAnnualLetterArtPair();
    addTearDown(assets.dispose);
    final sceneRecorder = ui.PictureRecorder();
    final scene = ui.Canvas(sceneRecorder);
    const blue = ui.Color(0xFF0044AA);
    const yellow = ui.Color(0xFFFFCC00);
    scene.drawColor(blue, ui.BlendMode.src);
    scene.drawRect(
      ui.Rect.fromCenter(
        center: const ui.Offset(545, 367),
        width: 120,
        height: 120,
      ),
      ui.Paint()..color = yellow,
    );
    final art = sceneRecorder.endRecording();
    addTearDown(art.dispose);

    final recorder = ui.PictureRecorder();
    paintAnnualLetterCard(
      canvas: ui.Canvas(recorder),
      layout: layout,
      art: art,
      icon: assets.icon,
      snapshot: snapshot,
    );
    final picture = recorder.endRecording();
    addTearDown(picture.dispose);
    final image = await picture.toImage(annualLetterCardWidth.round(), 700);
    addTearDown(image.dispose);
    final pixels = (await image.toByteData())!;
    int sample(int x, int y) => pixels.getUint32((y * image.width + x) * 4);

    // The 120 × 120 source square stays centered and becomes 200 × 200.
    const yellowRgba = 0xFFCC00FF;
    const blueRgba = 0x0044AAFF;
    expect(sample(451, 350), yellowRgba);
    expect(sample(648, 350), yellowRgba);
    expect(sample(550, 251), yellowRgba);
    expect(sample(550, 448), yellowRgba);
    expect(sample(449, 350), blueRgba);
    expect(sample(650, 350), blueRgba);
    expect(sample(550, 249), blueRgba);
    expect(sample(550, 450), blueRgba);
  });
}
