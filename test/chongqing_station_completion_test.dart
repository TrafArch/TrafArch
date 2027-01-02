import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_application_display.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_cycle_station_resolver.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/reference_controller.dart';
import 'support/reference_stations.dart';
import 'support/tu_scenario.dart';

// Exercise compact and padded keys using two synthetic endpoints.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReferenceDataController controller;
  late KnowledgeBase knowledge;

  setUpAll(() async {
    controller = await openTestReference(
      'trafarch-chongqing-',
      () => stationScenario((data) {
        data.add('6900', '69001801', 'M0.e0.a', '18号线', '甲站', prefix: '690018');
        data.add('6900', '69001810', 'M0.e0.a', '18号线', '乙站');
        data.history.add({
          'source_field': 'test.history',
          'source_key': '69001801',
          'raw_value': [
            [
              {r'$date_literal': '2020-01-01T00:00:00Z'},
              '*',
              '旧18号线',
              '旧甲站',
            ],
          ],
        });
      }),
    );
    knowledge = controller.knowledge!;
    expect(knowledge.loadIssues, isEmpty);
  });

  StationMatch resolve(String field, {int? appType = 1}) =>
      controller.resolveCycleStationMatch('6900', field, appType: appType);

  void expectLineOnly(StationMatch match, String field) {
    expect(match.lineName, '18号线');
    expect(match.stationName ?? '', isEmpty);
    expect(match.entry?.sourceKey, '690018');
    final captured = captureProcessDisplay(knowledge, _record(field));
    expect(captured['line'], '18号线');
    expect(captured.containsKey('station'), isFalse);
  }

  for (final (field, key, station) in [
    ('18010000000000', '69001801', '甲站'),
    ('18000100000000', '69001801', '甲站'),
    ('18100000000000', '69001810', '乙站'),
    ('18001000000000', '69001810', '乙站'),
    ('00180001000000', '69001801', '甲站'),
  ]) {
    test('Chongqing 18 resolver completes synthetic $field', () {
      final match = resolve(field);
      expect(match.confidence, StationMatchConfidence.exact);
      expect(match.lineName, '18号线');
      expect(match.stationName, station);
      expect(match.entry?.sourceKey, key);
      expect(match.entry?.sourceField, 'M0.e0.a');
      expect(match.entry?.rawValueJson, '["","18号线","$station"]');
      if (field == '18000100000000' || field == '18001000000000') {
        expect(match.evidence.map((e) => e.sourceKey), contains('690018'));
        expect(match.evidence.map((e) => e.sourceKey), contains(key));
      }
    });

    test('paired and archived Chongqing record agree for synthetic $field', () {
      final record = _record(field);
      final result = AnalysisEngine(knowledge).analyze(_card(record));
      final trip = result.trips.single;
      expect(trip.lineLabel, '18号线');
      expect(trip.stationLabel, station);
      expect(trip.stationConfidence, StationMatchConfidence.exact);
      expect(trip.matchedProcessTrip?.lineStationCode, field);
      final captured = captureProcessDisplay(knowledge, record);
      expect(captured['line'], '18号线');
      expect(captured['station'], station);
      expect(record.lineStationCode, field);
    });
  }

  for (final (time, line, station) in [
    (DateTime.utc(2019), '旧18号线', '旧甲站'),
    (DateTime.utc(2020), '18号线', '甲站'),
    (DateTime(2019, 12, 31, 23), '18号线', '甲站'),
    (null, '18号线', '甲站'),
  ]) {
    test('compact and padded keys use the same station history at $time', () {
      for (final field in [
        '18010000000000',
        '18000100000000',
        '00180001000000',
      ]) {
        final match = controller.resolveCycleStationMatch(
          '6900',
          field,
          appType: 1,
          time: time,
        );
        expect(match.confidence, StationMatchConfidence.exact);
        expect(match.lineName, line, reason: field);
        expect(match.stationName, station, reason: field);
        expect(match.candidates.single.station, station);
        expect(match.entry?.sourceKey, '69001801');
        expect(match.entry?.rawValueJson, '["","18号线","甲站"]');
        expect(
          match.evidence.map((e) => (e.sourceField, e.sourceKey)),
          unorderedEquals([
            if (field == '18000100000000') ('M0.e0.a', '690018'),
            ('M0.e0.a', '69001801'),
            if (station == '旧甲站') ('test.history', '69001801'),
          ]),
        );
        if (time == null) continue;
        final record = _record(field, time: time);
        final trip = AnalysisEngine(knowledge)
            .analyze(_card(record))
            .trips
            .single;
        expect(trip.lineLabel, line);
        expect(trip.stationLabel, station);
        final captured = captureProcessDisplay(knowledge, record);
        expect(captured['line'], line);
        expect(captured['station'], station);
        expect(record.lineStationCode, field);
        expect(record.time, time);
      }
    });
  }

  for (final field in ['18000100000000', '00180001000000']) {
    test('a failed compact history lookup cannot confirm $field', () {
      final repository = _FailedHistoryRepository(knowledge.tuStations!);
      final match = resolveTuCycleStation(
        stations: StationCodeTable.empty.withLive(
          TuRegionLiveSource(repository),
        ),
        lookup: TuLookupService(repository),
        cityCode: '6900',
        field: field,
        appType: 1,
        time: DateTime.utc(2019),
      );
      expect(match.confidence, StationMatchConfidence.unavailable);
      expect(match.stationName, isNull);
    });
  }

  test(
    'translated, nonzero or truncated fields do not inherit compact history',
    () {
      for (final field in ['00120001000000', '00180101000000', '00180001']) {
        final match = controller.resolveCycleStationMatch(
          '6900',
          field,
          appType: 1,
          time: DateTime.utc(2019),
        );
        expect(match.stationName, '甲站', reason: field);
        expect(
          match.evidence.map((e) => e.sourceField),
          isNot(contains('test.history')),
        );
      }
    },
  );

  test('left padding preserves user overrides, conflicting names and unrelated sources', () {
    StationDataset data(
      String name, {
      bool edited = false,
      String source = 'M0.e0.a',
    }) => StationDataset(
      file: 'synthetic',
      cityCode: '6900',
      kind: 'metro',
      codes: {
        '69001801': StationCodeEntry(
          code: '69001801',
          sourceKey: '69001801',
          sourceField: source,
          station: name,
          line: '18号线',
          userOverride: edited,
        ),
      },
    );
    StationMatch match(List<StationDataset> rows) => resolveTuCycleStation(
      stations: StationCodeTable.fromDatasets(rows),
      lookup: knowledge.tuLookup,
      cityCode: '6900',
      field: '00180001000000',
      appType: 1,
      time: DateTime.utc(2019),
    );
    final edited = match([data('自定站', edited: true)]);
    expect(edited.stationName, '自定站');
    expect(edited.entry?.userOverride, isTrue);
    expect(match([data('另一站', source: 'M0.n0.a')]).stationName, '另一站');
    final conflict = match([data('甲站'), data('同码异站')]);
    expect(conflict.confidence, StationMatchConfidence.ambiguous);
    expect(conflict.stationName, isNull);
  });

  group('compact rail rows with a legacy transport type', () {
    const compact = '18010000000000';
    const padded = ['18000100000000', '00180001000000'];
    const key = '69001801';
    const source = 'M0.e0.a';

    TuStationRepository fixture(TuSetup setup) {
      final db = tuScenario(setup);
      addTearDown(db.close);
      TuStationRepository.ensureAppTables(db);
      return TuStationRepository(db, userDatabase: db);
    }

    StationMatch lookup(TuStationRepository repository, String field) =>
        resolveTuCycleStation(
          stations: StationCodeTable.empty.withLive(
            TuRegionLiveSource(repository),
          ),
          lookup: TuLookupService(repository),
          cityCode: '6900',
          field: field,
          appType: 1,
        );

    for (final edited in [false, true]) {
      test(
        'legacy and user-edited rows keep their exact source, edited=$edited',
        () {
          final repository = fixture((data) {
            data.add(
              '6900',
              key,
              source,
              '18号线',
              '甲站',
              kind: edited ? 'metro' : '',
              prefix: '690018',
            );
          });
          if (edited) {
            repository.upsertOverride(
              regionCode: '6900',
              sourceField: source,
              sourceKey: key,
              stationName: '自定站',
              transportType: 'other',
            );
          }
          for (final field in [compact, ...padded]) {
            final match = lookup(repository, field);
            expect(match.stationName, edited ? '自定站' : '甲站', reason: field);
            expect(match.entry?.sourceKey, key);
            expect(match.entry?.rawValueJson, '["","18号线","甲站"]');
            expect(match.entry?.userOverride, edited);
          }
          for (final field in [
            '00180101000000',
            '18000101000000',
            '00120001000000',
            '00180001',
          ]) {
            expect(
              lookup(repository, field).stationName ?? '',
              isEmpty,
              reason: field,
            );
          }
        },
      );
    }

    for (final second in ['甲站', '异名站']) {
      test('duplicate native rows agree or retain their conflict: $second', () {
        final repository = fixture((data) {
          for (final station in ['甲站', second]) {
            data.add(
              '6900',
              key,
              source,
              '18号线',
              station,
              kind: '',
              prefix: '690018',
            );
          }
        });
        for (final field in [compact, ...padded]) {
          final match = lookup(repository, field);
          expect(
            match.stationName ?? '',
            second == '甲站' ? '甲站' : '',
            reason: field,
          );
        }
      });

      test('mixed and unclassified copies require matching names: $second', () {
        final repository = fixture((data) {
          data.add(
            '6900',
            key,
            source,
            '18号线',
            '甲站',
            kind: '',
            prefix: '690018',
          );
        });
        final stations = stationIndex(
          'legacy',
          '6900',
          key,
          source: source,
          kind: 'mixed',
          line: '18号线',
          station: second,
        ).withLive(TuRegionLiveSource(repository));
        final match = resolveTuCycleStation(
          stations: stations,
          lookup: TuLookupService(repository),
          cityCode: '6900',
          field: '00180001000000',
          appType: 1,
        );
        if (second == '甲站') {
          expect(match.stationName, '甲站');
        } else {
          expect(match.confidence, StationMatchConfidence.ambiguous);
          expect(match.stationName, isNull);
        }
      });
    }

    test('a matching suffix cannot prove a rail source, mode or city', () {
      final repository = fixture((data) {
        for (final (field, kind) in [
          (source, 'bus'),
          (source, 'brt'),
          (source, 'operator'),
          ('M0.S.c', ''),
          ('M0.b.a', ''),
          ('unknown', 'other'),
          ('', ''),
        ]) {
          data.add('6900', key, field, '18号线', '错误站', kind: kind);
        }
        data.add('6900', '69101801', source, '18号线', '错误站', kind: '');
        data.add('6900', key, source, '18号线', '错误站', kind: '', owner: '6910');
      });
      for (final field in padded) {
        expect(lookup(repository, field).isUnmatched, isTrue, reason: field);
      }
    });
  });

  test('unknown and absent stations retain only the proven line prefix', () {
    for (final field in ['1800FF00000000', '18000000000000']) {
      final match = resolve(field);
      expect(match.confidence, StationMatchConfidence.exact);
      expectLineOnly(match, field);
    }
  });

  for (final field in ['18990100000000', '18000101000000']) {
    test('non-padding bytes cannot become a known station: $field', () {
      final match = resolve(field);
      // In the first field the compact station is unknown 99; later 01 is
      // not station evidence. In the second, 0101 cannot be truncated to 01.
      expectLineOnly(match, field);
    });
  }

  test('non-rail classifications cannot complete a Chongqing rail station', () {
    for (final appType in [null, 0, 2, 0xFE]) {
      final match = resolve('18000100000000', appType: appType);
      expect(match.isUnmatched, isTrue);
      if (appType != null) {
        final captured = captureProcessDisplay(
          knowledge,
          _record('18000100000000', appType: appType),
        );
        expect(captured['station'], isNot('甲站'));
      }
    }
  });

  test(
    'a complete key conflict stays ambiguous before fragment completion',
    () {
      final repository = _ConflictingRailRepository(knowledge.tuStations!);
      final conflicting = KnowledgeBase(
        cities: knowledge.cities,
        issuers: knowledge.issuers,
        terminalRules: knowledge.terminalRules,
        stationCodes: StationCodeTable.empty.withLive(
          TuRegionLiveSource(repository),
        ),
        tuLookup: TuLookupService(repository),
      );
      // The original full key is 69001801 (甲站). A faulty fallback on this
      // synthetic field could instead read line=18/station=10 (乙站).
      final record = _record('18011000000000');
      final trip = AnalysisEngine(conflicting)
          .analyze(_card(record))
          .trips
          .single;
      expect(trip.stationConfidence, StationMatchConfidence.ambiguous);
      expect(trip.stationLabel, isNot('乙站'));
      final captured = captureProcessDisplay(conflicting, record);
      expect(captured.containsKey('station'), isFalse);
    },
  );
}

