/// Read-only access to the standalone Trip Reader simplified-Chinese bus data.
///
/// ```dart
/// final database = BusTuDatabase.open(verifiedDownloadPath);
/// try {
///   final result = database.lookupTuRecord(record,
///     carrier: 1, amountCents: -200, date: eventTime);
///   print(result?.display);
/// } finally {
///   database.close();
/// }
/// ```
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../../domain/tunion_bus_caller.dart';
import 'bus_route_rules.dart';
import 'bus_tu_classification.dart';

export 'bus_route_rules.dart' show decodeBusRoute;
export 'bus_tu_classification.dart' show classifyTuBusRecord;

part 'bus_lookup_exclusions.dart';

/// The original service, line, and station values, including empty strings.
typedef BusTriplet = ({String service, String line, String station});

/// A single row of the bus reference catalog and its original source value.
final class BusReferenceEntry {
  final String key;
  final String sourceField;
  final int entryIndex;
  final String cityCode;
  final String codeSystem;
  final int carrier;
  final String recordType;
  final String? routeName;
  final String? stopName;
  final String? serviceName;
  final String? operatorName;
  final String? areaLabel;
  final String? vehicleLabel;
  final String? networkLabel;
  final String valueJson;
  final BusTriplet? triplet;

  BusReferenceEntry._(Row row)
    : key = row['lookup_code'] as String,
      sourceField = row['field_id'] as String,
      entryIndex = row['entry_index'] as int,
      cityCode = row['tu_city_code'] as String,
      codeSystem = row['code_system'] as String,
      carrier = row['carrier_code'] as int,
      recordType = row['record_type'] as String,
      routeName = row['route_name'] as String?,
      stopName = row['stop_name'] as String?,
      serviceName = row['service_name'] as String?,
      operatorName = row['operator_name'] as String?,
      areaLabel = row['area_label'] as String?,
      vehicleLabel = row['vehicle_label'] as String?,
      networkLabel = row['network_label'] as String?,
      valueJson = row['value_json'] as String,
      triplet = _triplet(row['value_json'] as String);

  static BusTriplet? _triplet(String json) => switch (jsonDecode(json)) {
    [String service, String line, String station] => (
      service: service,
      line: line,
      station: station,
    ),
    _ => null,
  };
}

/// A positive reference match or a derived bus route. A reference placeholder
/// is a match with no caption. A lookup miss or a known non-bus match is null.
final class BusLookupResult {
  final BusReferenceEntry? staticEntry;

  /// Shenzhen historical terminal row, when its route won the original check.
  final BusReferenceEntry? historicalEntry;

  /// Selected route text, including the formula when it wins. For static rows
  /// this uses the route column, which distinguishes routes from operators.
  final String? routeName;

  /// Main reference caption. Static station and service values follow the
  /// original main-label order. Caller-provided carrier captions are separate.
  final String? display;

  /// Original second display label, including an operator or vehicle label.
  final String? secondaryDisplay;

  /// Beijing's formula-only stop ordinal when the caller enables it.
  final int? numberedStop;

  const BusLookupResult._({
    this.staticEntry,
    this.historicalEntry,
    this.routeName,
    this.display,
    this.secondaryDisplay,
    this.numberedStop,
  });

  factory BusLookupResult._fromEntry(BusReferenceEntry entry) =>
      BusLookupResult._(
        staticEntry: entry,
        routeName: entry.routeName,
        display:
            _nonEmpty(entry.triplet?.station) ??
            _nonEmpty(entry.triplet?.service),
        secondaryDisplay: _nonEmpty(entry.triplet?.line),
      );
}

typedef _PrefixMatch = ({BusReferenceEntry? entry, bool excluded});

/// An independently opened SQLite catalog for bus lookup routines.
/// Use [close] when the file is no longer needed. Paths are native file paths.
final class BusTuDatabase {
  final Database _database;
  late final Set<String> _cities = {
    for (final row in _database.select(
      'SELECT tu_city_code, table_name FROM regions',
    ))
      if (row['tu_city_code'] case final String city)
        if (_cityPattern.hasMatch(city) && row['table_name'] == 'TU_$city')
          city,
  };

  BusTuDatabase._(this._database);

  /// Opens an existing catalog in SQLite read-only mode.
  factory BusTuDatabase.open(String path) =>
      BusTuDatabase._(sqlite3.open(path, mode: OpenMode.readOnly));

  /// Takes ownership of an already opened read-only connection.
  factory BusTuDatabase.fromReadOnlyDatabase(Database database) =>
      BusTuDatabase._(database);

