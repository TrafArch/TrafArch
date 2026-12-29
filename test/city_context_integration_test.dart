import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_record_context.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';

import 'support/reference_stations.dart';
import 'support/reference_trip.dart';

void main() {
  test('source city aliases only rewrite the derived acquirer city', () {
    expect(normalizeTunionAcquirerCity('1160'), '2220');
    expect(normalizeTunionAcquirerCity('2140'), '3020');
    expect(normalizeTunionAcquirerCity('6500'), '7310');
    expect(normalizeTunionAcquirerCity('7100'), '7910');
    expect(normalizeTunionAcquirerCity('5230', rawCity36: 5930), '6020');
    expect(normalizeTunionAcquirerCity('5230', rawCity36: 5929), '5230');
    expect(normalizeTunionAcquirerCity('3910'), '3910');
    expect(normalizeTunionAcquirerCity(null), isNull);
  });

  test('paired rail normalizes the source Dalian city alias before lookup', () {
    final time = DateTime(2026, 10, 20, 12);
    final knowledge = KnowledgeBase.fromJsonStrings(
      stationCodes: stationIndex(
        'source alias regression',
        '2220',
        '22200801',
        line: '12号线',
        station: '河口',
      ),
    );
    final card = referenceCycle(
      'source alias regression',
      time,
      city: '1160',
      field: '08010000000000',
      app: 1,
    );
    final trip = AnalysisEngine(knowledge).analyze(card).trips.single;
    expect(trip.stationLabel, '河口');
    expect(trip.cityCode, '2220');
    expect(trip.matchedProcessTrip!.cityCode, '1160');
  });
  // Literal route/date boundary from the original Shanghai m764r branch.
  // These are synthetic transaction records, not newly captured card data.
  for (final (epoch, label) in [
    (1572033599999, '835'),
    (1572033600000, '71 T2'),
  ]) {
    test('paired Shanghai bus keeps transaction date $epoch -> $label', () {
      final time = DateTime.fromMillisecondsSinceEpoch(epoch);
      final card = referenceCycle(
        'synthetic city integration',
        time,
        city: '2900',
        field: '08350000000000',
        app: 2,
      );
      final trip = AnalysisEngine(KnowledgeBase.empty())
          .analyze(card)
          .trips
          .single;
      expect(trip.lineLabel, label);
      expect(trip.cityCode, '2900');
      expect(trip.matchedProcessTrip?.lineStationCode, '08350000000000');
    });
  }

  test('unknown industry cannot run rail matching', () {
    final raw = List<int>.filled(48, 0, growable: true)
      ..[0] = 6
      ..[8] = 1
      ..[9] =
          0xFE // Unknown industry with an otherwise valid rail-like position.
      ..[10] = 8
      ..[11] = 1
      ..[20] = 100
      ..setRange(25, 30, [0x20, 0x26, 0x10, 0x20, 0x12])
      ..setRange(32, 34, [0x22, 0x20]);
    final record = const TUnionProcessParser().parseCycleTrip(raw)!;
    expect(record.appTypeLabel, isNull);
    // An absent label must remain unknown even if the field resembles a rail key.
    expect(record.isCityRail, isFalse);
    expect(record.rawHex, isNotNull);
  });

  test(
    'paired 1A rail uses the same full station and line as its own card',
    () {
      final time = DateTime(2026, 10, 20, 12);
      final knowledge = KnowledgeBase.fromJsonStrings(
        stationCodes: stationIndex(
          'synthetic rail regression',
          '1000',
          '100000050102',
          line: 'test line',
          station: 'full station',
        ),
      );
      final result = AnalysisEngine(knowledge).analyze(
        referenceCard(
          'synthetic 1A',
          time,
          amountFen: 0,
          process: TUnionProcessRecord(
            sfi: 0x1A,
            recordNumber: 1,
            recordName: 'synthetic rail',
            raw: const [],
            railTransit: TransitRecord(
              statusCode: 1,
              entryCityCode: '1000',
              entryStationId: '0000000000000102',
              entryLineCode: 5,
              entryTime: time,
              entryAmountFen: 0,
            ),
          ),
        ),
      );
      final trip = result.trips.single;
      expect(trip.stationLabel, 'full station');
      expect(trip.lineLabel, 'test line');
      expect(trip.stationConfidence, StationMatchConfidence.exact);
      expect(trip.cityCode, '1000');
    },
  );
}
