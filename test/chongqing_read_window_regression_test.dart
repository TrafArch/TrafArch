import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';

import 'support/archive_captures.dart';
import 'support/hex_fixture.dart';
import 'support/trip_archive_replay.dart';
import 'support/trip_tu_replay.dart';
import 'support/live_journey_events.dart';
import 'support/reference_controller.dart';
import 'support/tu_scenario.dart';

// The two fixture windows are separate physical reads. Transaction/process
// payloads are captured evidence; public identity and GET BALANCE below are
// synthetic. No real card number is replayed, and no reference asset is edited.
//
// SIMULATED continuation is explicitly NOT a captured F4 response: the later
// log never requested F4#6/#7/#8. Those test responses reuse the earlier read's
// captured 1E slots #3/#4/#5, to prove behavior only IF a subsequent read returns
// them. Unspecified APDUs receive a fixture boundary 6A83, not a claimed card SW.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReferenceDataController reference;
  late KnowledgeBase knowledge;
  late List<Map<String, dynamic>> windows;

  setUpAll(() async {
    reference = await openTestReference(
      'trafarch-cq-windows-',
      () => stationScenario((data) {
        data.add('6900', '69000514', 'M0.e0.a', '5号线', '甲站', prefix: '690005');
        data.add('6900', '69001022', 'M0.e0.a', '10号线', '乙站', prefix: '690010');
        data.add('6900', '69000304', 'M0.e0.a', '3号线', '丙站', prefix: '690003');
        data.add('6900', '69001816', 'M0.e0.a', '18号线', '丁站', prefix: '690018');
        data.add('6900', '69001807', 'M0.e0.a', '18号线', '戊站');
      }),
    );
    expect(reference.error, isNull);
    knowledge = reference.knowledge!;
    expect(knowledge.loadIssues, isEmpty);
    final fixture = jsonDecode(
      await File('test/fixtures/chongqing_read_windows.json').readAsString(),
    ) as Map<String, dynamic>;
    windows = (fixture['windows'] as List).cast<Map<String, dynamic>>();
    expect(windows, hasLength(2));
  });

  test('重庆前一晚独立会话十笔交易只关联本次收到的五条1E', () async {
    final replay = await _readWindow(windows[0], balanceFen: 790);
    _expectWindow(replay, _early, firstSequence: 2212, knowledge: knowledge);
    _expectApplicationLinks(replay, {2212, 2211, 2210}, knowledge);
    _expectReferenceNames(reference, replay, _early);
  });

  test('重庆次日独立会话十笔交易不借用前一晚已读到的进站证据', () async {
    final replay = await _readWindow(windows[1], balanceFen: 540);
    _expectWindow(replay, _later, firstSequence: 2215, knowledge: knowledge);
    _expectApplicationLinks(replay, {2215, 2214, 2213}, knowledge);
    _expectReferenceNames(reference, replay, _later);

    final view = replay.present(knowledge);
    final trip = view.analysis!.trips.singleWhere((t) => t.sequence == 2210);
    expect(trip.terminalId, '413180034103');
    expect(trip.amountFen, 0);
    expect(trip.rideStatusName, isNull);
    expect(trip.isEntry, isFalse);
    expect(trip.lineLabel, isNull);
    expect(trip.stationLabel, isNull);
    final events = liveJourneyEvents(view, reference);
    final unknown = events.singleWhere((event) => event.sequence == 2210);
    expect(unknown.role, JourneyEventRole.unknown);
    expect(unknown.mode, TripModeFilter.other);
    final journeys = projectJourneys(events);
    final related = journeys
        .where(
          (journey) => journey.events.any((event) => event.sequence == 2210),
        )
        .toList();
    expect(related, hasLength(1));
    expect(related.single.state, JourneyState.incomplete);
    expect(related.single.start, isNull);
    expect(related.single.end, isNull);
    expect(
      journeys.any(
        (journey) =>
            journey.events.any((event) => event.sequence == 2210) &&
            journey.events.any((event) => event.sequence == 2211),
      ),
      isFalse,
    );
  });

  test('重庆前一晚2210与2211合成乙站到丙站并保留450分及790分余额', () async {
    final replay = await _readWindow(windows[0], balanceFen: 790);
    final view = replay.present(knowledge);
    final journey = _journeyWithSequence(
      projectJourneys(liveJourneyEvents(view, reference)),
      2210,
    );
    _expectLushanJourney(journey);
    expect(
      journey.events.map((event) => event.sequence),
      unorderedEquals([2210, 2211]),
    );
    expect(
      view.analysis!.trips
          .singleWhere((trip) => trip.sequence == 2211)
          .balanceAfterFen,
      790,
    );
    // Raw file-specific terminals remain different: the time/role evidence
    // establishes the association without rewriting the original 0x18 POS.
    expect(
      replay.card.transactions
          .singleWhere((t) => t.sequence == 2210)
          .terminalId,
      '413180034103',
    );
    expect(replay.cycles[2].trip!.terminalId, '1022401000000000');
  });

  test('SIMULATED F4第6至8条补读后才恢复2210及旧的5号线到10号线行程', () async {
    final replay = await _readWindow(
      windows[1],
      balanceFen: 540,
      simulatedContinuationFrom: windows[0],
    );
    final expected = [..._later, ..._simulatedContinuation];
    _expectWindow(replay, expected, firstSequence: 2215, knowledge: knowledge);
    _expectReferenceNames(reference, replay, expected);
    expect(
      replay.commands,
      containsAll(['00B206F400', '00B207F400', '00B208F400']),
    );
    expect(
      replay.cycles.skip(5).map((record) => record.rawHex),
      _splitHex(windows[0]['cycles'] as String, 48).skip(2).map(_spacedHex),
    );
    final view = replay.present(knowledge);
    final journeys = projectJourneys(liveJourneyEvents(view, reference));
    _expectLushanJourney(_journeyWithSequence(journeys, 2210));
    final earlier = _journeyWithSequence(journeys, 2208);
    expect(earlier.state, JourneyState.completed);
    expect(earlier.start?.line, '5号线');
    expect(earlier.start?.station, '甲站');
    expect(earlier.end?.line, '10号线');
    expect(earlier.end?.station, '乙站');
    expect(earlier.duration, const Duration(hours: 1, minutes: 7, seconds: 12));
    expect(_money(earlier.amountText), '-¥3.50');
    expect(_money(earlier.balanceAfterText), '¥12.40');
  });

  test('重庆两个实测窗口及SIMULATED补读经stage和JSON恢复后与实时投影一致', () async {
    for (final scenario in [
      (window: 0, balance: 790, simulated: false),
      (window: 1, balance: 540, simulated: false),
      (window: 1, balance: 540, simulated: true),
    ]) {
      final replay = await _readWindow(
        windows[scenario.window],
        balanceFen: scenario.balance,
        simulatedContinuationFrom: scenario.simulated ? windows[0] : null,
      );
      final view = replay.present(knowledge);
      final live = projectJourneys(liveJourneyEvents(view, reference));
      final archived = await _archiveJourneys(
        view,
        'cq-window-${scenario.window}-simulated-${scenario.simulated}',
        DateTime.parse(windows[scenario.window]['capturedAt'] as String),
      );
      expect(
        archived.map(_journeySummary).toList(),
        live.map(_journeySummary).toList(),
        reason: '${scenario.window}, SIMULATED=${scenario.simulated}',
      );
      if (scenario.window == 0 || scenario.simulated) {
        _expectLushanJourney(_journeyWithSequence(archived, 2210));
      } else {
        final unknown = _journeyWithSequence(archived, 2210);
        expect(unknown.state, JourneyState.incomplete);
        expect(unknown.events.single.role, JourneyEventRole.unknown);
      }
    }
  });
}

