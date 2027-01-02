part of 'downloaded_visual_pack.dart';

const _columns = {
  'visual_pack': 'id version metadata',
  'visual_pack_file': 'ordinal path encoding sha256',
  'svg_blob': 'sha256 content',
  'svg_asset': 'source path category variant_hint sha256',
  'system_icon': 'city_name source path',
  'palette_city': 'id name details',
  'palette_line': 'city_id id label main_color details',
  'palette_swatch': 'city_id line_id usage theme icon_label ordinal hex',
};

const _operatorColumns = {
  'operator_icon': 'operator_id operator_name sha256',
  'city_operator_mapping': 'city_code operator_id',
  'line_operator_mapping': 'city_code line_code operator_id',
  'line_operator_alias': 'city_code protocol source_line_code line_code',
};

const _operatorPrimaryKeys = {
  'operator_icon': 'operator_id',
  'city_operator_mapping': 'city_code',
  'line_operator_mapping': 'city_code line_code',
  'line_operator_alias': 'city_code protocol source_line_code',
};

const _foreignKeys = {
  'visual_pack_file': {'svg_blob:sha256:sha256'},
  'svg_asset': {'svg_blob:sha256:sha256'},
  'system_icon': {'svg_asset:source:source', 'svg_asset:path:path'},
  'palette_line': {'palette_city:city_id:id'},
  'palette_swatch': {'palette_line:city_id:city_id', 'palette_line:line_id:id'},
  'operator_icon': {'svg_blob:sha256:sha256'},
  'city_operator_mapping': {'operator_icon:operator_id:operator_id'},
  'line_operator_mapping': {'operator_icon:operator_id:operator_id'},
  'line_operator_alias': {
    'line_operator_mapping:city_code:city_code',
    'line_operator_mapping:line_code:line_code',
  },
};

Never _invalid(String field) =>
    throw FormatException('Invalid visual pack: $field');

