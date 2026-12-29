import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_reader.dart';

import 'support/archive_captures.dart';
import 'support/archive_journey_round_trip.dart';
import 'support/hex_fixture.dart';
import 'support/live_journey_events.dart';
import 'support/reference_controller.dart';

// Exact transaction/process bodies from transit_card_log_20261031_213004.txt.
// Card serial, FCI and holder information are deliberately synthetic/omitted.
const _transactions = [
  '0003000000000000780941310180873820260820165722',
  '0002000000000000780941310605440520260820143845',
  '0001000000000000780941310005705720260819174244',
  '0001000000000003E80240000000000120260814173553',
];
const _balances = [640, 760, 880];
const _cycles = [
  '064131018087389000020003011037120000000078000002F820260820165722305001423050FFFFFFFF000000000000',
  '0641310605440590000200020410320600000000780000037020260820143845305001423050FFFFFFFF000000000000',
  '064131000570579000020000081030210000000078000003E820260819174244305001423050FFFFFFFF000000000000',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReferenceDataController reference;
  late ScanPresentation view;
  const busModes = ['公共汽电车', '公共汽电车', '公共汽电车'];
  const busLines = ['301', '204', '8'];

  setUpAll(() async {
    reference = await openTestReference(
      'trafarch-suzhou-bus-',
      () => rootBundle,
    );
    expect(reference.error, isNull);
    expect(reference.knowledge!.loadIssues, isEmpty);
    view = await _read(reference);
  });

  test('苏州日志4笔交易和3条公交过程记录经真实读卡器保留原始字段', () {
    final card = view.parsedCard!;
    expect(card.info.balanceFen, 640);
    expect(card.info.applicationSerial, '03104830000000000001');
    expect(card.transactions.map((t) => t.rawHex), _transactions);
    expect(card.transactions.map((t) => t.sequence), [3, 2, 1, 1]);
    final cycles = view.cycleProcessTrips;
    expect(cycles, hasLength(3));
    expect(cycles.map((p) => p.rawHex), _cycles);
    expect(cycles.map((p) => p.typeCode), [6, 6, 6]);
    expect(cycles.map((p) => p.appTypeCode), [2, 2, 2]);
    expect(cycles.map((p) => p.cityCode), ['3050', '3050', '3050']);
    expect(cycles.map((p) => p.lineStationCode), [
      '00030110371200',
      '00020410320600',
      '00000810302100',
    ]);
    expect(cycles.map((p) => p.balanceFen), [760, 880, 1000]);
    expect(view.railTransitRecord, isNull);
    expect(view.busTransitRecord, isNull);
    final applications = card.transitProcessRecords.where((p) => p.sfi == 0x1A);
    expect(applications.map((p) => p.recordNumber), [
      for (var i = 1; i <= 18; i++) i,
    ]);
    expect(applications.map((p) => _compact(p.rawHex)), [
      for (var i = 1; i <= 18; i++) toHex(_blankApplication(i)),
    ]);
    expect(
      applications.every((p) => p.railTransit == null && p.busTransit == null),
      isTrue,
    );
  });

  test('苏州公交过程关联0x18后仍保留301、204、8路分类与交易后余额', () {
    final trips = view.analysis!.trips;
    expect(trips, hasLength(4));
    expect(trips.take(3).map((trip) => trip.appTypeName), busModes);
    expect(trips.take(3).map((trip) => trip.resolvedBusLineLabel), busLines);
    expect(trips.take(3).map((trip) => trip.balanceAfterFen), _balances);
    expect(
      trips.take(3).every((trip) => trip.displayProcessKey != null),
      isTrue,
    );
    expect(
      trips.take(3).every((trip) => trip.matchedProcessTrip != null),
      isTrue,
    );
    expect(trips.last.typeName, '充值');
    expect(trips.last.appTypeName, isNull);

    _expectBusJourneys(_journeys(view, reference));
  });

  test('苏州公交经数据库保存与档案JSON编解码后的历史投影保留分类、线路及原文', () async {
    final saved = await _saveAndRestore(view);
    final snapshot = CardSessionSnapshot.decode(saved.encoded)!;
    expect(snapshot.encode(), saved.encoded);
    expect(snapshot.trips.map((trip) => trip.rawHex), _transactions);
    expect(snapshot.processTrips.map((trip) => trip.rawHex), _cycles);
    expect(
      snapshot.trips.take(3).map((trip) => trip.resolvedBusLineLabel),
      busLines,
    );
    expect(snapshot.trips.take(3).map((trip) => trip.appTypeName), busModes);
    expect(
      snapshot.trips.take(3).map((trip) => trip.balanceAfterFen),
      _balances,
    );
    final rawApplications = snapshot.rawEvidence.where(
      (record) =>
          record['kind'] == 'tu_process_record' && record['sfi'] == 0x1A,
    );
    expect(
      rawApplications.map((record) => _compact(record['rawHex'] as String?)),
      [for (var i = 1; i <= 18; i++) toHex(_blankApplication(i))],
    );
    for (final history in [saved.history, saved.restoredHistory]) {
      final originalFields = jsonEncode([
        for (final record in history.records) record.fields,
      ]);
      final projection = projectCapturedTrips(history);
      expect(projection.transactionCount, 4);
      expect(projection.entries, hasLength(4));
      _expectBusJourneys(projection.journeys);
      expect(history.batches.single.decoded.rawJson, saved.encoded);
      expect(savedRecordFields(history), originalFields);
    }
  });

  test('缺少过程信息时不能因苏州发卡地或1.20元金额猜测公交线路', () async {
    final basicOnly = await _read(reference, cycleBodies: const []);
    expect(basicOnly.cycleProcessTrips, isEmpty);
    final trips = basicOnly.analysis!.trips;
    expect(trips.every((trip) => trip.appTypeName == null), isTrue);
    expect(trips.every((trip) => trip.resolvedBusLineLabel == null), isTrue);
    expect(
      _journeys(
        basicOnly,
        reference,
      ).every((journey) => journey.mode == TripModeFilter.other),
      isTrue,
    );
  });
}