class _Replay {
  const _Replay(this.card, this.commands);
  final ParsedCard card;
  final List<String> commands;
  ScanPresentation present(KnowledgeBase knowledge) =>
      ScanPresentation(TransitReadOutcome(card), knowledge);

  List<TUnionProcessRecord> get cycles => [
    for (final record in card.transitProcessRecords)
      if (record.sfi == 0x1E) record,
  ];
}

Future<_Replay> _readWindow(
  Map<String, dynamic> window, {
  required int balanceFen,
  Map<String, dynamic>? simulatedContinuationFrom,
}) async {
  final transactions = _splitHex(window['transactions'] as String, 23);
  final capturedCycles = _splitHex(window['cycles'] as String, 48);
  final cycles = [
    ...capturedCycles,
    // SIMULATED F4#6/#7/#8: captured prior #3/#4/#5, not measured later slots.
    if (simulatedContinuationFrom != null)
      ..._splitHex(simulatedContinuationFrom['cycles'] as String, 48).skip(2),
  ];
  final responses = <String, List<int>>{
    ...tripTuFiles('0000690000000000', management: tripTuManagement('6900')),
    '805C000204': [
      (balanceFen >> 24) & 0xFF,
      (balanceFen >> 16) & 0xFF,
      (balanceFen >> 8) & 0xFF,
      balanceFen & 0xFF,
      0x90,
      0,
    ],
    '00B201C500': [...fromHex(window['transactions'] as String), 0x90, 0],
    '00B201D400': [...fromHex(window['rail'] as String), 0x90, 0],
    '00B202D400': [...fromHex(window['bus'] as String), 0x90, 0],
    '00B201F500': [...fromHex(window['cycles'] as String), 0x90, 0],
    for (final (index, raw) in transactions.indexed)
      '00B2${hexByte(index + 1)}C400': [...fromHex(raw), 0x90, 0],
    for (final (index, raw) in cycles.indexed)
      '00B2${hexByte(index + 1)}F400': [...fromHex(raw), 0x90, 0],
  };
  final commands = <String>[];
  final card = await readTripTu(responses, commands: commands);
  expect(card.info.balanceFen, balanceFen);
  expect(card.info.applicationSerial, '31999999999999999901');
  expect(card.info.cityCode, '6900');
  expect(commands, contains('00B201F500'));
  return _Replay(card, commands);
}