DownloadedVisualPack _readPack(
  File file,
  int revision,
  String digest,
  int schemaVersion,
) {
  final db = openPackDatabase(file);
  try {
    if (db.select('PRAGMA user_version').single.values.single !=
            schemaVersion ||
        (schemaVersion != 1 && schemaVersion != 2)) {
      _invalid('schema version');
    }
    final columns = schemaVersion == 2
        ? {..._columns, ..._operatorColumns}
        : _columns;
    final schema = db.select(
      'SELECT type, name, tbl_name, sql FROM sqlite_schema',
    );
    final tables = <String>{};
    for (final row in schema) {
      final name = row['name'];
      if (row['type'] == 'table' &&
          columns.containsKey(name) &&
          (row['sql'] as String).toUpperCase().startsWith('CREATE TABLE ')) {
        tables.add(name as String);
      } else if (row['type'] != 'index' ||
          !columns.containsKey(row['tbl_name'])) {
        _invalid('unexpected schema object');
      }
    }
    if (tables.length != columns.length) _invalid('missing tables');
    for (final name in tables) {
      final info = db.select('PRAGMA table_info($name)');
      if (info.map((r) => r['name']).join(' ') != columns[name] ||
          (_operatorColumns.containsKey(name) &&
              info.any((r) => (r['type'] as String).toUpperCase() != 'TEXT'))) {
        _invalid('$name columns');
      }
      if (_operatorPrimaryKeys[name] case final String primaryKey) {
        final keys = info.where((r) => (r['pk'] as int) != 0).toList()
          ..sort((a, b) => (a['pk'] as int).compareTo(b['pk'] as int));
        if (keys.map((r) => r['name']).join(' ') != primaryKey) {
          _invalid('$name primary key');
        }
      }
      final fkRows = db.select('PRAGMA foreign_key_list($name)');
      final fk = _foreignKeys[name] ?? const <String>{};
      if (fkRows.length != fk.length ||
          !fk.containsAll(
            fkRows.map((r) => '${r['table']}:${r['from']}:${r['to']}'),
          ) ||
          (fk.isNotEmpty && fkRows.map((r) => r['id']).toSet().length != 1)) {
        _invalid('$name foreign keys');
      }
    }
    if (!packIntegrityOk(db)) _invalid('database integrity');

    final records = db.select('SELECT id, version, metadata FROM visual_pack');
    if (records.length != 1 ||
        records.single['id'] != 1 ||
        records.single['version'] != 1) {
      _invalid('metadata record');
    }
    final metadata = _json(records.single['metadata']);
    final used = <String>{};
    final blobs = <String, Uint8List>{};
    for (final row in db.select('SELECT sha256, content FROM svg_blob')) {
      final digest = _text(row['sha256']);
      final svg = row['content'];
      if (blobs.containsKey(digest) ||
          svg is! Uint8List ||
          svg.isEmpty ||
          packHash(svg) != digest) {
        _invalid('SVG blob digest');
      }
      final text = utf8.decode(svg);
      if (text.contains('\u0000')) _invalid('SVG encoding');
      blobs[digest] = svg.asUnmodifiableView();
    }
    Uint8List blob(Object? value) {
      final digest = _text(value);
      final data = blobs[digest];
      if (data == null) _invalid('missing SVG blob');
      used.add(digest);
      return data;
    }

    final line = <String, Uint8List>{};
    final ordinals = <int>{};
    for (final row in db.select('SELECT * FROM visual_pack_file')) {
      final path = _text(row['path']);
      final ordinal = row['ordinal'];
      if (row['encoding'] != 'utf8' ||
          ordinal is! int ||
          ordinal < 0 ||
          !ordinals.add(ordinal) ||
          line.containsKey(path)) {
        _invalid('line SVG row');
      }
      line[path] = blob(row['sha256']);
    }
    _validateMetadata(metadata, line.keys.toSet());
    final assets = <String, Uint8List>{};
    for (final row in db.select('SELECT * FROM svg_asset')) {
      final path = _text(row['path']);
      if (row['source'] != 'app' ||
          row['category'] != 'system' ||
          (row['variant_hint'] != null && row['variant_hint'] != 'dark') ||
          !_systemPath.hasMatch(path) ||
          assets.containsKey(path)) {
        _invalid('system SVG asset');
      }
      assets[path] = blob(row['sha256']);
    }
    final mappedAssets = <String>{};
    final system = <String, Uint8List>{};
    for (final row in db.select('SELECT * FROM system_icon')) {
      final city = _text(row['city_name']);
      final path = _text(row['path']);
      final data = assets[path];
      if (row['source'] != 'app' || data == null || system.containsKey(city)) {
        _invalid('system logo mapping');
      }
      system[city] = data;
      mappedAssets.add(path);
    }
    final (:cityIcons, :lineIcons, :aliases) = schemaVersion == 2
        ? _operatorRows(db, blob)
        : (
            cityIcons: const <String, VisualOperatorIcon>{},
            lineIcons: const <(String, String), VisualOperatorIcon>{},
            aliases: const <(String, String, String), VisualOperatorIcon>{},
          );
    if (used.length != blobs.length || mappedAssets.length != assets.length) {
      _invalid('unused SVGs');
    }
    return DownloadedVisualPack._(
      revision,
      schemaVersion,
      digest,
      _frozenMap(metadata),
      line,
      system,
      _paletteRows(db),
      cityIcons,
      lineIcons,
      aliases,
    );
  } finally {
    db.close();
  }
}

final _systemPath = RegExp(r'^metro/metro_logo_[a-z0-9_]+\.svg$');
final _cityCode = RegExp(r'^\d{4}$');
final _fileName = RegExp(r'^[^/\\\x00]+\.svg$');
final _color = RegExp(r'^#[0-9a-fA-F]{6}$');
final _operatorId = RegExp(
  r'^OP-[A-F0-9]{8}-[A-F0-9]{4}-4[A-F0-9]{3}-[89AB][A-F0-9]{3}-[A-F0-9]{12}$',
);
final _lineCode = RegExp(r'^[A-Z0-9]{1,32}$');
final _zeroLineCode = RegExp(r'^0+$');

String _operatorCity(Object? value) {
  final city = _text(value);
  if (!_cityCode.hasMatch(city)) _invalid('operator city code');
  return city;
}

String _operatorLine(Object? value) {
  final line = _text(value);
  if (!_lineCode.hasMatch(line) || _zeroLineCode.hasMatch(line)) {
    _invalid('operator line code');
  }
  return line;
}

