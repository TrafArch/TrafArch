import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

import 'support/archive_captures.dart';
import 'support/hex_fixture.dart';
import 'support/trip_archive_replay.dart';
import 'support/trip_tu_replay.dart';
import 'support/live_journey_events.dart';
import 'support/reference_controller.dart';
import 'support/tu_scenario.dart';

// Captured transaction and cycle windows from
// transit_card_log_20261030_181503.txt; SW bytes are omitted. Public identity,
// holder information, and 1A files are deliberately excluded. The reader's
// identity below is synthetic; its 1500-fen wallet matches the observed balance.
// The EC07 variant is explicitly synthetic and changes only the type byte.
const _transactions = <String>[
  '2401000000000000000941310127213420261030161042',
  '2400000000000000000941310190807520261030155834',
  '23FF000000000000000941310198430220261030143450',
  '23FE000000000000000941310614777320261030132713',
  '23FD000000000000000941310623606720261030124711',
  '23FC000000000000000941310623403020261029203115',
  '23FB000000000000000941310614625820261029201547',
  '23FA000000000000000941310624810320261029200303',
  '23F9000000000000000941310614622320261029195052',
  '23F8000000000000000941310614622720261029180110',
];
const _cycles = <String>[
  '060000413101272134020020080500000000000000000005DC20261030161042337013493370FFFFFFFF000000000000', // 1E #1
  '040000413101908075010089001000000000000000000005DC20261030155834337003493370FFFFFFFF000000000000', // 1E #2
  '080000413101984302010004001400000000000000000005DC20261030143450331001663310FFFFFFFF000000000000', // 1E #3
  '040000413106147773010004001400000000000000000005DC20261030132713331001663310FFFFFFFF000000000000', // 1E #4
  '030000413106236067010003003500000000000000000005DC20261030124711331001663310FFFFFFFF000000000000', // 1E #5
  '040000413106234030010003003500000000000000000005DC20261029203115331001663310FFFFFFFF000000000000', // 1E #6
  '030000413106146258010001001300000000000000000005DC20261029201547331001663310FFFFFFFF000000000000', // 1E #7
  '040000413106248103010001001300000000000000000005DC20261029200303331001663310FFFFFFFF000000000000', // 1E #8
  '030000413106146223010001001500000000000000000005DC20261029195052331001663310FFFFFFFF000000000000', // 1E #9
  '040000413106146227010001001500000000000000000005DC20261029180110331001663310FFFFFFFF000000000000', // 1E #10
  '030000413106248129010003005800000000000000000005DC20261029172444331001663310FFFFFFFF000000000000', // 1E #11
  '040000413106248475010003005700000000000000000005DC20261029155913331001663310FFFFFFFF000000000000', // 1E #12
  '030000413106236067010003003500000000000000000005DC20261029150922331001663310FFFFFFFF000000000000', // 1E #13
  '040000413106236072010003003500000000000000000005DC20261029085108331001663310FFFFFFFF000000000000', // 1E #14
  '030000413106236067010003003500000000000000000005DC20261029070111331001663310FFFFFFFF000000000000', // 1E #15
  '040000413106236063010003003500000000000000000005DC20261028210720331001663310FFFFFFFF000000000000', // 1E #16
  '030000413106236094010003003400000000000000000005DC20261028210122331001663310FFFFFFFF000000000000', // 1E #17
  '040000413106236093010003003400000000000000000005DC20261028190416331001663310FFFFFFFF000000000000', // 1E #18
  '030000413101926089010019000200000000000000000005DC20261028181733331001663310FFFFFFFF000000000000', // 1E #19
  '040000413106248000010003001400000000000000000005DC20261028064653331001663310FFFFFFFF000000000000', // 1E #20
  '030000413106236067010003003500000000000000000005DC20261028054256331001663310FFFFFFFF000000000000', // 1E #21
  '040000413106236063010003003500000000000000000005DC20261027211448331001663310FFFFFFFF000000000000', // 1E #22
  '030000413101786066010009005400000000000000000005DC20261027202044331001663310FFFFFFFF000000000000', // 1E #23
  '040000413101785467010009005400000000000000000005DC20261027202028331001663310FFFFFFFF000000000000', // 1E #24
  '030000413106149016010001001800000000000000000005DC20261027192145331001663310FFFFFFFF000000000000', // 1E #25
  '040000413106148824010001001800000000000000000005DC20261027181855331001663310FFFFFFFF000000000000', // 1E #26
  '030000413106236067010003003500000000000000000005DC20261027174604331001663310FFFFFFFF000000000000', // 1E #27
  '040000413106236068010003003500000000000000000005DC20261026205240331001663310FFFFFFFF000000000000', // 1E #28
  '030000413106146688010001001000000000000000000005DC20261026202018331001663310FFFFFFFF000000000000', // 1E #29
  '040000413106147806010004001400000000000000000005DC20261026180130331001663310FFFFFFFF000000000000', // 1E #30
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReferenceDataController reference;

  setUpAll(() async {
    reference = await openTestReference(
      'trafarch-fare-adjustment-',
      () => stationScenario(transferExample),
    );
    expect(reference.error, isNull);
    expect(reference.knowledge!.loadIssues, isEmpty);
  });

  test('实测10笔交易及30条1E将杭州补票与绍兴出站组成行程且保留补票身份', () async {
    final view = await _view(reference);
    expect(view.parsedCard!.transactions, hasLength(10));
    expect(view.cycleProcessTrips, hasLength(30));
    expect(view.parsedCard!.transactions.map((t) => t.sequence), [
      9217,
      9216,
      9215,
      9214,
      9213,
      9212,
      9211,
      9210,
      9209,
      9208,
    ]);
    final events = liveJourneyEvents(view, reference);
    final adjustment = events.singleWhere((event) => event.sequence == 9215);
    final exit = events.singleWhere((event) => event.sequence == 9216);
    expect(adjustment.role, JourneyEventRole.fareAdjustment);
    expect(exit.role, JourneyEventRole.exit);
    expect(adjustment.processPositions, {'live': 3});
    expect(exit.processPositions, {'live': 2});
    expect(adjustment.cityCode, '3310');
    expect(exit.cityCode, '3370');
    expect(adjustment.confirmedBalanceFen, 1500);
    expect(exit.confirmedBalanceFen, 1500);
    final journeys = projectJourneys(events);
    _expectReportedJourney(_target(journeys));
    // The preceding ordinary trip must continue pairing independently.
    final ordinary = journeys.singleWhere(
      (journey) => journey.events.any((event) => event.sequence == 9213),
    );
    expect(ordinary.state, JourneyState.completed);
    expect(ordinary.events.map((event) => event.sequence).toSet(), {
      9213,
      9214,
    });
    expect(ordinary.startsWithFareAdjustment, isFalse);
    expect(ordinary.duration, const Duration(minutes: 40, seconds: 2));
    expect(
      view.parsedCard!.transactions.map((t) => _clean(t.rawHex)),
      _transactions,
    );
    expect(view.cycleProcessTrips.map((t) => _clean(t.rawHex)), _cycles);
  });

  test('实测补票行程经正式stage和JSON恢复后仍匹配且不改写原始证据', () async {
    final view = await _view(reference);
    final saved = await _archiveProjection(view);
    expect(saved.projection.transactionCount, 10);
    _expectReportedJourney(
      _target(
        projectJourneys([
          for (final entry in saved.projection.entries) entry.journeyEvent!,
        ]),
      ),
      // The existing archive formatter omits the debit sign for zero amounts.
      zeroAmountText: '¥0.00',
    );
    final restored = CardSessionSnapshot.decode(saved.encoded)!;
    expect(restored.encode(), saved.encoded);
    expect(restored.trips.map((trip) => _clean(trip.rawHex)), _transactions);
    expect(restored.processTrips.map((trip) => _clean(trip.rawHex)), _cycles);
    expect(
      restored.trips
          .singleWhere((trip) => trip.sequence == 9215)
          .rideStatusName,
      '补票',
    );
    expect(restored.processTrips[2].typeCode, 8);
    expect(restored.processTrips[2].isEntry, isFalse);
    final before = jsonEncode([
      for (final record in saved.records) record.fields,
    ]);
    presentRecordsOnly(saved.records);
    expect(
      jsonEncode([for (final record in saved.records) record.fields]),
      before,
    );
  });

  test('SIMULATED EC07补票类型走同一实时配对路径而不被改为普通进站', () async {
    final view = await _view(reference, ecAdjustment: true);
    final events = liveJourneyEvents(view, reference);
    expect(view.cycleProcessTrips[2].typeCode, 7);
    expect(
      events.singleWhere((event) => event.sequence == 9215).role,
      JourneyEventRole.fareAdjustment,
    );
    _expectReportedJourney(_target(projectJourneys(events)));
  });
}