void _expectWindow(
  _Replay replay,
  List<_CycleExpectation> expected, {
  required int firstSequence,
  required KnowledgeBase knowledge,
}) {
  expect(replay.card.transactions, hasLength(10));
  expect(replay.cycles, hasLength(expected.length));
  expect(
    replay.card.transactions.map((transaction) => transaction.sequence),
    List.generate(10, (index) => firstSequence - index),
  );
  expect(
    replay.cycles.map((record) => record.recordNumber),
    List.generate(expected.length, (index) => index + 1),
  );
  expect(
    replay.cycles.every((record) => record.recordNumberIsReliable),
    isTrue,
  );
  final trips = replay.present(knowledge).analysis!.trips;
  expect(trips, hasLength(10));
  for (final (index, transaction) in replay.card.transactions.indexed) {
    final trip = trips.singleWhere(
      (trip) => trip.sequence == transaction.sequence,
    );
    expect(trip.terminalId, transaction.terminalId);
    expect(trip.rawHex, transaction.rawHex);
    expect(trip.amountFen, transaction.amountFen);
    expect(trip.time, transaction.time);
    if (index >= expected.length) {
      expect(trip.displayProcessKey, isNull, reason: '${transaction.sequence}');
      expect(
        trip.matchedProcessTrip,
        isNull,
        reason: '${transaction.sequence}',
      );
      expect(trip.rideStatusName, isNull, reason: '${transaction.sequence}');
      continue;
    }
    final wanted = expected[index];
    final record = replay.cycles[index].trip!;
    expect(transaction.sequence, wanted.sequence);
    expect(record.lineStationCode, wanted.field);
    expect(record.typeCode, wanted.type);
    expect(record.appTypeCode, wanted.busLine == null ? 1 : 2);
    expect(record.cityCode, '6900');
    expect(trip.displayProcessKey, cycleDisplayKey(record));
    expect(trip.matchedProcessTrip?.rawHex, record.rawHex);
    expect(trip.cityCode, '6900');
    if (wanted.busLine != null) {
      expect(trip.rideStatusName, '单次消费');
      expect(trip.appTypeName, '公共汽电车');
      expect(trip.resolvedBusLineLabel, wanted.busLine);
      expect(trip.lineLabel, isNot(contains('号线')));
      expect(trip.stationLabel, isNot('大龙山'));
      expect(trip.stationLabel, isNot('乙站'));
    } else {
      expect(trip.rideStatusName, wanted.type == 3 ? '进站' : '出站');
      expect(trip.lineLabel, wanted.line);
      expect(trip.stationLabel, wanted.station);
      expect(trip.stationConfidence, StationMatchConfidence.exact);
    }
  }
}

