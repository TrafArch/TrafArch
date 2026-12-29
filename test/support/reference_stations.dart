import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';

/// City tables without provenance columns exercise the old repository format.
void createTestRegions(Database db) => db.execute('''
CREATE TABLE regions(
  region_id INTEGER PRIMARY KEY,
  region_code TEXT NOT NULL,
  region_name TEXT NOT NULL,
  province TEXT,
  table_name TEXT NOT NULL,
  code_source TEXT
)''');

void createTestStations(Database db, String table) => db.execute('''
CREATE TABLE "$table"(
  station_id INTEGER PRIMARY KEY,
  transport_type TEXT,
  line_name TEXT,
  station_name TEXT,
  system_name TEXT,
  source_field TEXT,
  source_key TEXT,
  source_region_code TEXT,
  source_region_name TEXT,
  raw_value_json TEXT,
  confidence TEXT
)''');

/// A dated display name with wildcard line and station selectors.
List<List<Object>> previousStation(String cutoff, String label) => [
  [
    {r'$date_literal': cutoff},
    '*',
    '*',
    label,
  ],
];

StationCodeTable stationIndex(
  String file,
  String city,
  String key, {
  required String line,
  required String station,
  String kind = 'metro',
  String source = 'M0.i0.a',
}) => StationCodeTable.fromDatasets([
  StationDataset(
    file: file,
    cityCode: city,
    kind: kind,
    codes: {
      key: StationCodeEntry(
        code: key,
        sourceKey: key,
        sourceField: source,
        line: line,
        station: station,
      ),
    },
  ),
]);
