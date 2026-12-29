import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/features/trips/trip_journey_adapter.dart';

import 'support/archive_captures.dart';
import 'support/live_journey_events.dart';
import 'support/reference_controller.dart';
import 'support/trip_cycle_replay.dart';
import 'support/tu_scenario.dart';

// Exact 1E slots 15/16 from transit_card_log_20261027_230916.txt, without
// public identity files or status words. Each endpoint retains its own city.
const _reportedHex = {
  15:
      '040000413106236069010003003500000000000000000005DC20261026073814'
      '331001663310FFFFFFFF000000000000',
  16:
      '030000413101908195010089001000000000000000000005DC20261026060651'
      '337003493370FFFFFFFF000000000000',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReferenceDataController reference;

  setUpAll(() async {
    reference = await openTestReference(
      'trafarch-cross-city-',
      () => stationScenario(transferExample),
    );
    expect(reference.knowledge!.loadIssues, isEmpty);
  });

  test(
    'reported Hangzhou fare adjustment and Shaoxing exit form one journey',
    () {
      // Original 1E slots 2/3 from transit_card_log_20261030_181503.txt.
      const hex = {
        2: '040000413101908075010089001000000000000000000005DC20261030155834337003493370FFFFFFFF000000000000',
        3: '080000413101984302010004001400000000000000000005DC20261030143450331001663310FFFFFFFF000000000000',
      };
      final records = parseReportedCycles(hex);
      final positions = buildProcessJourneyPositions(records);
      final display = journeyDisplay(reference, Currency.cny);
      final events = liveCycleEvents(records, display, positions);
      final journeys = projectJourneys(events);
      expect(journeys, hasLength(1));
      final journey = journeys.single;
      expect(journey.state, JourneyState.completed);
      expect(journey.start?.station, '甲站');
      expect(journey.start?.line, '4号线');
      expect(journey.end?.station, '丙站');
      expect(journey.end?.line, '1号线');
      expect(journey.isCrossCity, isTrue);
      expect(journey.duration, isNull);
      expect(
        journey.events.any((event) => event.role == JourneyEventRole.entry),
        isFalse,
      );
      expect(journey.events.first.role.name, 'fareAdjustment');
      expect(journey.balanceAfterText, isNull);
      expect(records.last.trip!.rawHex, hex[3]);
    },
  );

  test('reported Shaoxing entry and Hangzhou exit form one live journey', () {
    final records = parseReportedCycles(_reportedHex);
    final positions = buildProcessJourneyPositions(records);
    final display = journeyDisplay(reference, Currency.cny);
    final events = liveCycleEvents(records, display, positions);
    expect(events.first.processPositions, {'live': 15});
    expect(events.last.processPositions, {'live': 16});
    expect(events.map((event) => event.cityCode), ['3310', '3370']);

    final journeys = projectJourneys(events);
    expect(journeys, hasLength(1));
    _expectReportedJourney(journeys.single);
    expect(records.first.trip!.rawHex, _reportedHex[15]);
    expect(records.last.trip!.rawHex, _reportedHex[16]);
  });

  test(
    'saved reported endpoints pair after JSON restore without rewriting cities',
    () {
      final records = savedCycleRecords(
        reference,
        parseReportedCycles(_reportedHex),
        capture: 'saved-capture',
        version: 11,
      );
      final before = jsonEncode([for (final record in records) record.fields]);
      final projection = presentRecordsOnly(records);
      final events = [
        for (final entry in projection.entries) entry.journeyEvent!,
      ];
      expect(events.first.processPositions, {'saved-capture': 15});
      expect(events.last.processPositions, {'saved-capture': 16});

      final journeys = projectJourneys(events);
      expect(journeys, hasLength(1));
      _expectReportedJourney(journeys.single);
      expect(jsonEncode([for (final record in records) record.fields]), before);
      expect(records.first.fields['cityCode'], '3310');
      expect(records.last.fields['cityCode'], '3370');
    },
  );

  for (final mode in [TripModeFilter.rail, TripModeFilter.bus]) {
    test('$mode consecutive transactions may pair across known cities', () {
      final journeys = projectJourneys([
        _event(.exit, '3310', 25, sequence: 42, mode: mode),
        _event(.entry, '3370', 10, sequence: 41, mode: mode),
      ]);
      expect(journeys, hasLength(1));
      expect(journeys.single.state, JourneyState.completed);
      expect(journeys.single.isCrossCity, isTrue);
      expect(journeys.single.cityLabel, isNull);
    });
  }

  test('a shared application record may contain two accepting cities', () {
    final journeys = projectJourneys([
      _event(.entry, '3370', 10, application: 'same-application'),
      _event(.exit, '3310', 25, application: 'same-application'),
    ]);
    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.isCrossCity, isTrue);
    expect(journeys.single.cityLabel, isNull);
  });

  for (final (name, exit) in [
    ('unknown city', _event(.exit, null, 25, sequence: 42)),
    ('zero city', _event(.exit, '0000', 25, sequence: 42)),
    ('blank city', _event(.exit, 'FFFF', 25, sequence: 42)),
    (
      'different wallet',
      _event(.exit, '3310', 25, sequence: 42, scope: 'other-wallet'),
    ),
    (
      'different capture',
      _event(.exit, '3310', 25, sequence: 42, source: 'other-capture'),
    ),
    ('missing sequence', _event(.exit, '3310', 25)),
    ('sequence gap', _event(.exit, '3310', 25, sequence: 43)),
    ('backwards clock', _event(.exit, '3310', 5, sequence: 42)),
    ('over 24 hours', _event(.exit, '3310', 1500, sequence: 42)),
  ]) {
    test('cross city $name cannot establish a journey', () {
      final journeys = projectJourneys([
        _event(.entry, '3370', 10, sequence: 41),
        exit,
      ]);
      expect(journeys, hasLength(2));
      expect(
        journeys.any((journey) => journey.state == JourneyState.completed),
        isFalse,
      );
    });
  }

  for (final line in <String?>[null, '', ' ', '200路']) {
    test('cross city buses with exit route $line do not pair with 100路', () {
      final journeys = projectJourneys([
        _event(.entry, '3370', 10, sequence: 41, mode: TripModeFilter.bus),
        _event(
          .exit,
          '3310',
          25,
          sequence: 42,
          mode: TripModeFilter.bus,
          line: line,
        ),
      ]);
      expect(journeys, hasLength(2));
    });
  }

  for (final minute in <int?>[15, null]) {
    test('cross city journey cannot skip an intervening event at $minute', () {
      final journeys = projectJourneys([
        _event(.exit, '3310', 25, sequence: 42),
        _event(.unknown, '3310', minute),
        _event(.entry, '3370', 10, sequence: 41),
      ]);
      expect(journeys, hasLength(3));
      expect(
        journeys.any((journey) => journey.state == JourneyState.completed),
        isFalse,
      );
    });
  }
}