void _expectApplicationLinks(
  _Replay replay,
  Set<int> linked,
  KnowledgeBase knowledge,
) {
  final trips = replay.present(knowledge).analysis!.trips;
  for (final trip in trips) {
    expect(
      trip.displayApplicationKey != null,
      linked.contains(trip.sequence),
      reason: '1A link for ${trip.sequence}',
    );
  }
}

void _expectReferenceNames(
  ReferenceDataController reference,
  _Replay replay,
  List<_CycleExpectation> expected,
) {
  for (final (index, wanted) in expected.indexed) {
    final trip = replay.cycles[index].trip!;
    final match = reference.resolveCycleStationMatch(
      '6900',
      trip.lineStationCode,
      terminalId: trip.terminalId,
      time: trip.time,
      appType: trip.appTypeCode,
    );
    if (wanted.busLine != null) {
      expect(match.isUnmatched, isTrue);
      final bus = reference.resolveBusLocation('6900', trip.lineStationCode);
      expect(bus.lineLabel, wanted.busLine);
      expect(bus.match.stationName ?? '', isEmpty);
    } else {
      expect(match.confidence, StationMatchConfidence.exact);
      expect(match.lineName, wanted.line);
      expect(match.stationName, wanted.station);
      expect(match.entry?.sourceField, 'M0.e0.a');
      expect(match.entry?.sourceKey, wanted.sourceKey);
      expect(
        match.entry?.rawValueJson,
        jsonEncode(['', wanted.line, wanted.station]),
      );
    }
  }
}

Future<List<JourneyPresentation<TripEntryInfo>>> _archiveJourneys(
  ScanPresentation view,
  String batch,
  DateTime capturedAt,
) => withStagedTrips(
  view,
  batch,
  capturedAt,
  transactionCount: 10,
  inspect: (_, restored) {
    expect(
      restored.trips.map(_tripSummary),
      view.analysis!.trips.map(_tripSummary),
    );
    expect(
      restored.processTrips.map((trip) => trip.rawHex),
      view.cycleProcessTrips.map((trip) => trip.rawHex),
    );
    final records = restoredTripRecords(restored, batch);
    final projection = presentRecordsOnly(records);
    expect(projection.transactionCount, 10);
    return projectJourneys([
      for (final entry in projection.entries) entry.journeyEvent!,
    ]);
  },
);

Object _tripSummary(TransitTrip trip) => (
  trip.sequence,
  trip.terminalId,
  trip.time.millisecondsSinceEpoch,
  trip.amountFen,
  trip.lineLabel,
  trip.stationLabel,
  trip.rideStatusName,
  trip.displayProcessKey,
  trip.displayApplicationKey,
  trip.matchedProcessTrip?.rawHex,
  trip.balanceAfterFen,
);

