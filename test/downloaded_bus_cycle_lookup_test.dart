import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_application_display.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_bus_location.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/downloaded_bus_cycle_lookup.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_record_context.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';
import 'package:transit_card_analyzer/services/downloaded_bus_tu.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';

import 'support/online_reference_fixture.dart';
import 'support/tu_scenario.dart';

void main() {
  final brt = _cycle(city: '1000', field: '0443000A000100');
  final brtRouteOnly = _cycle(city: '1000', field: '04430000000100');
  final beijingOrdinal = _cycle(city: '1000', field: '002A000A000100');
  late int unexpectedOpens;
  setUp(() => unexpectedOpens = 0);
  tearDown(() => expect(unexpectedOpens, 0));
  Future<OpenedBusTuPack?> unexpectedOpen() async {
    unexpectedOpens++;
    return null;
  }

  test(
    'Beijing BRT lookup fills a real miss and freezes only this read',
    () async {
      final reference = _reference();
      var opens = 0;
      final supplement = (await supplementBusCycles(
        knowledge: reference,
        records: [brt, brtRouteOnly],
        open: () {
          opens++;
          return _openCatalog();
        },
      ))!;
      final result = supplement.locations;
      expect(opens, 1);
      expect(supplement.identity, (revision: 21, sha256: _fixtureHash));
      expect(result[brt.trip!]!.lineLabel, '测试快线');
      expect(result[brt.trip!]!.stationLabel, '测试站');
      expect(result[brt.trip!]!.match.entry!.sourceKey, '10000443000A');
      expect(result[brt.trip!]!.match.entry!.sourceField, 'M0.S.c');
      expect(result[brtRouteOnly.trip!]!.lineLabel, '测试快线');
      expect(result[brtRouteOnly.trip!]!.stationLabel, isNull);

      final record = brt.trip!;
      final outcome = TransitReadOutcome(
        ParsedCard(
          parserId: CardParserIds.tunion,
          parserName: 'TU regression',
          info: const TUnionCardInfo(
            cityCode: '5840',
            applicationSerial: '31045840123456789012',
          ),
          selectedAidHex: 'A000000632010105',
          transactions: [
            TUnionTransaction(
              sequence: 1,
              overdraftLimitFen: 0,
              amountFen: record.amountFen,
              rawType: 9,
              terminalId: record.terminalId.substring(4),
              time: record.time,
            ),
          ],
          transitProcessRecords: [brt],
        ),
      );
      final live = ScanPresentation(
        outcome,
        reference,
        busSupplements: result,
        busSupplementIdentity: supplement.identity,
      );
      expect(live.analysis!.trips.single.stationLabel, '测试站');
      expect(live.analysis!.trips.single.resolvedBusLineLabel, '测试快线');
      expect(record.lineStationCode, '0443000A000100');
      expect(record.cityCode, '1000');
      expect(captureProcessDisplay(reference, record), isEmpty);
      expect(
        captureProcessDisplay(reference, record, busSupplement: result[record]),
        {'line': '测试快线', 'station': '测试站'},
      );
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final archive = ArchiveController(
        CardRepository(database),
        const MethodChannelLogExporter(),
        (_) {},
      );
      addTearDown(archive.dispose);
      archive.stage(live, 'fresh', record.time, const []);
      final snapshot = CardSessionSnapshot.decode(
        archive.pending!.sessionDataJson!,
      );
      expect(
        snapshot!.recordProvenance['referencePackages'],
        containsPair('BUS_TU', {
          'contentVersion': _fixtureHash,
          'sequence': 21,
          'sha256': _fixtureHash,
        }),
      );
      expect(snapshot.recordProvenance['cycle[0]']['capturedDisplay'], {
        'line': '测试快线',
        'station': '测试站',
      });
    },
  );

  test(
    'downloaded names respect time, carrier, city and formula evidence',
    () async {
      TUnionProcessRecord shenzhen(
        String field, {
        String time = '20240101120000',
      }) => _cycle(
        city: '5840',
        terminal: '0000000224ABCDEF',
        field: field,
        civilTime: time,
      );
      final old = shenzhen('00150000000000');
      final unrelated = shenzhen('00200000000000');
      final after = shenzhen('00150000000000', time: '20260101120000');
      final shanghai = _cycle(city: '2900', field: '31140000000000');
      final reference = _reference();
      expect(_existing(reference, old).lineLabel, '2');
      expect(_existing(reference, after).lineLabel, '2');
      expect(_existing(reference, beijingOrdinal).lineLabel, '42');
      expect(_existing(reference, beijingOrdinal).stationLabel, '第10站');
      expect(
        await supplementBusCycles(
          knowledge: reference,
          records: [after, beijingOrdinal],
          open: unexpectedOpen,
        ),
        isNull,
      );
      final supplement = (await supplementBusCycles(
        knowledge: reference,
        records: [old, unrelated, after, shanghai],
        open: _openCatalog,
      ))!;
      final results = supplement.locations;
      expect(results[unrelated.trip!], isNull);
      expect(results[after.trip!], isNull);
      expect(
        captureProcessDisplay(
          reference,
          old.trip!,
          busSupplement: results[old.trip!],
        ),
        {'line': '测试2路'},
      );
      expect(
        captureProcessDisplay(
          reference,
          shanghai.trip!,
          busSupplement: results[shanghai.trip!],
        ),
        {'line': '示例支线'},
      );
    },
  );

  test('深圳同一终端的历史 M12 路不能覆盖卡内 1 路或 2 路', () async {
    TUnionProcessRecord record(String head) => _cycle(
      city: '5840',
      terminal: '0000000224ABCD12',
      field: '${head}0000000000',
      civilTime: '20240101120000',
    );
    final reference = _reference();
    final one = record('000B');
    final two = record('0015');
    final twelve = record('0079');
    final supplement = await supplementBusCycles(
      knowledge: reference,
      records: [one, two, twelve],
      open: _openCatalog,
    );
    final locations = supplement!.locations;
    expect(locations.keys, [twelve.trip!]);
    for (final (process, line) in [(one, '1'), (two, '2'), (twelve, 'M12路')]) {
      final trip = process.trip!;
      expect(
        captureProcessDisplay(reference, trip, busSupplement: locations[trip]),
        {'line': line},
      );
    }
    expect(
      await supplementBusCycles(
        knowledge: reference,
        records: [one, two],
        open: _openCatalog,
      ),
      isNull,
    );
  });

  test(
    'TU names take priority and a bus route cannot replace a station',
    () async {
      final db = tuScenario((data) {
        data.add('2900', '3114', 'M0.I.a', '', '站点库别名', kind: 'bus');
        data.add(
          '5840',
          '518024',
          'M0.y.b',
          '测试运营商',
          '',
          kind: 'bus',
          owner: '5180',
        );
      });
      addTearDown(db.close);
      final stations = StationCodeTable.empty.withLive(
        TuRegionLiveSource(TuStationRepository(db)),
      );
      final reference = _reference(stations);
      final alias = _cycle(city: '2900', field: '31140000000000');
      expect(_existing(reference, alias).lineLabel, '站点库别名');
      expect(
        await supplementBusCycles(
          knowledge: reference,
          records: [alias],
          open: unexpectedOpen,
        ),
        isNull,
      );
      final old = _cycle(
        city: '5840',
        terminal: '0000000224ABCDEF',
        field: '00000000000000',
        civilTime: '20240101120000',
      );
      final current = _existing(reference, old);
      expect(current.pendingRoute?.formula, isNull);
      expect(current.lineLabel, '测试运营商');
      final result = await supplementBusCycles(
        knowledge: reference,
        records: [old],
        open: _openCatalog,
      );
      final applied = current.withSupplement(result!.locations[old.trip!]);
      expect(applied.lineLabel, '测试2路');
      expect(applied.match, same(current.match));
      expect(applied.stationLabel, isNull);
      final other = current.withSupplement(
        const TunionBusLocation(lineLabel: '补充线路', stationLabel: '无关的站名'),
      );
      expect(other.stationLabel, isNull);
      expect(other.match, same(current.match));
    },
  );

  test(
    'blank Shenzhen operator and covered placeholder do not name a stop',
    () async {
      final operator = _cycle(
        city: '5840',
        terminal: '0000000224000002',
        field: '00000000000000',
        civilTime: '20260101120000',
      );
      final placeholder = _cycle(city: '2900', field: '260FFFFFFFFF00');
      final service = _cycle(city: '6900', field: '04440000000000');
      expect(_existing(_reference(), service).isExplicitMiss, isTrue);
      final supplement = await supplementBusCycles(
        knowledge: _reference(),
        records: [operator, placeholder, service],
        open: _openCatalog,
      );
      final result = supplement?.locations ?? const {};
      expect(result[operator.trip!], isNull);
      expect(result[placeholder.trip!], isNull);
      expect(result[service.trip!]!.lineLabel, '示例BRT');
      expect(result[service.trip!]!.stationLabel, isNull);
    },
  );

  test(
    'missing, corrupt or unreadable catalog leaves the normal result',
    () async {
      final reference = _reference();
      expect(_existing(reference, brt).isExplicitMiss, isTrue);
      for (final OpenDownloadedBusDatabase open in [
        () async => null,
        () async => (
          database: sqlite3.openInMemory(),
          revision: 21,
          sha256: _fixtureHash,
        ),
        () async => throw StateError('cannot access reference storage'),
      ]) {
        expect(
          await supplementBusCycles(
            knowledge: reference,
            records: [brt],
            open: open,
          ),
          isNull,
        );
      }
      expect(_existing(reference, brt).isExplicitMiss, isTrue);
    },
  );

  test('exact, empty exact, ambiguous and unavailable primary results never fall back', () async {
    const code = '10000443000A';
    StationDataset dataset(String? name) => StationDataset(
      file: 'test',
      cityCode: '1000',
      kind: 'brt',
      codes: {code: StationCodeEntry(code: code, station: name)},
    );
    for (final (stations, confidence) in [
      (
        StationCodeTable.fromDatasets([dataset('主库原站名')]),
        StationMatchConfidence.exact,
      ),
      (
        StationCodeTable.fromDatasets([dataset(null)]),
        StationMatchConfidence.exact,
      ),
      (
        StationCodeTable.fromDatasets([dataset('候选甲'), dataset('候选乙')]),
        StationMatchConfidence.ambiguous,
      ),
      (
        StationCodeTable.empty.withLive(_UnavailableTu()),
        StationMatchConfidence.unavailable,
      ),
    ]) {
      final reference = _reference(stations);
      expect(_existing(reference, brt).match.confidence, confidence);
      expect(
        await supplementBusCycles(
          knowledge: reference,
          records: [brt],
          open: unexpectedOpen,
        ),
        isNull,
      );
    }
  });

  test(
    'no primary TU, missing raw inputs, rail and 1A never open catalog',
    () async {
      final unknownCity = _cycle(city: '0000', field: '0443000A000100');
      final short = _cycle(city: '1000', field: '0443000A000100', length: 36);
      final rail = _cycle(city: '1000', field: '0443000A000100', app: 1);
      expect(
        await supplementBusCycles(
          knowledge: KnowledgeBase.empty(),
          records: [brt],
          open: unexpectedOpen,
        ),
        isNull,
      );
      expect(
        await supplementBusCycles(
          knowledge: _reference(),
          records: [
            unknownCity,
            short,
            rail,
            const TUnionProcessRecord(
              sfi: 0x1A,
              recordNumber: 2,
              recordName: '1A',
              raw: [],
            ),
          ],
          open: unexpectedOpen,
        ),
        isNull,
      );
    },
  );
}