  void close() => _database.close();

  /// Looks up one TU 0x1E record. Byte offsets are zero-based. The terminal
  /// spans [1, 9), the POS field [10, 16), and the raw city pairs [32, 34) and
  /// [36, 38). Supply [cityCode] if the transaction parser corrected its city.
  ///
  /// [classification] overrides the generic classifier when supplied. Pass
  /// the independently determined final [carrier], which can differ from the
  /// generic classification. [amountCents] is signed, with consumption recorded
  /// as negative. Pass the transaction's actual instant in [date].
  BusLookupResult? lookupTuRecord(
    List<int> record, {
    int? classification,
    required int carrier,
    required int amountCents,
    required DateTime date,
    int? cityCode,
    int language = 1,
    bool showBusNo = true,
    bool showBeijingBusStop = false,
    int? uiLanguage,
  }) {
    if (record.length < 48 || record.any((byte) => byte < 0 || byte > 255)) {
      return null;
    }
    final areaCode =
        _packedDecimal(record[32]) * 100 + _packedDecimal(record[33]);
    final acceptingCity = cityCode ?? areaCode;
    final genericClassification =
        classification ??
        classifyTuBusRecord(
          cityCode: acceptingCity,
          raw: record,
          amountCents: amountCents,
        );
    if (genericClassification == null) return null;
    return lookupTu(
      cityCode: acceptingCity,
      txLine: _hex(record, 10, 16),
      txTuPos: _hex(record, 1, 9),
      areaCode: areaCode,
      secondaryAreaCode:
          _packedDecimal(record[36]) * 100 + _packedDecimal(record[37]),
      amountCents: amountCents,
      date: date,
      classification: genericClassification,
      carrier: carrier,
      language: language,
      showBusNo: showBusNo,
      showBeijingBusStop: showBeijingBusStop,
      uiLanguage: uiLanguage,
    );
  }

  /// Looks up the original TU terminal and six-byte [txLine] POS field.
  /// [classification] is the generic transaction classifier and [carrier]
  /// is the transaction's final carrier. They use original carrier numbers
  /// (bus 1, BRT 13, unknown 99). Static labels come from the zh-CN catalog.
  /// [language] selects the language of formula labels. Downloaded aliases
  /// are zh-CN only. The generic city `-2` is available when a caller has
  /// explicitly assigned that source code.
  /// [showBeijingBusStop] enables the optional stop ordinal after successful
  /// Beijing route decoding. [uiLanguage] controls the ordinal label and
  /// defaults to [language].
  BusLookupResult? lookupTu({
    required int cityCode,
    required String txLine,
    required String txTuPos,
    required int areaCode,
    required int secondaryAreaCode,
    required int amountCents,
    required DateTime date,
    required int classification,
    required int carrier,
    int language = 1,
    bool showBusNo = true,
    bool showBeijingBusStop = false,
    int? uiLanguage,
  }) {
    final city = cityCode == -2 ? '00-2' : _tuCity(cityCode);
    final terminal = txTuPos.toUpperCase();
    final line = txLine.toUpperCase();
    if (city == null || terminal.length != 16 || !_hexKey.hasMatch(terminal)) {
      return null;
    }

    final terminalKey = '$city$terminal';
    if (_excludedSourceKeys['M0.S.a']!.contains(terminalKey)) return null;
    final exact = _find('M0.S.a', [terminalKey], city: city);
    if (exact != null) return BusLookupResult._fromEntry(exact);
    if (line.length != 12 || !_hexKey.hasMatch(line)) return null;

    String? formula({int? areaOverride}) => decodeBusRoute(
      cityCode: cityCode,
      txLine: line,
      areaCode: areaOverride ?? areaCode,
      secondaryAreaCode: areaOverride ?? secondaryAreaCode,
      amountCents: amountCents,
      date: date,
      language: language,
      shanghaiRouteName: (code, language) =>
          language == 1 ? _shanghaiAlias('$code') : null,
    );

    if (cityCode == 5840 && terminal.startsWith('00000002')) {
      final match = _prefix('M0.y.b', '5180${terminal.substring(8)}');
      if (match.excluded) return null;
      final entry = match.entry;
      if (entry?.triplet?.station.isNotEmpty == true ||
          !showBusNo ||
          carrier != 1) {
        return _static(entry);
      }
      final current = formula(areaOverride: 5840);
      final historical = _shenzhenHistory(terminal, date, routeNumber: current);
      final oldLabel = historical?.routeName;
      if (oldLabel != null) {
        return _derived(oldLabel, staticEntry: entry, historical: historical);
      }
      return current == null
          ? _static(entry)
          : _derived(current, staticEntry: entry);
    }

    if (cityCode == 6510 && carrier == 13) {
      return _static(_find('M0.b.a', [terminal.substring(4)], city: city));
    }

    if (classification == 2 || classification == 4) {
      if (_matchesRail(cityCode, city, terminal, line)) return null;
    } else {
      final match = _prefix('M0.S.c', '$city$line', city: city);
      if (match.excluded) return null;
      if (match.entry case final entry?) {
        return BusLookupResult._fromEntry(entry);
      }
    }
    if (!showBusNo ||
        (carrier != 1 && (classification != 1 || carrier == 13))) {
      return null;
    }
    final route = formula();
    if (route == null) return null;
    if (cityCode == 1000 &&
        showBeijingBusStop &&
        line.substring(4, 6) == '00') {
      final stop = int.parse(line.substring(6, 8), radix: 16);
      final label = switch (uiLanguage ?? language) {
        2 => '站點$stop',
        3 => 'Stop $stop',
        4 => '停留所$stop',
        _ => '站点$stop',
      };
      return _derived(route, secondaryDisplay: label, numberedStop: stop);
    }
    return _derived(route);
  }

