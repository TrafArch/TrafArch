import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_benefits.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_journey_merge.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_captures.dart';

void main() {
  test('天津 1E 已完成消费从同一笔原码提取特征，未完成上车不标优惠', () {
    for (final type in [3, 6]) {
      const terminal = '1234567812345678';
      const line = '01000000000000';
      final cycle = TUnionTripRecord(
        typeCode: type,
        appTypeCode: 2,
        terminalId: terminal,
        lineStationCode: line,
        amountFen: 100,
        balanceFen: 300,
        cityCode: '1121',
        time: DateTime(2026, 4, 1, 9),
        rawHex:
            '0$type${terminal}02${line}000000640000012C202604010900001121${'00' * 8}010000000000',
      );
      final snapshot = CardSessionSnapshot(
        context: tunionLocalContext,
        processTrips: [cycle],
      );
      final history = capturedHistory([
        capturedBatch('one', snapshot.encode()),
      ]);
      final observations = <ArchiveJourneyEntry, ArchiveJourneyObservation>{};
      final journey = presentArchiveJourneys(
        history.records,
        batches: history.batches,
        observations: observations,
      ).journeys.single;
      final row = <String, dynamic>{'scene': 'bus'};
      ArchiveBenefits(history.batches)
        ..tunion(row, journey, observations)
        ..apply();
      expect(row['discountEvidence'], type == 6 ? contains('天津') : isNull);
      expect(row['transferEvidence'], isNull);
    }
  });

  test('苏州月累计仅按本批次同月同钱包回推，95 分整数倍及第 15 次不标', () {
    for (final (count, amount, month, expected) in [
      (16, 150, 4, true),
      (15, 150, 4, false),
      (16, 190, 4, false),
      (18, 150, 3, false),
    ]) {
      final snapshot = CardSessionSnapshot(
        context: cnyContext,
        extensions: {
          'applicationEvidence': [
            {
              'appId': 'suzhou_suxin',
              'confirmed': true,
              'payload': {
                'kind': 'read_result',
                'currencyCode': 'CNY',
                'profiles': ['suxin'],
                'observations': {
                  'suxin.statsCount': count,
                  'suxin.discountTime': '2026-0$month-01T09:00:00+08:00',
                },
              },
            },
          ],
        },
      );
      final local = _purse(amount, false);
      final trip = restoreLocalTripRecord(
        local.fields,
        profile: LocalTripProfile.suxin,
      )!;
      final info = describeLocalTrip(
        trip,
        currencySymbol: '¥',
        profile: LocalTripProfile.suxin,
      ).info;
      final row = <String, dynamic>{};
      ArchiveBenefits([capturedBatch('one', snapshot.encode())])
        ..local(row, local, trip, LocalTripProfile.suxin, info)
        ..apply();
      expect(row['monthlyEvidence'], expected ? contains('苏州') : isNull);
    }
  });
  test('深圳通单笔消费校验卡内扣款额，不依据展示文字猜金额', () {
    final local = _purse(150, true);
    final trip = restoreLocalTripRecord(
      local.fields,
      profile: LocalTripProfile.shenzhen,
    )!;
    final info = describeLocalTrip(
      trip,
      currencySymbol: '¥',
      profile: LocalTripProfile.shenzhen,
    ).info;
    for (final verified in [true, false]) {
      final row = <String, dynamic>{};
      if (!verified) trip.balanceDelta = -245;
      ArchiveBenefits([])
        ..local(row, local, trip, LocalTripProfile.shenzhen, info)
        ..apply();
      expect(row['discountEvidence'], verified ? contains('深圳') : isNull);
    }
  });
}

LocalCardHistoryRecord _purse(int amount, bool szt) => LocalCardHistoryRecord(
  cardType: 'localCardTrips',
  batchId: 'one',
  walletCurrencyCode: 'CNY',
  fields: {
    'directory': 'SUXIN.DDF01',
    'recordNumber': 1,
    'fileSelector': 0xc4,
    'posType': 9,
    'balanceDelta': -amount,
    'terminalHex': szt ? '123440123456' : '031234123456',
    'timestamp': DateTime(2026, 4, 1, 9).millisecondsSinceEpoch,
    'rawBody': [
      0,
      1,
      0,
      0,
      0,
      0,
      0,
      0,
      amount,
      9,
      if (szt) ...[0x12, 0x34, 0x40] else ...[3, 0x12, 0x34],
      0x12,
      0x34,
      0x56,
      0x20,
      0x26,
      4,
      1,
      9,
      0,
      0,
    ],
  },
);
