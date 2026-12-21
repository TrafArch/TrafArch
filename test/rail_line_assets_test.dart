import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('the gallery preview contains no reference snapshots', () async {
    final gallery = jsonDecode(
      await rootBundle.loadString('assets/gallery/fixtures.json'),
    ) as Map;
    for (final system in (gallery['knowledge']['systems'] as Map).values) {
      expect(system['regions'], isEmpty);
      expect(system['sha256'], isEmpty);
    }
  });
}