  /// Looks up a six-byte City Union terminal in its original namespace.
  /// [tuCityCode] is the transaction's optional TU city, while
  /// [issuingTuCityCode] describes the card and affects native CU key formation.
  /// [shenzhenCard] also enables that card's native 5180 key when its issuer is
  /// absent. [cuCityCode] controls the separately dated Shenzhen terminal rule.
  BusLookupResult? lookupCu({
    required int cuCityCode,
    required String txCuPos,
    required int carrier,
    required DateTime date,
    int? tuCityCode,
    int? issuingTuCityCode,
    bool shenzhenCard = false,
    bool showBusNo = true,
  }) {
    final terminal = txCuPos.toUpperCase();
    if (terminal.length != 12 || !_hexKey.hasMatch(terminal)) return null;
    final city = tuCityCode == null || tuCityCode == 0
        ? null
        : _tuCity(tuCityCode);
    if (tuCityCode != null && tuCityCode != 0 && city == null) return null;

    final key = city != null
        ? '$city$terminal'
        : switch (issuingTuCityCode) {
            _ when shenzhenCard || issuingTuCityCode == 5840 =>
              '5180${terminal.substring(4)}',
            1000 => '1000$terminal',
            3050 => '2150$terminal',
            6510 => '6100$terminal',
            _ => terminal,
          };

    if (tuCityCode == 6510 ||
        (city == null && cuCityCode == 6100 && carrier == 13)) {
      return _static(_find('M0.b.a', [key.substring(4)], city: '6510'));
    }
    final match = city == null
        ? _prefix('M0.y.b', key)
        : _prefix('M0.S.b', key);
    if (match.excluded) return null;
    final entry = match.entry;
    if (cuCityCode != 5180 ||
        carrier != 1 ||
        !showBusNo ||
        entry?.triplet?.station.isNotEmpty == true) {
      return _static(entry);
    }
    final historical = _shenzhenHistory(terminal, date);
    final route = historical?.routeName;
    return route == null
        ? _static(entry)
        : _derived(route, staticEntry: entry, historical: historical);
  }

  /// Looks up a local LNT/Yang Cheng Tong bus terminal in M0.y.a only.
  BusLookupResult? lookupLnt({required String txCuPos}) {
    final key = txCuPos.toUpperCase();
    if (key.length != 12 || !_hexKey.hasMatch(key)) return null;
    return _static(_prefix('M0.y.a', key, city: '5810').entry);
  }

  String? _shanghaiAlias(String key) =>
      _find('M0.I.a', [key], city: '2900')?.routeName;

  // Rail labels are outside this catalog, but an original rail lookup hit
  // still prevents the generic carrier-1 route fallback.
  static bool _matchesRail(
    int cityCode,
    String city,
    String terminal,
    String line,
  ) {
    final special = switch (cityCode) {
      3910 || 7010 => '$city${line.substring(2, 4)}${line.substring(6, 8)}',
      4520 when terminal.startsWith('45200000') =>
        '$city${terminal.substring(8, 12)}',
      3320 when !line.startsWith('00') =>
        '${city}00${line.substring(0, 2)}00${line.substring(2, 4)}',
      6510 => '$city${line.substring(4, 8)}',
      _ => null,
    };
    if ((special != null && _hasRailPrefix(special)) ||
        _hasRailPrefix('$city$line')) {
      return true;
    }
    if (cityCode != 7910 ||
        !terminal.startsWith('79100000') ||
        terminal.substring(8, 10) == '00') {
      return false;
    }
    final number = int.tryParse(terminal.substring(10, 12));
    return number != null &&
        _hasRailPrefix(
          '${city}00${terminal.substring(8, 10)}${number.toRadixString(16).toUpperCase().padLeft(4, '0')}',
        );
  }