void _expectReportedJourney<T>(
  JourneyPresentation<T> journey, {
  String zeroAmountText = '-¥0.00',
}) {
  expect(journey.state, JourneyState.completed);
  expect(journey.mode, TripModeFilter.rail);
  expect(journey.startsWithFareAdjustment, isTrue);
  expect(journey.isCrossCity, isTrue);
  expect(journey.cityLabel, isNull);
  expect(journey.start?.line, '4号线');
  expect(journey.start?.station, '甲站');
  expect(journey.start?.time?.hour, 14);
  expect(journey.start?.time?.minute, 34);
  expect(journey.start?.time?.second, 50);
  expect(journey.end?.line, '1号线');
  expect(journey.end?.station, '丙站');
  expect(journey.end?.time?.hour, 15);
  expect(journey.end?.time?.minute, 58);
  expect(journey.end?.time?.second, 34);
  expect(journey.duration, isNull);
  expect(journey.events.map((event) => event.sequence).toSet(), {9215, 9216});
  expect(journey.events.map((event) => event.role).toSet(), {
    JourneyEventRole.fareAdjustment,
    JourneyEventRole.exit,
  });
  expect(_clean(journey.amountText), zeroAmountText);
  expect(_clean(journey.fareAdjustmentAmountText), zeroAmountText);
  expect(_clean(journey.balanceAfterText), '¥15.00');
}

