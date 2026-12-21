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
      // New asset names must not silently reintroduce a station database,
      // palette or city-specific image set under a different directory.
      final unexpected = assets.where((path) {
        if (path.startsWith('packages/')) return false;
        if (path == 'assets/data/card_provider_registry.json' ||
            path == 'third_party/railmapgen_palette/README.md' ||
            path == 'third_party/railmapgen_palette/GPL-3.0.txt') {
          return false;
        }
        return !const [
          'assets/suica/',
          'assets/icon/',
          'assets/contributors/',
          'assets/gallery/',
          'third_party/amusement_ic/',
        ].any(path.startsWith);
      });
      expect(unexpected, isEmpty);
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