  static bool _hasRailPrefix(String key) => TunionBusCaller.hasRailPrefix(key);

  /// Look up just the missing name. An existing formula or operator hit may
  /// request a name, but must never acquire a different station or service.
  String? lookupRouteName(
    String city,
    String key,
    DateTime date, {
    String? routeNumber,
  }) {
    if (city == '2900') return _shanghaiAlias(key);
    if (city == '5840' && key.length == 16 && key.startsWith('00000002')) {
      return _shenzhenHistory(key, date, routeNumber: routeNumber)?.routeName;
    }
    return null;
  }

  BusReferenceEntry? _shenzhenHistory(
    String terminal,
    DateTime date, {
    String? routeNumber,
  }) {
    final key = terminal.substring(terminal.length - 8);
    final field = switch (key) {
      _ when key.startsWith('20') => 'M0.J.a',
      _ when key.startsWith('24') => 'M0.K.a',
      _ when key.startsWith('3101') => 'M0.L.a',
      _ => 'M0.M.a',
    };
    final entry = _find(field, [key], city: '5840', date: date);
    if (entry == null || routeNumber == null) return entry;
    // A terminal can be reassigned. Route 2 is compatible with M2 or M02,
    // but a digit inside M12 or M20 is not evidence for that route.
    final numbers = _routeDigits.allMatches(entry.routeName ?? '');
    return numbers.any((match) => match[1] == routeNumber) ? entry : null;
  }

  _PrefixMatch _prefix(String field, String key, {String? city}) {
    final keys = <String>[];
    final excluded = _excludedSourceKeys[field];
    var masked = false;
    for (var length = key.length; length >= 5; length--) {
      final prefix = key.substring(0, length);
      if (excluded?.contains(prefix) == true) {
        masked = true;
        break;
      }
      keys.add(prefix);
    }
    final entry = _find(field, keys, city: city);
    return (entry: entry, excluded: masked && entry == null);
  }

  BusReferenceEntry? _find(
    String field,
    List<String> keys, {
    String? city,
    DateTime? date,
  }) {
    if (keys.isEmpty) return null;
    if (city != null && !_cities.contains(city)) return null;
    final table = city == null ? 'bus_entries' : 'TU_$city';
    final placeholders = List.filled(keys.length, '?').join(',');
    final rows = _database.select(
      '''
      SELECT * FROM $table
      WHERE field_id = ? AND lookup_code IN ($placeholders)
      ${date == null ? '' : 'AND ? < lookup_before_ms'}
      ORDER BY length(lookup_code) DESC, entry_index
      LIMIT 1
    ''',
      [field, ...keys, if (date != null) date.millisecondsSinceEpoch],
    );
    return rows.isEmpty ? null : BusReferenceEntry._(rows.single);
  }
}

final _hexKey = RegExp(r'^[0-9A-F]+$');
final _routeDigits = RegExp(r'0*([0-9]+)');
final _cityPattern = RegExp(r'^[0-9]{4}$');

String? _nonEmpty(String? value) => value == '' ? null : value;

String? _tuCity(int code) =>
    code > 0 && code <= 9999 ? code.toString().padLeft(4, '0') : null;

int _packedDecimal(int byte) => byte - (byte ~/ 16) * 6;

String _hex(List<int> bytes, int start, int end) => [
  for (var index = start; index < end; index++)
    bytes[index].toRadixString(16).padLeft(2, '0'),
].join().toUpperCase();

BusLookupResult? _static(BusReferenceEntry? entry) =>
    entry == null ? null : BusLookupResult._fromEntry(entry);

BusLookupResult _derived(
  String route, {
  BusReferenceEntry? staticEntry,
  BusReferenceEntry? historical,
  String? secondaryDisplay,
  int? numberedStop,
}) => BusLookupResult._(
  staticEntry: staticEntry,
  historicalEntry: historical,
  routeName: route,
  display: route,
  secondaryDisplay: secondaryDisplay ?? _nonEmpty(staticEntry?.triplet?.line),
  numberedStop: numberedStop,
);