({
  Map<String, VisualOperatorIcon> cityIcons,
  Map<(String, String), VisualOperatorIcon> lineIcons,
  Map<(String, String, String), VisualOperatorIcon> aliases,
})
_operatorRows(Database db, Uint8List Function(Object?) blob) {
  final operators = <String, VisualOperatorIcon>{};
  for (final row in db.select('SELECT * FROM operator_icon')) {
    final id = _text(row['operator_id']);
    final name = _text(row['operator_name']);
    if (!_operatorId.hasMatch(id) ||
        name.trim().isEmpty ||
        operators.containsKey(id)) {
      _invalid('operator identity');
    }
    operators[id] = VisualOperatorIcon._(id, name, blob(row['sha256']));
  }
  VisualOperatorIcon icon(Object? value) =>
      operators[_text(value)] ?? _invalid('unknown operator');

  final cityIcons = <String, VisualOperatorIcon>{};
  for (final row in db.select('SELECT * FROM city_operator_mapping')) {
    final city = _operatorCity(row['city_code']);
    if (cityIcons.containsKey(city)) _invalid('duplicate operator city');
    cityIcons[city] = icon(row['operator_id']);
  }
  final lineIcons = <(String, String), VisualOperatorIcon>{};
  for (final row in db.select('SELECT * FROM line_operator_mapping')) {
    final key = (
      _operatorCity(row['city_code']),
      _operatorLine(row['line_code']),
    );
    if (lineIcons.containsKey(key)) _invalid('duplicate operator line');
    lineIcons[key] = icon(row['operator_id']);
  }
  final aliases = <(String, String, String), VisualOperatorIcon>{};
  for (final row in db.select('SELECT * FROM line_operator_alias')) {
    final city = _operatorCity(row['city_code']);
    final protocol = _text(row['protocol']);
    if (protocol != 'TU' && protocol != 'CU') {
      _invalid('operator line protocol');
    }
    final key = (city, protocol, _operatorLine(row['source_line_code']));
    final icon = lineIcons[(city, _operatorLine(row['line_code']))];
    if (aliases.containsKey(key) || icon == null) {
      _invalid('operator line alias');
    }
    aliases[key] = icon;
  }
  return (cityIcons: cityIcons, lineIcons: lineIcons, aliases: aliases);
}

Map<String, dynamic> _object(Object? value) =>
    value is Map<String, dynamic> ? value : _invalid('JSON object');
Map<String, dynamic> _json(Object? value) => _object(jsonDecode(_text(value)));
String _text(Object? value) =>
    value is String && !value.contains('\u0000') ? value : _invalid('text');
String _hex(Object? value) => value is String && _color.hasMatch(value)
    ? value
    : _invalid('palette color');

Map<String, dynamic> _frozenMap(Map<String, dynamic> data) =>
    Map.unmodifiable(data.map((k, v) => MapEntry(k, _freeze(v))));
Object? _freeze(Object? value) => switch (value) {
  Map<String, dynamic> map => _frozenMap(map),
  List list => List.unmodifiable(list.map(_freeze)),
  _ => value,
};

void _mapValues(Object? value, void Function(Object?) validate) {
  for (final v in _object(value).values) {
    validate(v);
  }
}

