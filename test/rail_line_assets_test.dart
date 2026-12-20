import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';

import 'support/rail_visual_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Flutter asset manifest excludes streamed reference resources',
    () async {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final assets = manifest.listAssets();
      expect(assets, isNot(contains('assets/data/reference_manifest.json')));
      expect(
        assets,
        isNot(contains('assets/data/TrafArch_Database_TU.sqlite')),
      );
      expect(
        assets,
        isNot(contains('assets/data/TrafArch_Database_CU.sqlite')),
      );
      expect(assets, isNot(contains('assets/data/TrafArch_Bus_TU.sqlite')));
      expect(assets, isNot(contains('dev/gallery/metro_logo_seed.json')));
      expect(
        assets.where(
          (path) =>
              path.startsWith('assets/Line_Icon/') ||
              path.startsWith('assets/metro/') ||
              path == 'third_party/railmapgen_palette/tu_colors.json',
        ),
        isEmpty,
      );
      expect(assets, contains('assets/icon/app_icon.png'));
      expect(assets, contains('assets/suica/manifest.json'));
      expect(assets, contains('third_party/railmapgen_palette/GPL-3.0.txt'));
    },
  );

  test(
    'rail SVG artwork uses the intended visible line badge heights',
    () async {
      final reference = await _paintedHeight('3910/3910_Line_04.svg');
      expect(reference, closeTo(24, .2));
      for (final city in ['2900', '3050']) {
        for (final line in ['01', '11']) {
          for (final suffix in ['', '_black']) {
            final asset = '$city/${city}_Line_$line$suffix.svg';
            expect(
              await _paintedHeight(asset),
              closeTo(reference, .4),
              reason: asset,
            );
          }
        }
      }
      final tianjinSvgs = Directory('assets/Line_Icon/1121')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.svg'));
      for (final file in tianjinSvgs) {
        final asset = '1121/${file.uri.pathSegments.last}';
        expect(
          await _paintedHeight(asset),
          closeTo(reference, .4),
          reason: asset,
        );
      }
      expect(await _paintedHeight('1000/1000_Line_01.svg'), closeTo(24, .2));
      expect(
        await _paintedHeight('3930/3930_Line_01.svg'),
        closeTo(22.875, .25),
      );
      expect(await _paintedHeight('3930/3930_Line_21.svg'), closeTo(24, .2));
    },
  );

  test('rail SVG manifest covers the supplied city artwork', () async {
    final manifest = jsonDecode(
      File('assets/Line_Icon/icons.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(manifest.keys.toSet(), {
      '1000',
      '1121',
      '2900',
      '3010',
      '3020',
      '3030',
      '3040',
      '3050',
      '3060',
      '3310',
      '3320',
      '3330',
      '3370',
      '3380',
      '3450',
      '3620',
      '3750',
      '3910',
      '3930',
      '5810',
      '5840',
      '5880',
      '6020',
      '6510',
      '6900',
    });
    final catalog = await loadRailVisualFixture();

    final registered = <String>{};
    for (final city in manifest.entries) {
      final icons = (city.value as Map)['icons'] as Map<String, dynamic>;
      for (final entry in icons.entries) {
        final config = entry.value as List;
        final file = config[0] as String;
        expect(config[1] as num, greaterThan(0), reason: entry.key);
        expect(config[2] as num, greaterThan(0), reason: entry.key);
        final path = 'assets/Line_Icon/${city.key}/$file';
        final darkPath = catalog.icon(city.key, entry.key)?.darkPath;
        for (final asset in [path, ?darkPath]) {
          expect(File(asset).existsSync(), isTrue, reason: asset);
          final source = File(asset).readAsStringSync();
          expect(source, isNot(contains('<style')), reason: asset);
          expect(source, isNot(contains('class=')), reason: asset);
          if (city.key == '2900') {
            expect(source, isNot(contains('<text')), reason: asset);
          }
          final viewBox = RegExp(r'viewBox="([^"]+)"').firstMatch(source);
          expect(viewBox, isNotNull, reason: asset);
          final dimensions = viewBox!
              .group(1)!
              .trim()
              .split(RegExp(r'\s+'))
              .map(double.parse)
              .toList(growable: false);
          expect(dimensions, hasLength(4), reason: asset);
          expect(dimensions[2], greaterThan(0), reason: asset);
          expect(dimensions[3], greaterThan(0), reason: asset);
          expect(config[1] as num, closeTo(dimensions[2], .001), reason: asset);
          expect(config[2] as num, closeTo(dimensions[3], .001), reason: asset);
          registered.add(asset.replaceFirst('assets/Line_Icon/', ''));
        }
      }
    }

    final supplied = Directory('assets/Line_Icon')
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.path.replaceAll('\\', '/'))
        .where((path) => path.endsWith('.svg'))
        .map((path) => path.replaceFirst('assets/Line_Icon/', ''))
        .toSet();
    expect(registered, supplied);
    expect(registered, hasLength(346));
    expect(
      registered,
      containsAll([
        '1000/1000_Line_01.svg',
        '1000/1000_Line_0A_5A.svg',
        '1000/Northeast_Loop_Line.svg',
        '3910/3910_Line_04.svg',
        '3910/3910_Line_F1.svg',
        '3930/3930_Line_06.svg',
        '5810/5810_Line_60.svg',
        '5810/5810_Line_68.svg',
      ]),
    );
    expect(
      File('assets/Line_Icon/3910/3910_Line_04.svg').readAsStringSync(),
      contains('fill="#ff7f41"'),
    );
    expect(
      File('assets/Line_Icon/3910/3910_Line_F1.svg').readAsStringSync(),
      contains('fill="#00ADB9"'),
    );
    expect(
      catalog.icon('3930', 'BRT')?.path,
      'assets/Line_Icon/3930/3930_Line_21.svg',
    );
    expect(catalog.icon('3930', '21号线'), isNull);
    expect(catalog.tuCode('1121', '天津市', 'tu'), '1121');
    for (final (label, suffix) in [
      for (var number = 1; number <= 11; number++)
        ('$number号线', number.toString().padLeft(2, '0')),
      ('津静线', '21'),
      ('津靜線', '21'),
      ('Z4线', 'Z4'),
      ('z4', 'Z4'),
      ('Z4線', 'Z4'),
    ]) {
      final line = catalog.lineKey('1121', label);
      expect(
        catalog.icon('1121', line)?.path,
        'assets/Line_Icon/1121/1121_Line_$suffix.svg',
        reason: label,
      );
    }
    expect(catalog.tuCode('3050', '苏州市', 'tu'), '3050');
    for (final (code, lineNumbers) in [
      ('2900', List<int>.generate(18, (index) => index + 1)),
      ('3050', [1, 2, 3, 4, 5, 6, 7, 8, 11]),
    ]) {
      for (final number in lineNumbers) {
        final suffix = number.toString().padLeft(2, '0');
        final stem = 'assets/Line_Icon/$code/${code}_Line_$suffix';
        final icon = catalog.icon(code, '$number号线');
        expect(icon?.path, '$stem.svg');
        expect(icon?.darkPath, '${stem}_black.svg');
      }
    }
  });

  test('rail artwork follows the source line names and city codes', () async {
    final catalog = await loadRailVisualFixture();
    const examples = [
      ('3010', 'TU', '3号线', '3010/3010_Line_07', true),
      ('3010', 'TU', 'S2/宁马线', '3010/3010_Line_10', true),
      ('3010', 'TU', 'S4线', '3750/3750_Line_0E', false),
      ('3020', 'TU', 'S1线', '3020/3020_Line_14', false),
      ('3030', 'TU', '6号线', '3030/3030_Line_06', false),
      ('3040', 'TU', '2号线', '3040/3040_Line_02', true),
      ('3060', 'TU', '1号线', '3060/3060_Line_01', false),
      ('3100', 'CU', '19号线', '3310/3310_Line_19', false),
      ('3150', 'CU', '3号线', '3320/3320_Line_03', true),
      ('3330', 'TU', 'S2线', '3330/3330_Line_02', false),
      ('3120', 'CU', '1号线', '3370/3370_Line_88_89', false),
      ('3380', 'TU', '金义东线', '3380/3380_Line_01', false),
      ('3450', 'TU', 'S1线', '3450/3450_Line_01', false),
      ('3620', 'TU', '2号线', '3620/3620_Line_02', true),
      ('3750', 'TU', '宁滁线', '3750/3750_Line_0E', false),
      ('3930', 'TU', '9号线', '3930/3930_Line_09', false),
      ('5810', 'TU', '1号线', '5810/5810_Line_01', false),
      ('5810', 'TU', '22号线', '5810/5810_Line_22', false),
      ('5880', 'TU', '2号线', '5880/5880_Line_02', false),
      ('5880', 'TU', '3号线', '5880/5880_Line_03', false),
      ('5880', 'TU', '广佛线', '5810/5810_Line_60', false),
      ('6020', 'TU', '1号线', '6020/6020_Line_01', false),
      ('6020', 'TU', '2号线', '6020/6020_Line_02', false),
      ('6100', 'CU', '19号线', '6510/6510_Line_19', true),
      ('6510', 'TU', 'S3线', '6510/6510_Line_73', true),
      ('6900', 'TU', '3号线', '6900/6900_Line_03', true),
      ('6900', 'TU', '6号线', '6900/6900_Line_06', true),
      ('6900', 'TU', '29号线', '6900/6900_Line_29', true),
      ('6900', 'TU', '空港线', '6900/6900_Line_03_Konggang', true),
      ('6900', 'TU', '环线', '6900/6900_Line_50', true),
      ('6900', 'TU', '江跳线', '6900/6900_Line_51', true),
      ('6900', 'TU', '國博線', '6900/6900_Line_56', true),
      ('6900', 'TU', '璧铜线', '6900/6900_Line_72', true),
    ];
    for (final (code, system, label, asset, hasDark) in examples) {
      final city = catalog.tuCode(code, null, system)!;
      final icon = catalog.icon(city, catalog.lineKey(city, label));
      expect(icon?.path, 'assets/Line_Icon/$asset.svg', reason: '$city $label');
      expect(
        icon?.darkPath,
        hasDark ? 'assets/Line_Icon/${asset}_black.svg' : null,
      );
      for (final suffix in ['', if (hasDark) '_black']) {
        expect(await _paintedHeight('$asset$suffix.svg'), closeTo(24, .4));
      }
    }
  });

  test('Guangdong intercity line names resolve to the supplied SVGs', () async {
    final catalog = await loadRailVisualFixture();
    const files = {
      '广清城际': '70',
      '广州东环城际': '71_75_76',
      '广肇城际': '72',
      '广惠城际': '73',
      '琶莲城际': '74',
      '新白广城际': '77_78',
      '穗深城际': '77_78',
    };
    for (final entry in files.entries) {
      final line = catalog.lineKey('5810', entry.key);
      expect(
        catalog.icon('5810', line)?.path,
        'assets/Line_Icon/5810/5810_Line_${entry.value}.svg',
        reason: entry.key,
      );
    }
    for (final suffix in files.values.toSet()) {
      final asset = '5810/5810_Line_$suffix.svg';
      expect(await _paintedHeight(asset), closeTo(24, .2), reason: asset);
    }
  });

  test('Shenzhen line names resolve to the supplied SVGs', () async {
    final catalog = await loadRailVisualFixture();
    const code = '5840';
    expect(catalog.tuCode('5180', '深圳市', 'CU'), code);
    for (final (number, suffix) in [
      (1, '68'),
      (2, '60'),
      (3, '61'),
      (4, '62'),
      (5, '63'),
      (6, '64'),
      (7, '65'),
      (8, '66'),
      (9, '67'),
      (10, '40'),
      (11, '41'),
    ]) {
      final line = '$number号线';
      final asset = '$code/${code}_Line_$suffix.svg';
      expect(catalog.icon(code, line)?.path, 'assets/Line_Icon/$asset');
      expect(await _paintedHeight(asset), closeTo(24, .25), reason: asset);
    }
  });

  test('offline palette keeps verified mappings and its upstream license', () {
    final local = jsonDecode(
      File('assets/Line_Icon/icons.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final palette = jsonDecode(
      File('third_party/railmapgen_palette/tu_colors.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(palette['revision'], '993a7d4dfa9277740f7a8952ed2b502309c45390');
    final cities = palette['cities'] as Map<String, dynamic>;
    final rmgCities = palette['rmgCities'] as Map<String, dynamic>;
    expect(rmgCities, hasLength(48));
    expect(
      rmgCities.values
          .map((city) => ((city as Map)['lines'] as List).length)
          .fold(0, (sum, count) => sum + count),
      542,
    );
    expect((cities['3910'] as Map)['colors']['滨海快线'], '#00ADBB');
    expect((cities['2900'] as Map)['colors']['4号线'], '#461D84');
    expect((cities['5810'] as Map)['colors']['APM线'], '#00B5E2');
    final shenzhen = cities['5840'] as Map<String, dynamic>;
    expect(
      shenzhen['sourceSha256'],
      'ef616414fc0c78ea9ae4c38e06f33b9cb819132ebf195381ff387bff25da18b5',
    );
    expect(shenzhen['colors'], {
      '1号线': '#00B140',
      '2号线': '#B94700',
      '3号线': '#00A9E0',
      '4号线': '#DA291C',
      '5号线': '#A05EB5',
      '6号线': '#00C7B1',
      '7号线': '#0033A0',
      '8号线': '#B94700',
      '9号线': '#7B6469',
      '10号线': '#F8779E',
      '11号线': '#672146',
      '坪山云巴1号线': '#1974D2',
    });
    expect((palette['cuToTu'] as Map)['2000'], '2900');
    expect((palette['cuToTu'] as Map)['5180'], '5840');

    final catalog = GalleryRailLineCatalog.fromJson(local, palette);
    expect(catalog.tuCode('3910', '福州市', 'tu'), '3910');
    expect(catalog.tuCode('2000', '上海', 'cu'), '2900');
    expect(catalog.tuCode('5180', '深圳', 'cu'), '5840');
    expect(catalog.lineKey('3910', 'F1'), '滨海快线');
    expect(catalog.lineKey('1000', '怀柔-密云线'), '怀密线');
    expect(
      catalog.icon('3910', '滨海快线')?.path,
      'assets/Line_Icon/3910/3910_Line_F1.svg',
    );
    expect(
      catalog.icon('1000', '18号线')?.path,
      'assets/Line_Icon/1000/1000_Line_12.svg',
    );
    for (final (name, suffix) in [
      ('浦江线', 'PJ'),
      ('磁浮线', '90'),
      ('机场联络线', '51'),
      ('市域机场线', '51'),
    ]) {
      final line = catalog.lineKey('2900', name);
      expect(
        catalog.icon('2900', line)?.path,
        'assets/Line_Icon/2900/2900_Line_$suffix.svg',
      );
    }
    expect(catalog.paletteColor('2900', '4号线')?.toARGB32(), 0xff461d84);
    expect(catalog.paletteColor('2900', '机场联络线')?.toARGB32(), 0xff236890);
    expect(catalog.paletteColor('5840', '4号线')?.toARGB32(), 0xffda291c);
    expect(catalog.paletteColor('5840', '8号线')?.toARGB32(), 0xffb94700);
    expect(catalog.paletteColor('5840', '8号线（原）')?.toARGB32(), 0xffe45dbf);
    expect(catalog.paletteColor('5840', '12号线')?.toARGB32(), 0xffa192b2);
    expect(catalog.paletteColor('5840', '6号线支线')?.toARGB32(), 0xff168773);

    final license = File('third_party/railmapgen_palette/GPL-3.0.txt')
        .readAsStringSync();
    expect(license, contains('GNU GENERAL PUBLIC LICENSE'));
    expect(license, contains('Version 3, 29 June 2007'));
    expect(
      File('third_party/railmapgen_palette/README.md').readAsStringSync(),
      contains('https://github.com/railmapgen/rmg-palette'),
    );
  });
}

Future<double> _paintedHeight(String path) async {
  final info = await vg.loadPicture(
    SvgBytesLoader(File('assets/Line_Icon/$path').readAsBytesSync()),
    null,
  );
  const samplesPerDp = 8.0;
  const sampleHeight = 192;
  final scale = sampleHeight / info.size.height;
  final recorder = ui.PictureRecorder();
  (ui.Canvas(recorder)..scale(scale)).drawPicture(info.picture);
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(
      (info.size.width * scale).ceil(),
      sampleHeight,
    );
    final pixels = (await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    int? firstRow;
    var lastRow = -1;
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final alpha = pixels.getUint8((y * image.width + x) * 4 + 3);
        if (alpha >= 128) {
          firstRow ??= y;
          lastRow = y;
          break;
        }
      }
    }
    return firstRow == null ? 0 : (lastRow - firstRow + 1) / samplesPerDp;
  } finally {
    image?.dispose();
    picture.dispose();
    info.picture.dispose();
  }
}