Object _journeySummary(JourneyPresentation<TripEntryInfo> journey) => (
  journey.state,
  journey.mode,
  _endpointSummary(journey.start),
  _endpointSummary(journey.end),
  journey.duration,
  _money(journey.amountText),
  _money(journey.balanceAfterText),
  journey.events.map((event) => event.sequence).join(','),
);

Object? _endpointSummary(JourneyEndpoint? endpoint) => endpoint == null
    ? null
    : (
        endpoint.line,
        endpoint.station,
        endpoint.time == null
            ? null
            : (
                endpoint.time!.year,
                endpoint.time!.month,
                endpoint.time!.day,
                endpoint.time!.hour,
                endpoint.time!.minute,
                endpoint.time!.second,
              ),
      );

JourneyPresentation<TripEntryInfo> _journeyWithSequence(
  List<JourneyPresentation<TripEntryInfo>> journeys,
  int sequence,
) => journeys.singleWhere(
  (journey) => journey.events.any((event) => event.sequence == sequence),
);

void _expectLushanJourney(JourneyPresentation<TripEntryInfo> journey) {
  expect(journey.state, JourneyState.completed);
  expect(journey.mode, TripModeFilter.rail);
  expect(journey.start?.line, '10号线');
  expect(journey.start?.station, '乙站');
  expect(journey.end?.line, '3号线');
  expect(journey.end?.station, '丙站');
  expect(journey.duration, const Duration(hours: 1, minutes: 40, seconds: 57));
  expect(_money(journey.amountText), '-¥4.50');
  expect(_money(journey.balanceAfterText), '¥7.90');
}

String? _money(String? value) {
  final text = value?.replaceAll(RegExp(r'\s+'), '');
  // Live consumption labels include a minus on zero; archived formatting
  // omits it. Compare the same zero amount without changing either source.
  return text == '-¥0.00' ? '¥0.00' : text;
}

String _spacedHex(String value) => fromHex(value).map(hexByte).join(' ');
List<String> _splitHex(String value, int bytes) => [
  for (var offset = 0; offset < value.length; offset += bytes * 2)
    value.substring(offset, offset + bytes * 2),
];

class _CycleExpectation {
  const _CycleExpectation(
    this.sequence,
    this.field,
    this.type, {
    this.line,
    this.station,
    this.sourceKey,
    this.busLine,
  });
  final int sequence;
  final String field;
  final int type;
  final String? line;
  final String? station;
  final String? sourceKey;
  final String? busLine;
}

// Both captures contain transactions 2212 and 2211.
const _overlap = [
  _CycleExpectation(2212, '01940000000000', 6, busLine: '194'),
  _CycleExpectation(
    2211,
    '03040200000000',
    4,
    line: '3号线',
    station: '丙站',
    sourceKey: '69000304',
  ),
];
const _earlyTail = [
  _CycleExpectation(
    2210,
    '10221000000000',
    3,
    line: '10号线',
    station: '乙站',
    sourceKey: '69001022',
  ),
  _CycleExpectation(
    2209,
    '10220600000000',
    4,
    line: '10号线',
    station: '乙站',
    sourceKey: '69001022',
  ),
  _CycleExpectation(
    2208,
    '05141200000000',
    3,
    line: '5号线',
    station: '甲站',
    sourceKey: '69000514',
  ),
];

const _early = [..._overlap, ..._earlyTail];
const _later = [
  _CycleExpectation(2215, '05090022000000', 6, busLine: '509'),
  _CycleExpectation(
    2214,
    '18164203000000',
    4,
    line: '18号线',
    station: '丁站',
    sourceKey: '69001816',
  ),
  _CycleExpectation(
    2213,
    '18074202000000',
    3,
    line: '18号线',
    station: '戊站',
    sourceKey: '69001807',
  ),
  ..._overlap,
];

// SIMULATED later F4#6/#7/#8, copied from the earlier captured slots #3/#4/#5.
const _simulatedContinuation = _earlyTail;