void _validateMetadata(Map<String, dynamic> metadata, Set<String> paths) {
  if (metadata['format'] != 1) _invalid('metadata version');
  final cities = _object(metadata['cities']);
  final referenced = <String>{};
  for (final MapEntry(key: code, value: value) in cities.entries) {
    if (!_cityCode.hasMatch(code)) _invalid('line city code');
    final city = _object(value);
    _text(city['name']);
    _mapValues(city['aliases'] ?? const <String, dynamic>{}, _text);
    _mapValues(city['colors'] ?? const <String, dynamic>{}, _hex);
    _mapValues(city['icons'] ?? const <String, dynamic>{}, (icon) {
      if (icon case [final String file, final num width, final num height]
          when _fileName.hasMatch(file) &&
              width.isFinite &&
              height.isFinite &&
              width > 0 &&
              height > 0 &&
              (width / height).isFinite &&
              width / height > 0) {
        final path = '$code/$file';
        if (!paths.contains(path)) _invalid('missing line SVG');
        referenced.add(path);
        final dark = '${path.substring(0, path.length - 4)}_black.svg';
        if (paths.contains(dark)) referenced.add(dark);
      } else {
        _invalid('line icon metadata');
      }
    });
    _mapValues(city['sharedIcons'] ?? const <String, dynamic>{}, (ref) {
      if (ref case [final String owner, final String line]
          when cities[owner] is Map<String, dynamic> &&
              (cities[owner]['icons'] as Object?) is Map<String, dynamic> &&
              (cities[owner]['icons'] as Map<String, dynamic>).containsKey(
                line,
              )) {
        return;
      }
      _invalid('shared icon reference');
    });
  }
  if (referenced.length != paths.length) _invalid('unmapped line SVG');
  final palette = _object(metadata['palette']);
  final rmg = _object(palette['rmgCities']);
  _mapValues(palette['cities'], (value) {
    final city = _object(value);
    _text(city['name']);
    _mapValues(city['colors'], _hex);
    if (city.containsKey('rmg')) {
      final id = _text(city['rmg']);
      if (id.isNotEmpty && !rmg.containsKey(id)) _invalid('missing RMG city');
    }
  });
  _mapValues(palette['cuToTu'], _text);
  _mapValues(rmg, (value) {
    final lines = _object(value)['lines'];
    if (lines is! List) _invalid('RMG lines');
    for (final row in lines) {
      final line = _object(row);
      _mapValues(line['names'], _text);
      _hex(line['colour']);
    }
  });
  for (final key in ['attribution', 'paletteLicense']) {
    if (metadata.containsKey(key)) _text(metadata[key]);
  }
}

typedef _SwatchKey = ({
  String usage,
  String theme,
  String iconLabel,
  int ordinal,
});

Map<(String, String), VisualPaletteOverride> _paletteRows(Database db) {
  final cities = <String>{};
  for (final row in db.select('SELECT * FROM palette_city')) {
    if (!cities.add(_text(row['id']))) _invalid('duplicate palette city');
    _text(row['name']);
    _validateDetails(row['details'], ['tuCodes', 'cuCodes']);
  }
  final lines = <(String, String), String>{};
  for (final row in db.select('SELECT * FROM palette_line')) {
    final key = (_text(row['city_id']), _text(row['id']));
    if (!cities.contains(key.$1) || lines.containsKey(key)) {
      _invalid('palette line identity');
    }
    _text(row['label']);
    _validateDetails(row['details'], ['aliases']);
    lines[key] = _hex(row['main_color']);
  }
  final swatches = <(String, String), Map<_SwatchKey, String>>{};
  for (final row in db.select(
    'SELECT * FROM palette_swatch ORDER BY ordinal',
  )) {
    final parent = (_text(row['city_id']), _text(row['line_id']));
    final usage = _text(row['usage']);
    final theme = _text(row['theme']);
    final label = _text(row['icon_label']);
    final ordinal = row['ordinal'];
    if (!lines.containsKey(parent) ||
        ordinal is! int ||
        ordinal < 0 ||
        !((usage == 'badge' &&
                (theme == 'light' || theme == 'dark') &&
                label.isEmpty &&
                ordinal == 0) ||
            (usage == 'icon' && (theme == 'regular' || theme == 'dark')))) {
      _invalid('palette swatch');
    }
    final colors = swatches.putIfAbsent(parent, () => {});
    final key = (
      usage: usage,
      theme: theme,
      iconLabel: label,
      ordinal: ordinal,
    );
    if (colors.containsKey(key)) _invalid('duplicate palette swatch');
    colors[key] = _hex(row['hex']);
  }
  return lines.map(
    (k, v) => MapEntry(
      k,
      VisualPaletteOverride._(v, Map.unmodifiable(swatches[k] ?? const {})),
    ),
  );
}

void _validateDetails(Object? value, List<String> arrays) {
  final data = _json(value);
  if (data.containsKey('names')) _mapValues(data['names'], _text);
  for (final key in arrays) {
    if (!data.containsKey(key)) continue;
    final list = data[key];
    if (list is! List) _invalid('palette $key');
    for (final item in list) {
      _text(item);
    }
  }
}