TUnionTripRecord _record(String field, {int appType = 1, DateTime? time}) =>
    TUnionTripRecord(
      typeCode: 6,
      terminalId: '0000000000000001',
      appTypeCode: appType,
      lineStationCode: field,
      amountFen: 300,
      balanceFen: 9700,
      time: time ?? DateTime(2026, 10, 27, 12),
      cityCode: '6900',
    );

ParsedCard _card(TUnionTripRecord record) => ParsedCard(
  parserName: 'synthetic Chongqing station completion regression',
  selectedAidHex: 'A000000632010105',
  info: const TUnionCardInfo(cityCode: '1000'),
  transactions: [
    TUnionTransaction(
      sequence: 1,
      overdraftLimitFen: 0,
      amountFen: 300,
      rawType: 9,
      terminalId: '000000000001',
      time: record.time,
    ),
  ],
  transitProcessRecords: [
    TUnionProcessRecord(
      sfi: 0x1E,
      recordNumber: 1,
      recordName: 'synthetic 1E layout probe',
      raw: const [],
      trip: record,
    ),
  ],
);

class _FailedHistoryRepository extends TuStationRepository {
  _FailedHistoryRepository(TuStationRepository original) : super(original.db);

  @override
  List<TuLookupValue> railHistory(String key) {
    if (key != '69001801') return super.railHistory(key);
    queryIssue = 'synthetic station history failure';
    return const [];
  }
}

// Controlled competing reference evidence for an ambiguity test; the backing
// published database remains read-only and all production lookup code runs.
class _ConflictingRailRepository extends TuStationRepository {
  _ConflictingRailRepository(TuStationRepository original) : super(original.db);

  @override
  Iterable<StationCodeEntry> railCandidates(String city) sync* {
    yield* super.railCandidates(city);
    if (city == '6900') {
      yield const StationCodeEntry(
        code: '69001801',
        sourceKey: '69001801',
        sourceField: 'M0.e0.a',
        line: '18号线',
        station: '合成冲突站点',
        system: 'tu',
        kind: 'metro',
      );
    }
  }
}
