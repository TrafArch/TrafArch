import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/features/trips/trip_journey_adapter.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_captures.dart';
import 'support/live_journey_events.dart';
import 'support/reference_controller.dart';
import 'support/trip_cycle_replay.dart';
import 'support/tu_scenario.dart';

// Complete 1E bodies at slots 1/2 in transit_card_log_20261104_174831.txt.
// Both raw acceptance cities are 3370. Independently checked native TU rows:
// Shaoxing M0.W.a 33700121 = ["", "甲城际", "起点站"], and
// Ningbo M0.W.a 33201135 = ["", "乙城际", "终点站"]. A card's acceptance
// city must not hide a station in another city's table or rewrite raw cities.
const _reportedHex = {
  1:
      '0441310188306200000A1135150100000000000000000005DC20261104094123'
      '337003493370FFFFFFFF000000000000',
  2:
      '0341310143052900000A01211A0400000000000000000005DC20261104074947'
      '337003493370FFFFFFFF000000000000',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReferenceDataController reference;

  setUpAll(() async {
    reference = await openTestReference(
      'trafarch-intercity-log-',
      () => stationScenario(intercityExample),
    );
    expect(reference.knowledge!.loadIssues, isEmpty);
  });

  test(
    'reported same-acceptance-city intercity ride resolves both endpoints',
    () {
      final records = parseReportedCycles(_reportedHex);
      final journey = projectJourneys(
        liveCycleEvents(
          records,
          journeyDisplay(reference, Currency.cny),
          buildProcessJourneyPositions(records),
        ),
      ).single;

      _expectReportedJourney(journey);
      _expectRawRecords(records);
    },
  );

  for (final (name, restore) in [
    (
      'new captured intercity display retains cross-city station evidence',
      false,
    ),
    ('captured intercity endpoints and cities survive JSON restore', true),
  ]) {
    test(name, () {
      final records = savedCycleRecords(
        reference,
        parseReportedCycles(_reportedHex),
        capture: 'intercity-capture',
        version: 14,
        restoreFields: restore,
        checkRaw: _expectRawRecords,
      );
      final before = jsonEncode([for (final record in records) record.fields]);
      final projection = presentRecordsOnly(records);
      final journey = projectJourneys([
        for (final entry in projection.entries) entry.journeyEvent!,
      ]).single;

      _expectReportedJourney(journey);
      expect(jsonEncode([for (final record in records) record.fields]), before);
      _expectSavedRaw(records);
    });
  }
}

void _expectReportedJourney<T>(JourneyPresentation<T> journey) {
  expect(journey.mode, TripModeFilter.rail);
  expect(journey.state, JourneyState.completed);
  expect(journey.events, hasLength(2));
  expect(journey.start?.station, '起点站');
  expect(journey.start?.line, '甲城际');
  expect(journey.end?.station, '终点站');
  expect(journey.end?.line, '乙城际');
  expect(_civilParts(journey.start?.time), [2026, 11, 4, 7, 49, 47]);
  expect(_civilParts(journey.end?.time), [2026, 11, 4, 9, 41, 23]);
  expect(journey.duration, const Duration(seconds: 6696));
  expect(journey.isCrossCity, isTrue);
  expect(journey.cityLabel, isNull);
}

void _expectRawRecords(List<TUnionProcessRecord> records) {
  expect(records.map((record) => record.recordNumber), [1, 2]);
  expect(records.map((record) => record.trip!.cityCode), ['3370', '3370']);
  expect(records.map((record) => record.trip!.appTypeCode), [0x0A, 0x0A]);
  expect(records.map((record) => record.trip!.amountFen), [0, 0]);
  expect(records.map((record) => record.trip!.balanceFen), [1500, 1500]);
  expect(records.map((record) => record.trip!.lineStationCode), [
    '11351501000000',
    '01211A04000000',
  ]);
  expect(records.map((record) => record.trip!.rawHex), _reportedHex.values);
}

void _expectSavedRaw(List<ArchiveHistoryRecord> records) {
  expect(records.map((record) => record.fields['cityCode']), ['3370', '3370']);
  expect(records.map((record) => record.fields['rawHex']), _reportedHex.values);
  expect(records.map((record) => record.fields['amountFen']), [0, 0]);
  expect(records.map((record) => record.fields['balanceFen']), [1500, 1500]);
}

List<int>? _civilParts(DateTime? time) => time == null
    ? null
    : [time.year, time.month, time.day, time.hour, time.minute, time.second];