void _expectBusJourneys<T>(Iterable<JourneyPresentation<T>> journeys) {
  final bus = journeys.where((journey) => journey.mode == TripModeFilter.bus);
  expect(bus, hasLength(3));
  expect(bus.map((journey) => journey.state), [
    JourneyState.single,
    JourneyState.single,
    JourneyState.single,
  ]);
  expect(bus.map((journey) => journey.events.first.endpoint.line), [
    '301路',
    '204路',
    '8路',
  ]);
  expect(bus.map((journey) => _compact(journey.balanceAfterText)), [
    '¥6.40',
    '¥7.60',
    '¥8.80',
  ]);
  expect(
    journeys.where((journey) => journey.mode == TripModeFilter.other),
    hasLength(1),
  );
}

List<JourneyPresentation<TripEntryInfo>> _journeys(
  ScanPresentation view,
  ReferenceDataController reference,
) {
  final stream = buildTripStream(
    trips: view.analysis!.trips,
    processTrips: view.cycleProcessTrips,
  );
  // All three process observations are represented by their linked 0x18.
  expect(stream, hasLength(4));
  final live = presentJourneyStream(view, reference, stream);
  return projectJourneys(live.events);
}

Future<ScanPresentation> _read(
  ReferenceDataController reference, {
  List<String> cycleBodies = _cycles,
}) async {
  final responses = _responses(cycleBodies: cycleBodies);
  final unit = CommonUnitTu(
    ApduExchange(transceive: (command) async => _response(responses, command)),
  );
  final info = CardInfo();
  final records = <ApduRecord>[];
  expect(await unit.select(info, records), isTrue);
  final card = await unit.read(info, records);
  expect(card, isNotNull);
  return ScanPresentation(TransitReadOutcome(card!), reference.knowledge!);
}

Map<String, List<int>> _responses({List<String> cycleBodies = _cycles}) {
  // Synthetic serial retains only the public Suzhou IIN, never the user's card.
  final public = List<int>.filled(30, 0)
    ..setRange(0, 8, [1, 0x42, 0x30, 0x50, 0xFF, 0xFF, 0xFF, 0xFF])
    ..setRange(8, 10, [2, 1])
    ..setRange(10, 20, fromHex('03104830000000000001'))
    ..setRange(20, 28, fromHex('2026010120991231'));
  final management = List<int>.filled(60, 0)..setRange(6, 8, [0x30, 0x50]);
  return <String, List<int>>{
    '00A40000023F0000': [0x6A, 0x82],
    '00A4040008A00000063201010500': [0x90, 0],
    '00B0950000': [...public, 0x90, 0],
    '00B0960000': [...List<int>.filled(56, 0), 0x90, 0],
    '00B0970000': [...management, 0x90, 0],
    '805C000204': [0, 0, 2, 0x80, 0x90, 0],
    '00B201C500': [0x6A, 0x86],
    for (final (index, raw) in _transactions.indexed)
      '00B2${hexByte(index + 1)}C400': okHex(raw),
    for (var number = 5; number <= 10; number++)
      '00B2${hexByte(number)}C400': [...List<int>.filled(23, 0), 0x90, 0],
    for (var number = 1; number <= 18; number++)
      '00B2${hexByte(number)}D400': [..._blankApplication(number), 0x90, 0],
    '00B201F500': [0x6A, 0x86],
    for (final (index, raw) in cycleBodies.indexed)
      '00B2${hexByte(index + 1)}F400': okHex(raw),
    for (var number = cycleBodies.length + 1; number <= 30; number++)
      '00B2${hexByte(number)}F400': [...List<int>.filled(48, 0), 0x90, 0],
    '00B21FF400': [0x6A, 0x83],
  };
}

// The log's 18 initialized 1A records have a public record header and an empty
// body. Slot 7 is 112 bytes, slot 13 is 30 bytes, and all others are 128 bytes.
List<int> _blankApplication(int number) {
  final length = switch (number) {
    7 => 112,
    13 => 30,
    _ => 128,
  };
  return [0x27, number, length - 3, 1, 1, ...List<int>.filled(length - 5, 0)];
}

List<int> _response(Map<String, List<int>> responses, List<int> command) =>
    responses[toHex(command)] ??
    (command.length > 1 && command[1] == 0xA4
        ? const [0x6A, 0x82]
        : const [0x6A, 0x83]);

Future<SavedJourney> _saveAndRestore(ScanPresentation view) =>
    saveAndRestoreJourney(
      view,
      attempt: 'synthetic-suzhou-capture',
      readAt: DateTime(2026, 10, 31, 21, 29, 58),
      checkStaged: (staged) {
        expect(
          staged.trips.take(3).map((trip) => trip.balanceAfterFen),
          _balances,
        );
      },
    );

String? _compact(String? value) => value?.replaceAll(RegExp(r'\s+'), '');
