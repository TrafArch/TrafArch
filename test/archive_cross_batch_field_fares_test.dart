import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';

import 'support/archive_captures.dart';
import 'support/archive_field_round_trip.dart';

void main() {
  final moment = DateTime.utc(2026, 10, 2, 8);
  const terminal = '000102030405';
  const applicationRaw = '01020304';
  final rail = TransitRecord(
    statusCode: 2,
    exitTime: moment,
    exitAmountFen: 300,
    exitTerminalId: terminal,
    rawHex: applicationRaw,
  );
  final debit = TransitTrip(
    time: moment,
    amountFen: 300,
    overdraftLimitFen: 0,
    isConsume: true,
    typeName: '消费',
    rideStatusName: '出站',
    terminalId: terminal,
    sequence: 1,
    displayApplicationKey: tunionDisplayKey(
      '1A-rail-false',
      moment,
      terminal,
      applicationRaw,
    ),
  );
  String snapshot(int count, bool withRail) => CardSessionSnapshot(
    context: tunionContext,
    rails: [if (withRail) rail],
    trips: [for (var i = 0; i < count; i++) debit],
  ).encode();
  test('钱包流水已滚出时同一出站记录回导只计一次', () async {
    final complete = await reimportArchiveFields(snapshot(1, true));
    final rolled = await reimportArchiveFields(
      snapshot(0, true),
      previousSnapshots: [snapshot(1, true)],
    );
    final original = projectGalleryArchiveSpending(complete);
    final repeat = projectGalleryArchiveSpending(rolled);
    expect(original.total, 300);
    expect(repeat.total, 300, reason: rolled.importedRecords.toString());
    final reread = rolled.importedRecords.singleWhere(
      (r) => r['source'] == 'TU 0x1A',
    );
    expect(reread['amount_raw'], '300');
    expect(reread['amount'], isNull);
  });
  test('省略时间列时勾选来源或类型不会丢失确证车费', () async {
    for (final source in [false, true]) {
      for (final type in [false, true]) {
        final h = await reimportArchiveFields(
          snapshot(0, true),
          fields: {
            ArchiveExportField.amount,
            ArchiveExportField.currency,
            if (source) ArchiveExportField.source,
            if (type) ArchiveExportField.recordType,
          },
        );
        expect(
          projectGalleryArchiveSpending(h).total,
          300,
          reason: h.importedRecords.toString(),
        );
      }
    }
  });
  for (final bus in [false, true]) {
    test('异日同终端的进站不能覆盖同秒同额的出站扣款 公交=$bus', () async {
      const pos = '0000300089000340';
      final entry = moment.subtract(const Duration(hours: 1));
      final cycle = TUnionTripRecord(
        typeCode: 3,
        terminalId: pos,
        appTypeCode: bus ? 2 : 1,
        lineStationCode: '90020031000000',
        amountFen: 0,
        balanceFen: 5340,
        time: moment.subtract(const Duration(days: 1)),
        cityCode: '3910',
      );
      final railExit = TransitRecord(
        statusCode: 2,
        entryTime: entry,
        exitTime: moment,
        exitCityCode: '3910',
        exitTerminalId: pos,
        exitAmountFen: 300,
        rawHex: applicationRaw,
      );
      final busExit = BusTransitRecord(
        statusCode: 2,
        entryTime: entry,
        exitTime: moment,
        exitCityCode: '3910',
        exitTerminalId: pos,
        transactionAmountFen: 300,
        rawHex: applicationRaw,
      );
      final parsed = ParsedCard(
        parserName: 'TU',
        info: const TUnionCardInfo(),
        transactions: [
          TUnionTransaction(
            sequence: 1,
            rawType: 9,
            time: moment,
            terminalId: '300089000340',
            amountFen: 300,
            overdraftLimitFen: 0,
          ),
        ],
        transitProcessRecords: [
          TUnionProcessRecord(
            sfi: 0x1E,
            recordNumber: 1,
            recordName: '循环记录',
            raw: const [],
            trip: cycle,
          ),
          TUnionProcessRecord(
            sfi: 0x1A,
            recordNumber: bus ? 2 : 1,
            recordName: '应用记录',
            raw: const [],
            railTransit: bus ? null : railExit,
            busTransit: bus ? busExit : null,
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final trip = AnalysisEngine(KnowledgeBase.empty())
          .analyze(parsed)
          .trips
          .single;
      final capture = CardSessionSnapshot(
        context: tunionContext,
        trips: [trip],
        processTrips: [cycle],
        rails: [if (!bus) railExit],
        buses: [if (bus) busExit],
      ).encode();
      ArchiveHistoryResult project(String payload) {
        final batches = [capturedBatch('test', payload)];
        return capturedHistory(batches);
      }

      final original = project(capture);
      expect(projectGalleryArchiveSpending(original).total, 300);
      expect(trip.isEntry, isFalse);
      expect(trip.rideStatusName, bus ? '下车' : '出站');
      expect(trip.matchedProcessTrip, isNull);
      expect(trip.displayProcessKey, isNull);
      expect(trip.displayApplicationKey, isNotNull);
      final restored = await reimportArchiveFields(capture);
      expect(projectGalleryArchiveSpending(restored).total, 300);

      // Older versions kept the POS-only direction on the wallet operation.
      final old = jsonDecode(capture);
      final wallet = old['trips'][0];
      wallet['isEntry'] = true;
      wallet['rideStatusName'] = bus ? '上车' : '进站';
      wallet['displayProcessKey'] = cycleDisplayKey(cycle);
      final legacy = jsonEncode(old);
      final saved = project(legacy);
      expect(projectGalleryArchiveSpending(saved).total, 300);
      final transaction = saved.records.singleWhere(
        (r) => r.kind == ArchiveRecordKind.transaction,
      );
      expect(transaction.fields['isEntry'], isFalse);
      expect(transaction.fields['rideStatusName'], bus ? '下车' : '出站');
      expect(saved.batches.single.decoded.rawJson, legacy);
      expect(
        saved.batches.single.decoded.snapshot!.trips.single.isEntry,
        isTrue,
      );
      final reimported = await reimportArchiveFields(legacy);
      expect(projectGalleryArchiveSpending(reimported).total, 300);
      final again = await reimportArchiveFields(
        capture,
        previousSnapshots: [legacy],
      );
      expect(projectGalleryArchiveSpending(again).total, 300);

      void expectUnchanged() {
        final record = project(jsonEncode(old)).records
            .singleWhere((r) => r.kind == ArchiveRecordKind.transaction);
        expect(record.fields['isEntry'], isTrue);
      }

      for (final missing in [
        'displayProcessKey',
        'displayApplicationKey',
        'capturedTimes',
      ]) {
        final savedValue = wallet.remove(missing);
        expectUnchanged();
        wallet[missing] = savedValue;
      }
      old['cycle'].add(old['cycle'].first);
      expectUnchanged();
      old['cycle'].removeLast();
      wallet['terminalId'] = '999999999999';
      expectUnchanged();
      wallet['terminalId'] = '300089000340';
      wallet['amountFen'] = 301;
      expectUnchanged();
    });
  }

  for (final price in [200, 300]) {
    final cycle = TUnionTripRecord(
      typeCode: 6,
      terminalId: '0000300089000340',
      appTypeCode: 2,
      lineStationCode: '00010002000300',
      amountFen: 200,
      balanceFen: 9000,
      time: moment.subtract(const Duration(days: 1)),
    );
    final wallet = TransitTrip(
      sequence: 2,
      time: moment,
      terminalId: '300089000340',
      amountFen: price,
      overdraftLimitFen: 0,
      isConsume: true,
      typeName: '消费',
      appTypeName: '公共汽电车',
      rideStatusName: '单次消费',
      displayProcessKey: cycleDisplayKey(cycle),
    );
    String capture(bool hasWallet) {
      final payload = CardSessionSnapshot(
        context: tunionContext,
        processTrips: [cycle],
        trips: [if (hasWallet) wallet],
      ).encode();
      if (price == 200) return payload;
      // Same UTC day, different dates on the card.
      final data = jsonDecode(payload);
      void offsetClock(Map row, String civil) {
        row['time'] = DateTime.parse(civil).millisecondsSinceEpoch;
        row['capturedTimes']['time'] = {
          'civil': civil,
          'conversionOffsetMinutes': 480,
        };
      }

      offsetClock(data['cycle'][0], '2026-10-01T16:00:00+08:00');
      if (hasWallet) {
        offsetClock(data['trips'][0], '2026-10-02T01:00:00+08:00');
      }
      return jsonEncode(data);
    }

    void setClock(Map row, String civil) {
      row['capturedTimes']['time'] = {
        'civil': civil,
        'basis': 'parser-local-unverified',
      };
    }

    if (price == 300) {
      for (final (name, walletClock, cycleClock) in [
        ('过程时钟越界', null, '2026-10-01T25:00:00'),
        ('钱包时钟越界', '2026-10-02T01:60:00', null),
        ('两侧时钟越界', '2026-10-02T01:60:00', '2026-10-01T08:00:60'),
      ]) {
        test('同终端异日扣款在$name时仍分别入账', () async {
          final data = jsonDecode(capture(true));
          if (walletClock != null) setClock(data['trips'][0], walletClock);
          if (cycleClock != null) setClock(data['cycle'][0], cycleClock);
          final raw = jsonEncode(data);
          final original = capturedHistory([capturedBatch('first', raw)]);
          final restored = await reimportArchiveFields(raw);
          final summaries = [
            for (final history in [original, restored])
              projectGalleryArchiveSpending(history),
          ];
          expect(summaries.map((s) => s.total), [500, 500]);
          for (final stats in summaries) {
            expect(stats.daily, {
              DateTime.utc(2026, 10, 1): 200,
              DateTime.utc(2026, 10, 2): 300,
            });
            for (final entry in stats.entries) {
              if ((entry.amount == 200 ? cycleClock : walletClock) != null) {
                expect(entry.record['time'], isNull);
              }
            }
          }
          expect(
            restored.importedRecords.map((row) => row['source']),
            unorderedEquals(['TU 0x18', 'TU 0x1E']),
          );
        });
      }
      test('同日或日期未核实时沿用已存展示关联，不根据日期新增关联', () async {
        for (final (civil, linked, total) in [
          ('2026-10-02T25:00:00', true, 300),
          (null, true, 300),
          ('2026-02-30T25:00:00', true, 300),
          ('2026-10-01T25:00:00Z', true, 300),
          ('2026-10-02T25:00:00', false, 500),
        ]) {
          final data = jsonDecode(capture(true));
          if (civil == null) {
            data['cycle'][0].remove('capturedTimes');
          } else {
            setClock(data['cycle'][0], civil);
          }
          if (!linked) data['trips'][0].remove('displayProcessKey');
          final raw = jsonEncode(data);
          for (final history in [
            capturedHistory([capturedBatch('first', raw)]),
            await reimportArchiveFields(raw),
          ]) {
            expect(projectGalleryArchiveSpending(history).total, total);
          }
        }
      });
    } else {
      test('同终端同额同时间戳但卡内日冲突，钱包滚出后不抵消 1E 扣款', () async {
        final first = jsonDecode(capture(true));
        setClock(first['cycle'][0], '2026-10-02T25:00:00');
        first['trips'][0]['time'] = cycle.time.millisecondsSinceEpoch;
        first['trips'][0]['capturedTimes']['time']['civil'] = cycle.time
            .toIso8601String();
        final raw = jsonEncode(first);
        first['trips'] = [];
        final repeat = jsonEncode(first);
        final original = capturedHistory([
          capturedBatch('repeat', repeat, readAt: 2),
          capturedBatch('first', raw),
        ]);
        final restored = await reimportArchiveFields(
          repeat,
          previousSnapshots: [raw],
        );
        final summaries = [
          for (final history in [original, restored])
            projectGalleryArchiveSpending(history),
        ];
        expect(summaries.map((s) => s.total), [400, 400]);
        for (final stats in summaries) {
          expect(stats.daily, {
            DateTime.utc(2026, 10, 1): 200,
            DateTime.utc(2026, 10, 2): 200,
          });
        }
      });
    }

    test('同终端跨日的 1E 独立扣款不被钱包展示关联吞掉，钱包 $price 分', () async {
      for (final reread in [false, true]) {
        final batches = [
          for (final (i, payload) in [
            if (reread) capture(false),
            capture(true),
          ].indexed)
            capturedBatch('capture-$i', payload, readAt: 2 - i),
        ];
        final original = capturedHistory(batches);
        final restored = await reimportArchiveFields(
          capture(!reread),
          previousSnapshots: [if (reread) capture(true)],
        );
        for (final history in [original, restored]) {
          final stats = projectGalleryArchiveSpending(history);
          expect(
            stats.total,
            price + 200,
            reason: 'reread=$reread, restored=${history == restored}',
          );
          expect(
            stats.entries.map((e) => (e.date?.day, e.amount)),
            unorderedEquals([(1, 200), (2, price)]),
          );
          // Field-only "单次消费" preserves the debit, not a verified mode.
          expect(stats.rideCount, history == original ? 2 : 0);
        }
        expect(
          restored.importedRecords.map((row) => row['record_type']),
          everyElement('单次消费'),
        );
        expect(
          restored.importedRecords.map((row) => row['source']),
          unorderedEquals(['TU 0x18', 'TU 0x1E']),
        );
      }
      expect(
        buildTripStream(trips: [wallet], processTrips: [cycle]),
        hasLength(2),
      );
    });
  }

  test('同终端跨日的展示关联不能抵消另一天的出站扣款', () async {
    final older = jsonDecode(snapshot(1, true));
    final trip = older['trips'][0];
    final nextDay = moment.add(const Duration(days: 1));
    trip['time'] = nextDay.millisecondsSinceEpoch;
    trip['capturedTimes']['time']['civil'] = nextDay.toIso8601String();
    for (final reread in [false, true]) {
      final batches = [
        for (final (i, payload) in [
          if (reread) snapshot(0, true),
          jsonEncode(older),
        ].indexed)
          capturedBatch('capture-$i', payload, readAt: 2 - i),
      ];
      final original = capturedHistory(batches);
      expect(projectGalleryArchiveSpending(original).total, 600);
      final history = await reimportArchiveFields(
        reread ? snapshot(0, true) : jsonEncode(older),
        previousSnapshots: [if (reread) jsonEncode(older)],
      );
      final rows = history.importedRecords;
      expect(rows.map((row) => row['amount']), everyElement('-3.00'));
      expect(projectGalleryArchiveSpending(history).total, 600);
      expect(
        rows.singleWhere((row) => row['source'] == 'TU 0x1A')['exit_time'],
        moment.toIso8601String(),
      );
    }
  });
  test('同次同刻的出站和钱包金额有冲突时，字段回导保留两个原始金额', () async {
    for (final walletFen in [0, 400, 300]) {
      final data = jsonDecode(snapshot(1, true));
      data['trips'][0]['amountFen'] = walletFen;
      final history = await reimportArchiveFields(jsonEncode(data));
      final rows = history.importedRecords;
      if (walletFen == 300) {
        expect(rows.single['source'], 'TU 0x18 + 0x1A');
        expect(rows.single['amount_raw'], '300');
      } else {
        expect(
          {for (final row in rows) row['source']: row['amount_raw']},
          {'TU 0x18': '$walletFen', 'TU 0x1A': '300'},
        );
      }
    }
  });
  test('不同金额或钱包的旧记录保留各自扣款和原始依据', () async {
    for (final mismatch in ['amount', 'wallet']) {
      final old = jsonDecode(snapshot(1, true));
      if (mismatch == 'amount') {
        old['trips'][0]['amountFen'] = 400;
      } else {
        old['context']['applicationId'] = 'other-wallet';
      }
      final history = await reimportArchiveFields(
        snapshot(0, true),
        previousSnapshots: [jsonEncode(old)],
      );
      expect(
        projectGalleryArchiveSpending(history).total,
        mismatch == 'amount' ? 700 : 600,
      );
      final separate = history.importedRecords.singleWhere(
        (r) => r['source'] == 'TU 0x1A',
      );
      expect(separate['amount'], '-3.00');
      expect(separate['amount_raw'], '300');
    }
  });
  test('旧批次中两笔钱包流水争用同一出站证据时保留独立观察', () async {
    final older = jsonDecode(snapshot(2, true));
    older['trips'][1]['sequence'] = 2;
    final history = await reimportArchiveFields(
      snapshot(0, true),
      previousSnapshots: [jsonEncode(older)],
    );
    final row = history.importedRecords.singleWhere(
      (r) => r['source'] == 'TU 0x1A',
    );
    expect(row['amount_raw'], '300');
    expect(row['amount'], '-3.00');
  });
}
