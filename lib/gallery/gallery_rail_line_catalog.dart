import 'package:flutter/services.dart';

import '../services/downloaded_visual_pack.dart';

class GalleryRailLineCatalog {
  GalleryRailLineCatalog._(
    this._local,
    Map<String, dynamic> palette, [
    this._darkAssets = const {},
    this._downloaded,
    this.fixtureBundle,
  ]) : _cities = _jsonObject(palette['cities']),
       _cuToTu = _jsonObject(palette['cuToTu']),
       _rmgCities = _jsonObject(palette['rmgCities']) {
    for (final code in {..._cities.keys, ..._local.keys}) {
      final name =
          _jsonObject(_local[code])['name'] ??
          _jsonObject(_cities[code])['name'];
      if (name is! String) continue;
      final key = _cityKey(name);
      _names[key] = _names.containsKey(key) ? null : code;
    }
  }

  factory GalleryRailLineCatalog.empty() =>
      GalleryRailLineCatalog._(const {}, const {});

  factory GalleryRailLineCatalog.fromJson(
    Map<String, dynamic> local,
    Map<String, dynamic> palette, {
    Set<String> darkAssets = const {},
    AssetBundle? fixtureBundle,
  }) =>
      GalleryRailLineCatalog._(local, palette, darkAssets, null, fixtureBundle);

  static const _assetDirectory = 'assets/Line_Icon';
  static const _darkSuffix = '_black.svg';
  static final _svgExtension = RegExp(r'\.svg$');
  static final _numberedLine = RegExp(r'^([0-9]{1,3})\s*[号號]\s*[线線]$');
  static final _hexColorPattern = RegExp(r'^#[0-9a-fA-F]{6}$');
  final Map<String, dynamic> _local;
  final Map<String, dynamic> _cities;
  final Map<String, dynamic> _cuToTu;
  final Map<String, dynamic> _rmgCities;
  final Set<String> _darkAssets;
  final DownloadedVisualPack? _downloaded;
  final AssetBundle? fixtureBundle;
  final _names = <String, String?>{};

  static Future<GalleryRailLineCatalog> load() async {
    final downloaded = await loadDownloadedVisualPack();
    return downloaded == null
        ? GalleryRailLineCatalog.empty()
        : GalleryRailLineCatalog.fromDownloaded(downloaded);
  }

  factory GalleryRailLineCatalog.fromDownloaded(
    DownloadedVisualPack downloaded,
  ) => GalleryRailLineCatalog._(
    downloaded.lineCities,
    downloaded.fallbackPalette,
    downloaded.linePaths.map((path) => '$_assetDirectory/$path').toSet(),
    downloaded,
  );

  String? tuCode(String? code, String? name, String? system) {
    final nameKey = name == null ? null : _cityKey(name);
    final byName = _names[nameKey];
    if (code == null) return byName;
    final byCode = system?.toLowerCase() == 'cu' ? _cuToTu[code] : code;
    if (byCode is! String ||
        (!_cities.containsKey(byCode) && !_local.containsKey(byCode))) {
      return byName;
    }
    return byName != null && byName != byCode ? null : byCode;
  }

  String lineKey(String code, String label) {
    final text = label.trim().toUpperCase();
    final numbered = _numberedLine.firstMatch(text);
    if (numbered != null) return '${int.parse(numbered[1]!)}号线';
    final alias = _jsonObject(_jsonObject(_local[code])['aliases'])[text];
    return alias is String ? alias : text;
  }

  ({String path, String? darkPath, double aspectRatio, bool downloaded})? icon(
    String code,
    String line,
  ) {
    final city = _jsonObject(_local[code]);
    var config = _jsonObject(city['icons'])[line];
    var assetCity = code;
    if (_jsonObject(city['sharedIcons'])[line]
        case [final String owner, final String ownerLine] when config == null) {
      config = _jsonObject(_jsonObject(_local[owner])['icons'])[ownerLine];
      assetCity = owner;
    }
    if (config case [final String file, final num width, final num height]
        when width > 0 && height > 0) {
      final path = '$_assetDirectory/$assetCity/$file';
      final darkPath = path.replaceFirst(_svgExtension, _darkSuffix);
      return (
        path: path,
        darkPath: _darkAssets.contains(darkPath) ? darkPath : null,
        aspectRatio: width / height,
        downloaded: _downloaded != null,
      );
    }
    return null;
  }

  Uint8List? downloadedLineSvg(String path) =>
      _downloaded?.lineSvg(path.substring(_assetDirectory.length + 1));

  Color? approvedColor(String code, String line) =>
      _color(_jsonObject(_local[code]), line);

  Color? paletteColor(String code, String line) {
    final city = _jsonObject(_cities[code]);
    final selected = _color(city, line);
    if (selected != null) return selected;
    final rmg = city['rmg'];
    return rmg is String ? _rmgLineColor(code, rmg, line) : null;
  }

  Color? _rmgLineColor(String code, String rmgCity, String line) {
    final rows = _jsonObject(_rmgCities[rmgCity])['lines'];
    if (rows is! List) return null;
    final exact = <Map<String, dynamic>>[];
    final aliases = <Map<String, dynamic>>[];
    final label = line.trim().toUpperCase();
    final alias = _baseLineName(label);
    for (final value in rows) {
      final row = _jsonObject(value);
      final names = _jsonObject(row['names']).values
          .whereType<String>()
          .map((name) => name.trim().toUpperCase())
          .toList(growable: false);
      if (names.contains(label)) {
        exact.add(row);
      } else if (names.any(
        (name) => _baseLineName(name) == alias || lineKey(code, name) == label,
      )) {
        aliases.add(row);
      }
    }
    final matches = exact.isNotEmpty ? exact : aliases;
    return matches.length == 1 ? _hexColor(matches.single['colour']) : null;
  }

  static Color? _color(Map<String, dynamic> city, String line) {
    return _hexColor(_jsonObject(city['colors'])[line]);
  }

  static Color? _hexColor(Object? value) =>
      value is String && _hexColorPattern.hasMatch(value)
      ? Color(0xff000000 | int.parse(value.substring(1), radix: 16))
      : null;

  static String _baseLineName(String value) =>
      value.replaceFirst(RegExp(r'\s*[（(][^）)]*[）)]\s*$'), '').trim();

  static String _cityKey(String value) {
    final trimmed = value.trim();
    return trimmed.endsWith('市')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }
}

Map<String, dynamic> _jsonObject(Object? value) =>
    value is Map<String, dynamic> ? value : const {};
