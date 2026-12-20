part of 'downloaded_bus_tu.dart';

const _requiredBusColumns = {
  'city': 'TEXT',
  'tu_city_code': 'TEXT',
  'record_type': 'TEXT',
  'code_system': 'TEXT',
  'field_id': 'TEXT',
  'value_json': 'TEXT',
  'carrier_code': 'INTEGER',
  'entry_index': 'INTEGER',
};

const _nullableBusColumns = {
  'lookup_code': 'TEXT',
  'route_name': 'TEXT',
  'stop_name': 'TEXT',
  'service_name': 'TEXT',
  'operator_name': 'TEXT',
  'area_label': 'TEXT',
  'vehicle_label': 'TEXT',
  'network_label': 'TEXT',
  'lookup_before_ms': 'INTEGER',
};

const _busCatalogTables = {
  'metadata': {'name': 'TEXT', 'value': 'TEXT'},
  'source_fields': {'field_id': 'TEXT'},
  'regions': {
    'tu_city_code': 'TEXT',
    'city_name': 'TEXT',
    'table_name': 'TEXT',
    'entry_count': 'INTEGER',
  },
};

// The published source also supplies compatibility views. App recognition
// never queries them; only the real tables registered in regions are used.
const _compatibilityViews = {
  'bus_entries',
  'reference_entries',
  'bus_classification',
};
const _sqliteStatistics = {'sqlite_stat1', 'sqlite_stat4'};
final _tuCityCode = RegExp(r'^[0-9]{4}$');
final _tuCityTable = RegExp(r'^TU_[0-9]{4}$');

Never _badBusPack(String reason) =>
    throw FormatException('Invalid bus pack: $reason');

void _validateBusPack(File file) {
  _requireStandaloneSqlite(file);
  final db = _openReadOnly(file);
  try {
    // The established source has SQLite user_version 0. The signed transport
    // manifest's schemaVersion is a separate protocol field, currently 1.
    if (db.select('PRAGMA user_version').single.values.single != 0) {
      _badBusPack('schema version');
    }
    final tables = <String>{};
    for (final row in db.select('PRAGMA main.table_list')) {
      final name = row['name'] as String;
      if (name == 'sqlite_schema' && row['type'] == 'table') continue;
      if (row['type'] == 'table' &&
          (_busCatalogTables.containsKey(name) ||
              _tuCityTable.hasMatch(name) ||
              _sqliteStatistics.contains(name))) {
        tables.add(name);
      } else if (row['type'] != 'view' || !_compatibilityViews.contains(name)) {
        _badBusPack('unexpected schema object');
      }
    }
    if (db
        .select("SELECT 1 FROM sqlite_schema WHERE type='trigger'")
        .isNotEmpty) {
      _badBusPack('unexpected trigger');
    }
    final integrity = db.select('PRAGMA integrity_check');
    if (integrity.length != 1 ||
        integrity.single.values.single != 'ok' ||
        db.select('PRAGMA foreign_key_check').isNotEmpty) {
      _badBusPack('database integrity');
    }
    for (final MapEntry(key: table, value: columns)
        in _busCatalogTables.entries) {
      if (!tables.remove(table)) _badBusPack('missing catalog table');
      _requireBusColumns(db, table, columns);
    }
    final language = db.select(
      "SELECT value FROM metadata WHERE name='language'",
    );
    if (language.length != 1 || language.single['value'] != 'zh-CN') {
      _badBusPack('catalog language');
    }

    tables.removeAll(_sqliteStatistics);
    final regions = db.select(
      'SELECT tu_city_code, city_name, table_name, entry_count FROM regions LIMIT ?',
      [tables.length + 1],
    );
    if (regions.isEmpty || regions.length != tables.length) {
      _badBusPack('city directory size');
    }
    var entries = 0;
    for (final row in regions) {
      if (row
          case {
            'tu_city_code': final String code,
            'city_name': final String city,
            'table_name': final String table,
            'entry_count': final int count,
          }
          when code.length == 4 &&
              _tuCityCode.hasMatch(code) &&
              table == 'TU_$code' &&
              city.trim().isNotEmpty &&
              count >= 0 &&
              tables.remove(table)) {
        entries += _validateBusCity(db, table, code, city, count);
      } else {
        _badBusPack('invalid city directory');
      }
    }
    if (tables.isNotEmpty || entries == 0) {
      _badBusPack('unregistered or empty city catalog');
    }
  } finally {
    db.close();
  }
}

void _requireStandaloneSqlite(File file) {
  final handle = file.openSync();
  try {
    final length = handle.lengthSync();
    final header = handle.readSync(100);
    if (header.length != 100 ||
        length > _maxSqliteBytes ||
        latin1.decode(header.sublist(0, 16)) != 'SQLite format 3\u0000' ||
        header[18] != 1 ||
        header[19] != 1) {
      _badBusPack('expected standalone SQLite (non-WAL)');
    }
    final fields = ByteData.sublistView(header);
    final pageSizeField = fields.getUint16(16);
    final pageSize = pageSizeField == 1 ? 65536 : pageSizeField;
    if (pageSize < 512 ||
        pageSize > 65536 ||
        (pageSize & (pageSize - 1)) != 0 ||
        fields.getUint32(28) * pageSize != length) {
      _badBusPack('SQLite page size or file length');
    }
  } finally {
    handle.closeSync();
  }
}

void _requireBusColumns(
  Database db,
  String table,
  Map<String, String> required,
) {
  // Table identifiers are constants or have passed the TU_#### allowlist.
  final columns = {
    for (final row in db.select('PRAGMA table_xinfo("$table")'))
      if (row['hidden'] == 0)
        row['name']: (row['type'] as String).toUpperCase(),
  };
  if (required.entries.any((entry) => columns[entry.key] != entry.value)) {
    _badBusPack('missing or incompatible columns');
  }
}

final _invalidBusRow = [
  'tu_city_code COLLATE BINARY IS NOT ?',
  'city COLLATE BINARY IS NOT ?',
  'NOT json_valid(value_json)',
  for (final MapEntry(key: column, value: type) in _requiredBusColumns.entries)
    "typeof($column) <> '${type.toLowerCase()}'",
  for (final MapEntry(key: column, value: type) in _nullableBusColumns.entries)
    "typeof($column) NOT IN ('null', '${type.toLowerCase()}')",
].join(' OR ');

int _validateBusCity(
  Database db,
  String table,
  String code,
  String city,
  int count,
) {
  _requireBusColumns(db, table, {
    ..._requiredBusColumns,
    ..._nullableBusColumns,
  });
  final stats = db.select(
    'SELECT count(*) AS n, max(CASE WHEN $_invalidBusRow THEN 1 ELSE 0 END) '
    'AS bad FROM "$table"',
    [code, city],
  ).single;
  if (stats['n'] != count || stats['bad'] == 1) {
    _badBusPack('invalid city rows');
  }
  return count;
}