JourneyPresentation<TripEntryInfo> _target(
  List<JourneyPresentation<TripEntryInfo>> journeys,
) => journeys.singleWhere(
  (journey) => journey.events.any((event) => event.sequence == 9215),
);

Future<ScanPresentation> _view(
  ReferenceDataController reference, {
  bool ecAdjustment = false,
}) async {
  final cycles = [..._cycles];
  if (ecAdjustment) cycles[2] = '07${cycles[2].substring(2)}';
  final responses = <String, List<int>>{
    ...tripTuFiles('0000337000000000', management: tripTuManagement('3370')),
    '805C000204': [0, 0, 0x05, 0xDC, 0x90, 0],
    '00B201C500': [...fromHex(_transactions.join()), 0x90, 0],
    for (final (index, raw) in _transactions.indexed)
      '00B2${hexByte(index + 1)}C400': [...fromHex(raw), 0x90, 0],
    for (final (index, raw) in cycles.indexed)
      '00B2${hexByte(index + 1)}F400': [...fromHex(raw), 0x90, 0],
  };
  // Missing source files/APDUs return a fixture boundary, not an observed SW.
  final card = await readTripTu(responses);
  expect(card.info.balanceFen, 1500);
  return ScanPresentation(TransitReadOutcome(card), reference.knowledge!);
}

Future<
  ({
    ArchiveTripProjection projection,
    String encoded,
    List<ArchiveHistoryRecord> records,
  })
>
_archiveProjection(ScanPresentation view) {
  const batch = 'fare-adjustment-capture';
  return withStagedTrips(
    view,
    batch,
    DateTime(2026, 10, 30, 18, 15, 3),
    inspect: (encoded, restored) {
      final records = restoredTripRecords(restored, batch);
      return (
        projection: presentRecordsOnly(records),
        encoded: encoded,
        records: records,
      );
    },
  );
}

String? _clean(String? value) => value?.replaceAll(RegExp(r'\s+'), '');