void _expectReportedJourney<T>(JourneyPresentation<T> journey) {
  expect(journey.state, JourneyState.completed);
  expect(journey.isCrossCity, isTrue);
  expect(journey.cityLabel, isNull);
  expect(journey.mode, TripModeFilter.rail);
  expect(journey.start?.station, '丙站');
  expect(journey.start?.line, '1号线');
  expect(journey.end?.station, '乙站');
  expect(journey.end?.line, '3号线');
  expect(journey.duration, const Duration(hours: 1, minutes: 31, seconds: 23));
  expect(journey.events.map((event) => event.cityCode).toSet(), {
    '3370',
    '3310',
  });
}

JourneyEvent<TripEntryInfo> _event(
  JourneyEventRole role,
  String? city,
  int? minute, {
  int? sequence,
  TripModeFilter mode = TripModeFilter.rail,
  String? line = '100路',
  String scope = 'wallet',
  String source = 'capture',
  String? application,
}) => JourneyEvent(
  payload: const TripEntryInfo(
    sourceLabel: '合成记录',
    title: '记录',
    isConsume: true,
  ),
  role: role,
  mode: mode,
  endpoint: JourneyEndpoint(
    line: line,
    station: role == JourneyEventRole.entry ? '起点' : '终点',
    time: minute == null ? null : DateTime(2026, 10, 26, 0, minute),
  ),
  cityCode: city,
  cityLabel: city == '3370' ? '绍兴' : '杭州',
  sequence: sequence,
  scopeKey: scope,
  sourceIds: {source},
  applicationRecordId: application,
);
