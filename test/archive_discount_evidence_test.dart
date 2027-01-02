import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_benefits.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_discount_evidence.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_journey_merge.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_captures.dart';

Map<String, dynamic> app(String id, Map<String, String> files) => {
  'appId': id,
  'confirmed': true,
  'observations': files,
};
Map<String, String> tu(String city, int kind) => {
  'SFI 0x15': '0200${city}123456780101031047700000000000012024010120291231AABB',
  'SFI 0x17 #1': '${'00' * 6}${city}00020$kind',
  'SFI 0x16': '01${'00' * 54}',
};
void main() {
  test('上海 TU 管理城市填充不抹掉卡型，冲突卡型不猜，卡内累计不依赖门槛', () {
    for (final conflict in [false, true]) {
      final data = ArchiveDiscountEvidence(
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [
              app('tu', {
                ...tu('2900', 1),
                'SFI 0x17 #1': '${'00' * 10}01',
                if (conflict) 'SFI 0x17 #2': '${'00' * 10}02',
                'benefit.sh.11.2': '0124050108330000000000032C010000',
              }),
            ],
          },
        ),
      );
      expect(data.management?.$1, isNull);
      expect(data.management?.$2, conflict ? null : 1);
      expect(data.cardCounters(), {'上海 TU 月累计': '2024年5月 · ¥3.00 · 3 次'});
    }
  });
  test('北京 TU 优先使用本应用 08，有效 03 可回退，不借用其他批次或 DF1001', () {
    String body(String amount) => '${'00' * 9}250615$amount${'00' * 35}';
    for (final (value, expected) in [(body('002AF8'), 11000), ('AB', 12000)]) {
      final data = ArchiveDiscountEvidence(
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [
              app('tu', {...tu('1000', 1), 'benefit.bj.08.1': value}),
              app('mot_bmac', {'SFI 0x03 #1': body('002EE0')}),
            ],
          },
        ),
      );
      expect(data.tuTotal?.amountFen, expected);
      expect(data.localTotal, isNull);
    }
    expect(
      ArchiveDiscountEvidence(
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [
              app('mot_bmac', {'SFI 0x03 #1': body('002EE0')}),
            ],
          },
        ),
      ).tuTotal,
      isNull,
    );
  });
  test('上海辅助侧别同时核对终端末三字节和年月日时分，冲突不视作结算', () {
    const raw = '0003000000000003E80620001102340120240501083300';
    const matching = '01240501083302340100000000000000';
    for (final entry in [true, false]) {
      final data = ArchiveDiscountEvidence(
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [
              app('cu', {
                'benefit.sh.14.5': matching,
                'benefit.sh.11.1': entry
                    ? matching
                    : matching.replaceFirst('023401', '023402'),
              }),
            ],
            'cuProjection': {
              'transactions': [
                {
                  'sfi': 24,
                  'record': {'rawHex': raw},
                },
              ],
            },
          },
        ),
      );
      expect(data.shanghaiSide(true, raw, DateTime.utc(2024, 5, 1, 8, 33)), (
        entry: entry,
        exit: !entry,
      ));
    }
  });
  test('上海辅助游标跳过缺少附加信息的新流水，同秒和同分钟歧义不强配', () {
    const raw = '0003000000000003E80620001102340120240501083300';
    final time = DateTime.utc(2024, 5, 1, 8, 33);
    for (final seconds in ['00', '01']) {
      final data = ArchiveDiscountEvidence(
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [
              app('cu', {
                'benefit.sh.07.1': '28${'00' * 9}01850A210000',
                'benefit.sh.10.2': '01020305010833000000000000000000',
              }),
            ],
            'cuProjection': {
              'transactions': [
                for (final hex in [raw, '0004${raw.substring(4, 44)}$seconds'])
                  {
                    'sfi': 24,
                    'record': {'rawHex': hex},
                  },
              ],
            },
          },
        ),
      );
      expect(data.subtype(true, raw, time), seconds == '00' ? null : 0x28);
      expect(data.matchesStart(true, raw, time), isFalse);
      expect(data.subtype(false, raw, time), isNull);
    }
  });
  test('南京档案按管理文件第 11 字节区分卡型，起算与月累计分开，时间窗不重置', () {
    for (final kind in [1, 2, 3]) {
      TUnionTripRecord cycle(int minute, int amount) {
        final time = DateTime(2026, 4, 1, 9, minute);
        final stamp = civilStamp(time);
        const terminal = '1234567812345678';
        const line = '01000000002000';
        final bus = minute == 0;
        final code = bus ? 2 : 1;
        final raw =
            '06${terminal}0$code$line${amount.toRadixString(16).padLeft(8, '0')}0000012C${stamp}3010${'00' * 14}';
        return TUnionTripRecord(
          typeCode: 6,
          appTypeCode: code,
          terminalId: terminal,
          lineStationCode: line,
          amountFen: amount,
          balanceFen: 300,
          cityCode: '3010',
          time: time,
          rawHex: raw,
        );
      }

      final snapshot = CardSessionSnapshot(
        context: tunionLocalContext,
        cardCityCode: '3010',
        processTrips: [cycle(30, 300), cycle(0, 160)],
        extensions: {
          'applicationEvidence': [
            app('tu', {
              ...tu('3010', kind),
              'benefit.nj.07.1': '00000020260401090000${'00' * 54}',
              'benefit.nj.07.2':
                  '${'00' * 10}20${'00' * 24}202604013E80${'00' * 23}',
            }),
          ],
        },
      );
      final history = capturedHistory([
        capturedBatch('one', snapshot.encode()),
      ]);
      final observations = <ArchiveJourneyEntry, ArchiveJourneyObservation>{};
      final journeys = presentArchiveJourneys(
        history.records,
        batches: history.batches,
        observations: observations,
      ).journeys;
      final benefits = ArchiveBenefits(history.batches);
      final rows = <int, Map<String, dynamic>>{};
      for (final journey in journeys) {
        final minute = journey.events.last.endpoint.time!.minute;
        final row = <String, dynamic>{'scene': minute == 0 ? 'bus' : 'metro'};
        benefits.tunion(row, journey, observations);
        rows[minute] = row;
      }
      benefits.apply();
      expect(
        rows[0]!['discountStartEvidence'],
        kind < 3 ? contains('南京') : isNull,
      );
      expect(rows[0]!['discountEvidence'], isNull);
      expect(rows[30]!['monthlyEvidence'], kind == 1 ? contains('南京') : isNull);
      expect(
        rows[30]!['discountEvidence'],
        kind < 3 ? contains('90 分钟') : isNull,
      );
    }
  });
}
