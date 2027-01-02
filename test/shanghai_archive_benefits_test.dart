import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_benefits.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_journey_merge.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/cu_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_file_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';

import 'support/archive_captures.dart';
import 'support/hex_fixture.dart';

const _metro = '0003000000000000000920001102340120240501083300';
const _bus = '0002000000000000C80620000102340220240501083000';
const _files = {
  'benefit.sh.07.1': '2600000000000000000001850A210000',
  'benefit.sh.07.2': '0100000000000000000001850A1E0000',
  'benefit.sh.11.2': '012405010833023401000001581B0000',
};
Map<String, dynamic> _app(String id, Map<String, String> files) => {
  'appId': id,
  'confirmed': true,
  'observations': {
    if (id == 'tu')
      'SFI 0x15':
          '02002900123456780101031047700000000000012024010120291231AABB',
    ...files,
  },
};

String _tu(Map<String, String> files, {bool bus = true}) => CardSessionSnapshot(
  context: tunionLocalContext,
  cardCityCode: '2900',
  trips: [
    for (final raw in [_metro, if (bus) _bus])
      TransitTrip(
        rawHex: raw,
        sequence: raw == _metro ? 3 : 2,
        amountFen: raw == _metro ? 0 : 200,
        terminalId: raw.substring(20, 32),
        time: DateTime(2024, 5, 1, 8, raw == _metro ? 33 : 30),
        isConsume: true,
        overdraftLimitFen: 0,
        isCompositeConsume: raw == _metro,
        typeName: raw == _metro ? '复合消费' : '消费',
      ),
  ],
  extensions: {
    'applicationEvidence': [_app('tu', files)],
  },
).encode();

void main() {
  test('上海 TU18 重读保留同批单笔优惠与换乘，不以无 1E 的短流水回推月累计', () {
    for (final together in [true, false]) {
      final history = capturedHistory([
        capturedBatch('old', _tu({})),
        capturedBatch('new', _tu(_files, bus: together)),
      ]);
      final observations = <ArchiveJourneyEntry, ArchiveJourneyObservation>{};
      final projection = presentArchiveJourneys(
        history.records,
        batches: history.batches,
        observations: observations,
      );
      final benefits = ArchiveBenefits(history.batches);
      final rows = <int, Map<String, dynamic>>{};
      for (final journey in projection.journeys) {
        final minute = journey.events.first.endpoint.time!.minute;
        final row = <String, dynamic>{};
        if (minute == 33) {
          expect(projection.repeatedTransactionSources(journey), isNotEmpty);
        }
        benefits.tunion(row, journey, observations);
        rows[minute] = row;
      }
      benefits.apply();
      expect(rows[33]!['scene'], 'metro');
      expect(rows[33]!['discountEvidence'], contains('0x26'));
      expect(rows[33]!['monthlyEvidence'], isNull);
      expect(
        rows[33]!['transferEvidence'],
        together ? contains('3 分钟') : isNull,
      );
    }
  });

  test('上海 CU 零元需同批确认出站才作为结算，不把进站当换乘', () {
    for (final side in ['11.2', '11.1', 'none']) {
      final files = {..._files}..remove('benefit.sh.11.2');
      if (side != 'none') {
        files['benefit.sh.$side'] = _files['benefit.sh.11.2']!;
      }
      final captured = captureCuProjection([
        for (final raw in [_metro, _bus])
          CuTransactionView(
            record: CityUnionFileParser.parseWalletRecord(
              0x18,
              fromHex(raw),
              kind: CityUnionTransactionKind.consumption,
              recordNumber: raw == _metro ? 1 : 2,
            ),
            transactionTime: DateTime.utc(
              2024,
              5,
              1,
              0,
              raw == _metro ? 33 : 30,
            ),
            carrier: raw == _metro ? 2 : 1,
            regionCode: '2000',
            location: ReferenceMatch(ReferenceMatchStatus.unknown, []),
          ),
      ]);
      final snapshot = CardSessionSnapshot(
        context: const ArchiveContext(
          systemId: 'city_union',
          currencyCode: 'CNY',
          minorUnitDigits: 2,
        ),
        cardCityCode: '2000',
        extensions: {
          'cuProjection': captured,
          'applicationEvidence': [_app('cu', files)],
        },
      );
      final history = capturedHistory([
        capturedBatch('one', snapshot.encode()),
      ]);
      final projection = projectCuArchive(history);
      final cny = projection.transactionsInCnyFen(history.batches);
      final entries = describeCuTrips(
        projection.transactions,
        amountsInFen: cny,
      );
      final sources = Map.fromIterables(entries, projection.transactions);
      final benefits = ArchiveBenefits(history.batches);
      final rows = <int, Map<String, dynamic>>{};
      for (final journey in projectJourneys(
        entries.map((entry) => entry.journeyEvent!.withPayload(entry)),
      )) {
        final row = <String, dynamic>{};
        benefits.cityUnion(row, journey, projection, sources, cny);
        rows[journey.events.last.endpoint.time!.minute] = row;
      }
      benefits.apply();
      expect(
        rows[33]!['discountEvidence'],
        side == '11.2' ? contains('0x26') : isNull,
      );
      expect(
        rows[33]!['transferEvidence'],
        side == '11.2' ? contains('3 分钟') : isNull,
      );
    }
  });
}