final _fixtureHash = 'a' * 64;

Future<OpenedBusTuPack?> _openCatalog() async {
  final db = sqlite3.openInMemory();
  populateBusFixture(db);
  db.execute('PRAGMA query_only = ON');
  return (database: db, revision: 21, sha256: _fixtureHash);
}

KnowledgeBase _reference([StationCodeTable stations = StationCodeTable.empty]) {
  final empty = KnowledgeBase.empty();
  return KnowledgeBase(
    cities: empty.cities,
    issuers: empty.issuers,
    terminalRules: empty.terminalRules,
    stationCodes: stations,
    packageHashes: const {'TU': 'fixture'},
  );
}

TunionBusLocation _existing(
  KnowledgeBase reference,
  TUnionProcessRecord record,
) => resolveTunionBusLocation(
  stations: reference.stationCodes,
  cityCode: record.trip!.cityCode,
  field: record.trip!.lineStationCode,
  context: busContextForCycle(record.trip!),
);

TUnionProcessRecord _cycle({
  required String city,
  required String field,
  String terminal = '0000000000000001',
  String civilTime = '20251220120000',
  int length = 48,
  int app = 2,
}) {
  final raw = List<int>.filled(length, 0)
    ..[0] = 6
    ..[9] = app
    ..[20] = 200;
  void set(int offset, String hex) {
    for (var i = 0; i < hex.length; i += 2) {
      raw[offset + i ~/ 2] = int.parse(hex.substring(i, i + 2), radix: 16);
    }
  }

  set(1, terminal);
  set(10, field);
  set(25, civilTime);
  set(32, city);
  return TUnionProcessRecord(
    sfi: 0x1E,
    recordNumber: 1,
    recordName: '1E fixture',
    raw: raw,
    trip: const TUnionProcessParser().parseCycleTrip(raw)!,
  );
}

class _UnavailableTu extends LiveStationSource {
  @override
  String get system => 'tu';
  @override
  String? get queryIssue => 'cannot query TU';
  @override
  StationCodeEntry? lookupEntry(String cityKey, String key) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
