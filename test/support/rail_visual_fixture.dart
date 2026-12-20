import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';

/// Reads the source assets retained in the repository, not flutter_assets.
class RailVisualFixtureBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(File(key).readAsBytesSync());
}

Future<GalleryRailLineCatalog> loadRailVisualFixture() async {
  final files = Directory('assets/Line_Icon').listSync(recursive: true);
  return GalleryRailLineCatalog.fromJson(
    jsonDecode(File('assets/Line_Icon/icons.json').readAsStringSync())
        as Map<String, dynamic>,
    jsonDecode(
      File('third_party/railmapgen_palette/tu_colors.json').readAsStringSync(),
    ) as Map<String, dynamic>,
    darkAssets: {
      for (final file in files.whereType<File>())
        if (file.path.endsWith('_black.svg')) file.path.replaceAll('\\', '/'),
    },
    fixtureBundle: RailVisualFixtureBundle(),
  );
}
