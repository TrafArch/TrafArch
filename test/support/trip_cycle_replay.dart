import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_application_display.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_journey_adapter.dart';
import 'package:transit_card_analyzer/features/trips/trip_presentation_context.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';

import 'hex_fixture.dart';

List<TUnionProcessRecord> parseReportedCycles(Map<int, String> hex) => [
  for (final entry in hex.entries)
    TUnionProcessRecord(
      sfi: 0x1E,
      recordNumber: entry.key,
      recordName: '循环记录${entry.key}',
      raw: fromHex(entry.value),
      trip: const TUnionProcessParser().parseCycleTrip(fromHex(entry.value)),
    ),
];

List<JourneyEvent<TripEntryInfo>> liveCycleEvents(
  List<TUnionProcessRecord> records,
  TripPresentationContext display,
  Map<TUnionTripRecord, Map<String, int>> positions,
) => [
  for (final source in records)
    describeJourneyEvent(
      ProcessTripEntry(source.trip!),
      display,
      describeTripEntry(ProcessTripEntry(source.trip!), display, remote: false),
      processPositions: positions[source.trip!]!,
    ),
];

List<ArchiveHistoryRecord> savedCycleRecords(
  ReferenceDataController reference,
  List<TUnionProcessRecord> records, {
  required String capture,
  required int version,
  bool restoreFields = false,
  void Function(List<TUnionProcessRecord>)? checkRaw,
}) {
  const context = ArchiveContext(
    systemId: 'TU',
    applicationId: 'A000000632010105',
    currencyCode: 'CNY',
    minorUnitDigits: 2,
    clockBasis: 'captured-local',
    timeZoneOffsetMinutes: 480,
  );
  final snapshot = CardSessionSnapshot(
    context: context,
    processTrips: [for (final record in records) record.trip!],
  );
  final encoded = snapshot.encode();
  final restored = CardSessionSnapshot.decode(encoded)!;
  expect(restored.encode(), encoded);
  checkRaw?.call(records);
  final cycle =
      (jsonDecode(restored.encode()) as Map<String, dynamic>)['cycle'] as List;
  return [
    for (var i = 0; i < records.length; i++)
      ArchiveHistoryRecord(
        kind: ArchiveRecordKind.process,
        fields: _jsonFields({
          ...Map<String, dynamic>.from(cycle[i] as Map),
          'capturedDisplay': captureProcessDisplay(
            reference.knowledge!,
            records[i].trip!,
          ),
        }, restore: restoreFields),
        context: context,
        cardCityCode: '3370',
        sources: [
          ArchiveRecordSource(capture, 'cycle[$i]', version, {
            'record': {
              'sfi': 0x1E,
              'recordNumber': records[i].recordNumber,
              'recordNumberIsReliable': true,
              'rawHex': records[i].trip!.rawHex,
            },
          }),
        ],
      ),
  ];
}

Map<String, dynamic> _jsonFields(
  Map<String, dynamic> fields, {
  required bool restore,
}) => restore
    ? Map<String, dynamic>.from(jsonDecode(jsonEncode(fields)) as Map)
    : fields;
