import 'dart:collection';
import 'dart:convert';

import 'package:flutter/widgets.dart' show Size, SizedBox, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_record_count.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_import.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_location.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_journey_merge.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/features/expert/recovered_process_evidence.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/balance_interpretation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_card_presentation.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';

import 'support/archive_captures.dart';
import 'support/archive_field_round_trip.dart';
import 'support/archive_fixtures.dart';
import 'support/gallery_actions.dart';
import 'support/gallery_async.dart';
import 'support/gallery_view.dart';
import 'support/hex_fixture.dart';
import 'support/test_app.dart';
import 'support/test_database.dart';

typedef _Journey = JourneyPresentation<TripCardPresentation<ArchiveRecordKind>>;

void main() {
  test('单次投影保留同批重复槽位、跨批不同名称和每个来源的独立证据', () {
    CardReadBatch batch(int n, String label) {
      final raw = jsonDecode(
        _snapshot(
          processes: [_cycle(entry: false), _cycle(entry: false)],
          marker: 'read-$n',
        ),
      ) as Map<String, dynamic>;
      for (final item in raw['cycle'] as List) {
        item['capturedDisplay'] = {'station': label};
      }
      return CardReadBatch(
        id: 'batch-$n',
        cardId: 'card',
        cardFingerprint: 'test:card',
        readAt: n,
        parseVersion: 12,
        payloadJson: jsonEncode(raw),
      );
    }

    final prepared = ArchiveBatchRecords();
    final history = ArchiveHistory.project(
      ArchiveRows(
        card: const SavedCard(
          id: 'card',
          cardFingerprint: 'test:card',
          cardType: 'china_tunion',
          identificationSource: 'test',
          createdAt: 1,
          updatedAt: 2,
        ),
        batches: [batch(1, '原站名'), batch(2, '新站名')],
      ),
      batchRecords: prepared,
    );
    final merged = history.records.single;
    expect(merged.sources, hasLength(4));
    expect(merged.capturedDisplay('station'), '新站名');
    for (final capture in history.batches) {
      final slots = prepared[capture]!;
      expect(slots.map((row) => row.sources.single.path), [
        'cycle[0]',
        'cycle[1]',
      ]);
      for (final row in slots) {
        expect(row.sources.single.batchId, capture.id);
        expect(merged.sources, contains(same(row.sources.single)));
        expect(
          row.capturedDisplay('station'),
          capture.readAt == 2 ? '新站名' : '原站名',
        );
      }
    }
    final journeys = presentArchiveJourneys(
      history.records,
      batches: history.batches,
      batchRecords: prepared,
    ).journeys;
    expect(journeys, hasLength(4), reason: '同批相同原文的两个槽不建立唯一跨批配对');
  });

  test('旧轨道快照仅在完整标准区确实为空且两端均无时刻时排除误报', () {
    final blank = '27017D${'00' * 11}${'FF' * 85}${'01' * 29}';
    for (final (raw, at, expected) in [
      (blank, null, 0),
      (blank, DateTime.utc(2025, 12, 1), 1),
      (blank.substring(0, 196), null, 1),
      (blank.replaceRange(2, 4, '02'), null, 1),
      (blank.replaceRange(30, 32, '10'), null, 1),
    ]) {
      final payload = _snapshot(
        marker: 'rail-padding',
        rails: [
          TransitRecord(
            statusCode: 0xFF,
            rawHex: raw,
            entryTime: at,
            entryAmountFen: 0xFFFFFFFF,
          ),
        ],
      );
      final history = _history([payload]);
      expect(history.records, hasLength(expected));
      expect(projectArchiveRecords([history]), hasLength(expected));
      expect(history.batches.single.decoded.snapshot!.encode(), payload);
    }
  });

  test('泉城通旧档案多次捕获的空白公交槽只保留原始证据 (#153)', () {
    final body = '${'00' * 81}AB869AD43230305A${'00' * 25}';
    final slot = '27027D0101${'00' * 9}$body';
    final payloads = [
      for (final missingTime in [null, 0])
        jsonEncode({
          'v': 3,
          'parseVersion': 12,
          'context': _context.toJson(),
          'trips': [],
          'rails': [],
          'cycle': [],
          'buses': [
            {
              'status': 0,
              'rawHex': body,
              'hasRecordHeader': true,
              'entryTime': missingTime,
              'exitTime': missingTime,
              'amountFen': 2258293810,
              'mileage': 12336,
            },
          ],
          'rawEvidence': [
            {
              'kind': 'tu_process_record',
              'sfi': 0x1A,
              'recordNumber': 2,
              'rawHex': slot,
            },
          ],
        }),
    ];
    final history = _history(payloads);
    expect(_journeys(history), isEmpty);
    expect(history.records, isEmpty);
    expect(projectArchiveRecords([history]), isEmpty);
    for (final batch in history.batches) {
      final restored = recoveredProcessEvidence(
        batch.decoded.snapshot,
        null,
        includeShanghaiOverdraft: false,
      ).records.single;
      expect(toHex(restored.raw), slot);
      expect(restored.busTransit, isNull);
      expect(batch.issues, isEmpty);
    }
    expectPreservedCaptures(history, payloads, '[]');
  });

  test('旧公交记录保留有效终端、可核实的零时刻及原文不足的记录', () {
    final tail = '${'00' * 7}000000C80003';
    final noStops = '${'00' * 75}$tail';
    final history = _history([
      CardSessionSnapshot(
        parseVersion: 12,
        context: _context,
        buses: [
          for (final raw in [noStops, '${'00' * 74}01$tail', 'CAFE', null])
            BusTransitRecord(
              statusCode: 0,
              rawHex: raw,
              transactionAmountFen: 200,
              mileage: 3,
            ),
          BusTransitRecord(
            statusCode: 0,
            rawHex: noStops,
            exitTime: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
            transactionAmountFen: 200,
            mileage: 3,
          ),
        ],
      ).encode(),
    ]);
    expect(
      history.records.map((r) => r.sources.single.path),
      unorderedEquals(['buses[1]', 'buses[2]', 'buses[3]', 'buses[4]']),
    );
  });

  test('重复证据按规范化原文筛选，仍逐笔保留来源、金额差异和未知字段', () {
    final history = _history([
      for (var i = 0; i < 6; i++)
        _snapshot(
          trips: [
            _trip(entry: true, balance: i == 3 ? 9800 : 9700),
            if (i == 0) _trip(entry: false),
          ],
          marker: 'read-$i',
        ),
    ]);
    final input = <ArchiveJourneyEntry, ArchiveHistoryRecord>{};
    for (final batch in history.batches) {
      for (final record in ArchiveHistory.projectRecords([batch])) {
        final raw = record.fields['rawHex'] as String;
        final row = ArchiveHistoryRecord(
          kind: record.kind,
          fields: {
            ...record.fields,
            if (batch.id == 'read-1') 'rawHex': ' ${raw.toLowerCase()} ',
            if (batch.id == 'read-2') 'extra': {'v': 1},
            // Ignored annotations can hold out-of-range numbers from JSON.
            if (batch.id == 'read-4') 'capturedDisplay': {'x': double.infinity},
          },
          context: record.context,
          sources: record.sources,
          cardCityCode: record.cardCityCode,
        );
        input[presentArchiveTrips([row]).entries.single] = row;
      }
    }
    final repeated = repeatedArchiveTransactions(input).toList();
    expect(input, hasLength(7));
    expect(repeated, hasLength(6));
    expect(repeated.map((item) => item.operationKey).toSet(), hasLength(2));
    for (final item in repeated) {
      final event = item.entry.journeyEvent!;
      final record = input[item.entry]!;
      expect(
        item.operationKey,
        archiveJourneyOperationKey(record, side: null, event: event),
      );
      final expected = archiveTransactionObservation(record, event: event)!;
      final observation = item.observation!;
      expect(observation.sources, same(record.sources));
      expect(observation.occurrenceIdentity, expected.occurrenceIdentity);
      expect(observation.identity, expected.identity);
      expect(observation.balanceFen, expected.balanceFen);
      expect(observation.balanceIsRecorded, expected.balanceIsRecorded);
      expect(observation.hasWalletMirror, expected.hasWalletMirror);
    }
  });

  test('详情只按原始批次还原行程，不重复构建汇总交易的详情', () {
    final history = _history([
      for (var i = 0; i < 3; i++)
        _snapshot(
          trips: [_trip(entry: true), _trip(entry: false)],
          marker: 'read-$i',
        ),
    ]);
    final fields = [
      for (final record in history.records) _CountedFields(record.fields),
    ];
    final aggregate = [
      for (final (i, record) in history.records.indexed)
        ArchiveHistoryRecord(
          kind: record.kind,
          fields: fields[i],
          context: record.context,
          cardCityCode: record.cardCityCode,
          sources: record.sources,
        ),
    ];
    final detail = presentArchiveJourneys(aggregate, batches: history.batches);
    final ride = detail.journeys.single;
    expect(ride.state, JourneyState.completed);
    expect(ride.events, hasLength(6));
    expect(detail.repeatedTransactionSources(ride), hasLength(4));
    expect(detail.independentFares(aggregate), isEmpty);
    expect(fields.map((map) => map.reads), everyElement(0));

    // An adapter with no batches still projects its aggregate and its entries.
    final fallback = presentArchiveTrips(aggregate);
    expect(fallback.entries, hasLength(2));
    final noBatches = presentArchiveJourneys(aggregate, batches: const []);
    expect(
      noBatches.journeys.single.amountText,
      fallback.journeys.single.amountText,
    );
    expect(fallback.journeys.single.amountText, ride.amountText);
    expect(fields.map((map) => map.reads), everyElement(greaterThan(0)));
  });

  (BusTransitRecord, List<TUnionTripRecord>) facilityRides() {
    // Synthetic direction-tagged evidence for two rides eight minutes apart.
    final raw = List.filled(88, 0);
    raw[0] = 2;
    for (final offset in [0x01, 0x2C]) {
      _putHex(raw, offset, '6900');
    }
    for (final offset in [0x0D, 0x38]) {
      _putHex(raw, offset, '0704');
    }
    _putHex(raw, 0x18, '0000000000000011');
    _putHex(raw, 0x43, '0000000000000012');
    _putHex(raw, 0x20, '20250712100000');
    _putHex(raw, 0x4B, '20250712100800');
    _putInt(raw, 0x52, 200);
    final bus = const TUnionProcessParser().parseBusTransit(2, raw)!;
    final cycles = <TUnionTripRecord>[
      for (final entry in [true, false])
        TUnionTripRecord(
          typeCode: entry ? 1 : 2,
          appTypeCode: 2,
          cityCode: '6900',
          terminalId: entry ? bus.entryTerminalId! : bus.exitTerminalId!,
          lineStationCode: '07040000000000',
          time: entry ? bus.entryTime! : bus.exitTime!,
          amountFen: 200,
          balanceFen: entry ? 9000 : 8800,
        ),
    ];
    return (bus, cycles);
  }

  test('一票制设施的应用扣款导回后保留分类，不能按普通公交汇总', () async {
    final (bus, cycles) = facilityRides();
    for (final withCycle in [false, true]) {
      final snapshot = CardSessionSnapshot(
        context: _context,
        buses: [bus],
        processTrips: [if (withCycle) cycles.last],
      ).encode();
      final source = projectGalleryArchiveSpending(_history([snapshot]));
      expect(source.total, 200);
      expect(source.rideCount, 1);
      expect(source.categories, {'其他': 200});
      final imported = await reimportArchiveFields(snapshot);
      final restored = projectGalleryArchiveSpending(imported);
      expect(restored.total, source.total);
      expect(restored.rideCount, source.rideCount);
      expect(restored.categories, source.categories);
      final row = imported.importedRecords.singleWhere(
        (r) => r['source'] == 'TU 0x1A',
      );
      expect(row['record_type'], '一票制设施 · 消费');
      expect(row['amount'], '-2.00');
      expect(archiveFieldDebit({...row, 'exit_time': null}), isNull);
      expect(
        archiveFieldDebit({...row, 'exit_time': '2025-07-10T01:00:00'}),
        isNull,
      );
    }
  });

  test('一票制设施钱包只关联一次乘坐时，导回不重复计费也不合并另一趟', () async {
    final (bus, cycles) = facilityRides();
    for (final first in [false, true]) {
      final paid = first ? cycles.first : cycles.last;
      final expected = first ? 400 : 200;
      final snapshot = CardSessionSnapshot(
        context: _context,
        buses: [bus],
        processTrips: [paid],
        trips: [
          TransitTrip(
            time: paid.time,
            amountFen: 200,
            isConsume: true,
            typeName: '消费',
            overdraftLimitFen: 0,
            sequence: 12,
            terminalId: first ? '000000000011' : '000000000012',
            cityCode: '6900',
            appTypeName: '公共汽电车',
            lineLabel: '704',
            matchedProcessTrip: paid,
          ),
        ],
      ).encode();
      final source = projectGalleryArchiveSpending(_history([snapshot]));
      expect(source.total, expected);
      expect(source.rideCount, first ? 2 : 1);
      for (final fields in [
        ArchiveExportOptions.defaultFields,
        {ArchiveExportField.amount, ArchiveExportField.currency},
      ]) {
        final imported = await reimportArchiveFields(snapshot, fields: fields);
        expect(projectGalleryArchiveSpending(imported).total, expected);
        if (fields == ArchiveExportOptions.defaultFields) {
          expect(
            projectGalleryArchiveSpending(imported).rideCount,
            source.rideCount,
          );
          expect(
            imported.importedRecords
                .where((row) => row['amount'] != null)
                .map((row) => row['source']),
            unorderedEquals(['TU 0x18 + 0x1E', if (first) 'TU 0x1A']),
          );
        }
      }
    }
  });

  test('重庆设施的1A两侧分别计次，同一乘坐的1E和重复读取不增加次数', () {
    final (bus, cycles) = facilityRides();
    final history = _history([
      for (final withCycles in [true, false])
        CardSessionSnapshot(
          context: _context,
          buses: [bus],
          processTrips: withCycles ? cycles : const [],
        ).encode(),
    ]);
    final journeys = _journeys(history);
    expect(journeys, hasLength(2));
    expect(journeys.map((j) => j.state), everyElement(JourneyState.single));
    expect(journeys.map((j) => j.events.first.endpoint.time!.minute), [8, 0]);
    for (final journey in journeys) {
      expect(
        journey.events.map((event) => event.evidenceSource),
        unorderedEquals([
          JourneyEvidenceSource.application,
          JourneyEvidenceSource.application,
          JourneyEvidenceSource.cycle,
        ]),
      );
      expect(journey.events.map((e) => e.endpoint.line), everyElement('皇冠大扶梯'));
      expect(
        journey.events.map((e) => e.endpoint.station),
        everyElement(isNull),
      );
      expect(journey.events.expand((e) => e.sourceIds).toSet(), {
        'read-0',
        'read-1',
      });
    }
  });

  test('同一张卡覆盖保存两次只保留最新等价批次', () async {
    final database = testDatabase();
    final repository = CardRepository(database);
    final controller = ArchiveController(repository);
    addTearDown(controller.dispose);

    final application = _rail();
    final process = TUnionProcessRecord(
      sfi: 0x1A,
      recordNumber: 1,
      recordName: '城市轨道应用信息记录',
      raw: _hexBytes(application.rawHex!),
      railTransit: application,
    );

    void stage(String attempt, DateTime readAt) {
      controller.stage(
        ScanPresentation(
          TransitReadOutcome(
            ParsedCard(
              parserId: CardParserIds.tunion,
              parserName: '交通联合',
              info: TUnionCardInfo(
                applicationSerial: '03100000000000000001',
                issuerId: '1122334455667788',
                balanceFen: 9700,
              ),
              transactions: const [],
              transitProcessRecords: [process],
              selectedAidHex: 'A000000632010105',
            ),
          ),
          KnowledgeBase.empty(),
        ),
        attempt,
        readAt,
        const [],
      );
    }

    stage('overwrite-read-1', DateTime(2026, 11, 15, 12));
    expect(
      await controller.accept(
        'overwrite-read-1',
        conflictPolicy: ArchiveConflictPolicy.overwrite,
      ),
      isTrue,
    );

    stage('overwrite-read-2', DateTime(2026, 11, 15, 12, 1));
    expect(
      await controller.accept(
        'overwrite-read-2',
        conflictPolicy: ArchiveConflictPolicy.overwrite,
      ),
      isTrue,
    );

    final card = (await repository.getAllCards()).single;
    final history = await ArchiveHistory(repository).load(card.id);
    final journeys = _journeys(history);

    expect(history.batches, hasLength(1));
    expect(history.records, hasLength(1));
    expect(history.records.single.sources, hasLength(1));
    expect(journeys, hasLength(1));
    expect(journeys.single.events, hasLength(2));
    expect(journeys.single.events.expand((event) => event.sourceIds).toSet(), {
      history.batches.single.id,
    });
    expect(
      history.batches.map(
        (batch) => batch.decoded.snapshot?.extensions['captureAttemptId'],
      ),
      contains('overwrite-read-2'),
    );
  });

  test('同一笔0x18交易读取两次只呈现一段行程', () {
    final payloads = [
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false)],
        marker: 'same-transaction-read-0',
      ),
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false)],
        marker: 'same-transaction-read-1',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(history.records, hasLength(2));
    expect(
      history.records.every((record) => record.sources.length == 2),
      isTrue,
    );
    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expectPreservedCaptures(history, payloads, before);
  });

  test('新增的卡种展示标签不会把旧档案中同一次乘车显示两遍', () {
    final payloads = [
      for (final tagged in [false, true])
        _snapshot(
          trips: [_trip(entry: true), _trip(entry: false)],
          processes: [_cycle(entry: true), _cycle(entry: false)],
          context: ArchiveContext.fromJson({
            ..._context.toJson(),
            if (tagged) 'displayCardType': 'china_tunion',
          }),
          marker: tagged ? 'with-display-type' : 'before-display-type',
        ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.events.expand((event) => event.sourceIds).toSet(), {
      'read-0',
      'read-1',
    });
    expectPreservedCaptures(history, payloads, before);
  });

  test('同一原始1A进站由进行中更新为完成后只呈现完成行程并保留两批证据', () {
    final payloads = [
      _snapshot(rails: [_rail(status: 1, withExit: false)], marker: 'entry'),
      _snapshot(rails: [_rail()], marker: 'completed'),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(history.records, hasLength(2));
    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.duration, const Duration(minutes: 28));
    expect(journeys.single.events, hasLength(3));
    expect(journeys.single.events.expand((event) => event.sourceIds).toSet(), {
      'read-0',
      'read-1',
    });
    expectPreservedCaptures(history, payloads, before);
  });

  test('重读补齐站名时同一笔1A扣款导回一次，保留各批原始金额', () async {
    final raw = _snapshot(rails: [_rail()], marker: 'old');
    final updated = jsonDecode(_snapshot(rails: [_rail()], marker: 'named'));
    updated['rails'].single['exitStationName'] = '新站名';
    final named = jsonEncode(updated);
    for (final captures in [
      [raw, named],
      [named, raw],
      [raw, raw, named],
    ]) {
      final history = _history(captures);
      expect(history.records, hasLength(2));
      expect(_journeys(history), hasLength(1));
      expect(projectGalleryArchiveSpending(history).total, 300);
      final restored = await reimportArchiveFields(
        captures.last,
        previousSnapshots: captures.sublist(0, captures.length - 1),
      );
      final stats = projectGalleryArchiveSpending(restored);
      expect(stats.total, 300);
      expect(stats.rideCount, 1);
      expect(restored.importedRecords.map((r) => r['amount_raw']), [
        '300',
        '300',
      ]);
      expect(
        restored.importedRecords.map((r) => r['amount']),
        unorderedEquals(['-3.00', null]),
      );
    }
  });

  test('同一时间同额的不同1A出站不能因导出合并扣款而漏算', () async {
    final first = _snapshot(rails: [_rail(destination: 2)], marker: 'two');
    final next = _snapshot(rails: [_rail(destination: 3)], marker: 'three');
    expect(projectGalleryArchiveSpending(_history([first, next])).total, 600);
    for (final fields in [
      ArchiveExportOptions.defaultFields,
      {ArchiveExportField.amount, ArchiveExportField.currency},
    ]) {
      final history = await reimportArchiveFields(
        next,
        previousSnapshots: [first],
        fields: fields,
      );
      expect(history.importedRecords.map((r) => r['amount']), [
        '-3.00',
        '-3.00',
      ]);
      expect(projectGalleryArchiveSpending(history).total, 600);
    }
  });

  void setOffset(Map row, int offset, {int drift = 0}) {
    final times = row['capturedTimes'] as Map;
    for (final key in times.keys) {
      final clock = times[key] as Map;
      final civil = (clock['civil'] as String).replaceFirst('Z', '');
      clock['civil'] = civil;
      clock['basis'] = 'parser-local-unverified';
      clock['conversionOffsetMinutes'] = offset;
      row[key] =
          DateTime.parse('${civil}Z').millisecondsSinceEpoch -
          offset * Duration.millisecondsPerMinute +
          drift;
    }
  }

  for (final bus in [true, false]) {
    final status = bus ? '单次消费' : '补票';
    test('跨时区重读后钱包流水滚出，$status 字段回导只计一次', () async {
      final raw = _hexBytes(_cycle(entry: false).rawHex!)
        ..[0] = bus ? 6 : 8
        ..[9] = bus ? 2 : 1;
      final cycle = const TUnionProcessParser().parseCycleTrip(raw)!;
      final wallet = TransitTrip(
        time: cycle.time,
        amountFen: 300,
        overdraftLimitFen: 0,
        isConsume: true,
        isCompositeConsume: true,
        typeName: '复合消费',
        sequence: 41,
        terminalId: '003000010002',
        cityCode: '1000',
        appTypeName: bus ? '公共汽电车' : '城市轨道交通',
        rideStatusName: status,
        matchedProcessTrip: cycle,
        rawHex: _trip(entry: false).rawHex,
      );
      String capture(int offset, {bool withWallet = false}) {
        final payload = _snapshot(
          marker: 'device-$offset',
          trips: [if (withWallet) wallet],
          processes: [cycle],
        );
        final data = jsonDecode(payload) as Map;
        data['context'].remove('timeZoneOffsetMinutes');
        setOffset(data['cycle'].single, offset);
        if (withWallet) {
          final trip = data['trips'].single;
          setOffset(trip, offset);
          setOffset(trip['matchedProcess'], offset);
        }
        return jsonEncode(data);
      }

      final first = capture(480, withWallet: true);
      final next = capture(540);
      for (final pair in [
        [first, next],
        [next, first],
      ]) {
        final history = _history(pair);
        expect(projectGalleryArchiveSpending(history).total, 300);
        final restored = await reimportArchiveFields(
          pair.last,
          previousSnapshots: [pair.first],
        );
        expect(projectGalleryArchiveSpending(restored).total, 300);
        final signed = restored.importedRecords.where(
          (row) => row['amount'] == '-3.00',
        );
        expect(signed.single['source'], 'TU 0x18 + 0x1E');
        final reread = restored.importedRecords.singleWhere(
          (row) => row['source'] == 'TU 0x1E',
        );
        expect(reread['amount_raw'], '300');
        expect(reread['amount'], isNull);
        final minimal = await reimportArchiveFields(
          pair.last,
          previousSnapshots: [pair.first],
          fields: {ArchiveExportField.amount, ArchiveExportField.currency},
        );
        expect(projectGalleryArchiveSpending(minimal).total, 300);
      }
      final shifted = jsonDecode(next);
      shifted['cycle'].single['time'] += 1000;
      final independent = await reimportArchiveFields(
        jsonEncode(shifted),
        previousSnapshots: [first],
      );
      expect(projectGalleryArchiveSpending(independent).total, 600);
    });
  }

  for (final kind in ['cycle', 'rails', 'buses', 'facility']) {
    final section = kind == 'facility' ? 'buses' : kind;
    test('跨时区重读同一条 $kind 独立扣款只计一次，原记录和时区证据保留', () async {
      BusTransitRecord busRide() {
        final facility = facilityRides().$1;
        if (kind == 'facility') return facility;
        final raw = _hexBytes(facility.rawHex!);
        for (final index in [0x01, 0x2C]) {
          _putHex(raw, index, '1000');
        }
        return const TUnionProcessParser().parseBusTransit(2, raw)!;
      }

      String capture(
        int offset, {
        int drift = 0,
        bool fixed = false,
        bool duplicate = false,
        String? aid,
        bool differentClock = false,
        bool wrongBytes = false,
      }) {
        final payload = section == 'buses'
            ? CardSessionSnapshot(
                context: _context,
                buses: [busRide()],
              ).encode()
            : _snapshot(
                marker: 'device-$offset',
                rails: [if (section == 'rails') _rail()],
                processes: [if (section == 'cycle') _cycle(entry: false)],
              );
        final data = jsonDecode(payload) as Map;
        final context = data['context'] as Map;
        if (!fixed) context.remove('timeZoneOffsetMinutes');
        if (aid != null) context['applicationId'] = aid;
        if (differentClock) context['clockBasis'] = 'different-captured-clock';
        final rows = data[section] as List;
        final row = rows.single as Map;
        if (wrongBytes) {
          row['rawHex'] = (row['rawHex'] as String)
              .replaceFirst('20261031143029', '20261031143030')
              .replaceFirst('20250712100800', '20250712100801');
        }
        setOffset(row, offset, drift: drift);
        if (duplicate) rows.add(row);
        return jsonEncode(data);
      }

      final first = capture(480);
      final next = capture(540);
      final fare = section == 'buses' ? 200 : 300;
      for (final pair in [
        [first, next],
        [next, first],
      ]) {
        final history = _history(pair);
        final stats = projectGalleryArchiveSpending(history);
        expect(stats.total, fare);
        expect(stats.rideCount, 1);
        final journeys = _journeys(history);
        expect(journeys, hasLength(kind == 'facility' ? 2 : 1));
        for (final journey in journeys) {
          expect(journey.events.expand((e) => e.sourceIds).toSet(), {
            'read-0',
            'read-1',
          });
        }
        expect(
          history.batches.map((b) => b.decoded.rawJson),
          unorderedEquals(pair),
        );
        final restored = await reimportArchiveFields(
          pair.last,
          previousSnapshots: [pair.first],
        );
        expect(restored.importedRecords.map((r) => r['amount_raw']), [
          '$fare',
          '$fare',
        ]);
        expect(projectGalleryArchiveSpending(restored).total, fare);
      }
      // Even two identical raw bodies cannot explain conflicting clocks.
      final mismatch = _history([
        capture(480, wrongBytes: true),
        capture(540, wrongBytes: true),
      ]);
      expect(projectGalleryArchiveSpending(mismatch).total, fare * 2);
      for (final (other, count) in [
        (capture(540, drift: 1), 2),
        (capture(540, fixed: true), 2),
        (capture(540, aid: 'other'), 2),
        (capture(540, differentClock: true), 2),
        (capture(1441), 2),
        (capture(540, duplicate: true), 3),
      ]) {
        final history = _history([first, other]);
        expect(projectGalleryArchiveSpending(history).total, fare * count);
      }
    });
  }

  test('八次相同完整读取只显示一段行程并保留全部原批次及十六侧详情', () {
    final payloads = [
      for (var i = 0; i < 8; i++)
        _snapshot(rails: [_rail()], marker: 'full-read-$i'),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(history.batches, hasLength(8));
    expect(history.records, hasLength(1));
    expect(history.records.single.sources, hasLength(8));
    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.events, hasLength(16));
    expect(journeys.single.events.expand((event) => event.sourceIds).toSet(), {
      for (var i = 0; i < 8; i++) 'read-$i',
    });
    expectPreservedCaptures(history, payloads, before);
  });

  test('进行中的1A在后续被0x18消费两侧时仍与已完成行程共用原始1A证据', () {
    final application = _rail();
    final payloads = [
      _snapshot(rails: [_rail(status: 1, withExit: false)], marker: 'pending'),
      _snapshot(
        rails: [application],
        trips: [
          for (final entry in [true, false])
            _trip(
              entry: entry,
              applicationKey: TunionApplicationSide(
                rail: application,
                isEntry: entry,
              ).key,
            ),
        ],
        processes: [_cycle(entry: true), _cycle(entry: false)],
        marker: 'completed-by-transactions',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.events, hasLength(7));
    expect(
      journeys.single.events.map((event) => event.payload.source).toSet(),
      {
        ArchiveRecordKind.rail,
        ArchiveRecordKind.process,
        ArchiveRecordKind.transaction,
      },
    );
    expect(
      displayedArchiveJourneyEvents(journeys.single)
          .map((event) => event.payload.source),
      isNot(contains(ArchiveRecordKind.rail)),
    );
    expect(journeys.single.events.expand((event) => event.sourceIds).toSet(), {
      'read-0',
      'read-1',
    });
    expectPreservedCaptures(history, payloads, before);
  });

  test('独立读取的进站与出站不因交易序号连续或原始槽号相邻而跨批次配对', () {
    final payloads = [
      _snapshot(
        trips: [_trip(entry: true)],
        processes: [_cycle(entry: true)],
        marker: 'entry-only',
      ),
      _snapshot(
        trips: [_trip(entry: false)],
        processes: [_cycle(entry: false)],
        marker: 'exit-only',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(2));
    expect(
      journeys.any((journey) => journey.state == JourneyState.completed),
      isFalse,
    );
    expect(
      journeys.map((journey) => journey.state),
      contains(JourneyState.inProgress),
    );
    expectPreservedCaptures(history, payloads, before);
  });

  test('相同0x18原文的未知到已知余额不拆散各自批次内已经完成的行程', () {
    final payloads = [
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false)],
        marker: 'unknown-balance',
      ),
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false, balance: 9700)],
        marker: 'known-balance',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.balanceAfterText, '¥ 97.00');
    expect(journeys.single.events, hasLength(4));
    expectPreservedCaptures(history, payloads, before);
  });

  CardArchiveDocument readerWallet(List<List<int?>> balances) {
    final captures = [
      for (final (i, exits) in balances.indexed)
        _snapshot(
          marker: 'reader-$i',
          trips: [
            _trip(entry: true),
            for (final balance in exits) _trip(entry: false, balance: balance),
          ],
        ),
    ];
    final card = savedCardFixture(sessionDataJson: captures.last);
    final doc = CardArchiveDocument(
      card: card,
      fieldObservationTimes: const {},
      batches: [
        for (final (i, payload) in captures.indexed)
          CardReadBatch(
            id: 'read-$i',
            cardId: card.id,
            cardFingerprint: card.cardFingerprint,
            readAt: i + 1,
            parseVersion: 12,
            payloadJson: payload,
          ),
      ],
    );
    final reader = TuReaderCard(
      'reader',
      '合成交通卡',
      [
        {
          'tu_reader_originals': jsonEncode([
            {
              'cardId': 'reader',
              'selectedAid': _context.applicationId,
              'sfi': '0x18',
              'hex': _trip(entry: false).rawHex,
              'data': {'app_id': 1, 'resolved_date': '20261031'},
            },
          ]),
        },
      ],
      {
        'card': {'card_id': 'reader'},
        'apps': [
          {'app_id': 1, 'selected_aid': _context.applicationId},
        ],
        'raw': [],
      },
    );
    return TuReaderImport(
      [reader],
      [doc],
    ).plan(null, targets: {'reader': card.id}).documents.single;
  }

  const missing = <int?>[null];
  const known = <int?>[9700];
  const twoSlots = <int?>[null, null];
  const otherBalance = <int?>[9800];
  testWidgets('TU 重读补齐余额后，卡包中的行旅录同笔出站只计一次', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final doc = readerWallet([missing, known]);
    final app = WalletTestApp(CardRepository(testDatabase()));
    addTearDown(app.dispose);
    await tester.runAsync(() async {
      await app.init();
      await app.cardRepository.importDocuments([doc]);
    });
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-cards')));
    final card = find.byKey(ValueKey('wallet-card-${doc.card.id}'));
    await tester.waitUntil(() => card.evaluate().isNotEmpty, '等待卡包');
    await tester.tap(card);
    await tester.waitUntil(
      () => find.byTooltip('导出本卡记录').evaluate().isNotEmpty,
      '等待卡片详情',
    );
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('消费统计'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('spending-overview')),
        matching: find.text('¥3.00'),
      ),
      findsWidgets,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (name, balances, ambiguous) in [
    ('重读补齐余额', [missing, known], false),
    ('最新读取缺余额', [known, missing], false),
    ('同批两槽', [twoSlots], true),
    ('跨批已知余额冲突', [known, otherBalance], true),
  ]) {
    for (final minimal in [false, true]) {
      test('TU 行旅录同笔出站的字段回导保留原始行，$name，仅金额币种=$minimal', () async {
        final doc = readerWallet(balances);
        final repo = CardRepository(testDatabase());
        await repo.importDocuments([doc]);
        final history = await ArchiveHistory(repo).load(doc.card.id);
        expect(history.importedRecords.single['tu_reader_amount_fen'], -300);
        final restored = await reimportSavedArchiveFields(
          repo,
          doc.card.id,
          fields: minimal
              ? {ArchiveExportField.amount, ArchiveExportField.currency}
              : ArchiveExportOptions.defaultFields,
        );
        final rows = restored.importedRecords;
        expect(
          projectGalleryArchiveSpending(restored).total,
          ambiguous ? 900 : 300,
        );
        expect(rows, hasLength(ambiguous ? 4 : 3));
        expect(countArchiveRecords(history), rows.length);
        expect(
          ArchiveRecordCount.fromHistory(history).savedRecordCount,
          rows.length,
        );
        if (!minimal) {
          final wallet = rows.where((row) => row['source'] == 'TU 0x18');
          expect(
            wallet.map((row) => row['amount_raw']),
            unorderedEquals(['0', '300', '300']),
          );
          expect(
            rows.where((row) => row['source'] == tuReaderLabel),
            hasLength(ambiguous ? 1 : 0),
          );
        }
      });
    }
  }

  test('相同0x18原文关联不同捕获的1A原文仍按完整原批次呈现一段行程', () {
    final first = _rail(issuerMarker: 1);
    final second = _rail(issuerMarker: 2);
    expect(first.rawHex, isNot(second.rawHex));
    final payloads = [
      for (final (index, application) in [first, second].indexed)
        _snapshot(
          rails: [application],
          trips: [
            for (final entry in [true, false])
              _trip(
                entry: entry,
                applicationKey: TunionApplicationSide(
                  rail: application,
                  isEntry: entry,
                ).key,
              ),
          ],
          marker: 'application-link-$index',
        ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(1));
    expect(journeys.single.state, JourneyState.completed);
    expect(journeys.single.events, hasLength(8));
    expect(journeys.single.events.expand((event) => event.sourceIds).toSet(), {
      'read-0',
      'read-1',
    });
    expectPreservedCaptures(history, payloads, before);
  });

  test('同批次重复的相同原始进站候选保持多义不得被全历史去重后恢复成完成', () {
    final payloads = [
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: true), _trip(entry: false)],
        marker: 'ambiguous-duplicate-entry',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(
      journeys.any((journey) => journey.state == JourneyState.completed),
      isFalse,
    );
    expect(
      journeys.expand((journey) => journey.events).length,
      3,
      reason: '同一批次两个原始路径上的候选不能当作重复读取折叠',
    );
    expectPreservedCaptures(history, payloads, before);
  });

  test('旧批次的两个相同进站候选不得被后续干净完整行程吸收其中任意一个', () {
    final payloads = [
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: true)],
        marker: 'two-ambiguous-pending-occurrences',
      ),
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false)],
        marker: 'clean-completed-capture',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(3));
    expect(
      journeys.where((journey) => journey.state == JourneyState.completed),
      hasLength(1),
    );
    expect(
      journeys.where((journey) => journey.state == JourneyState.inProgress),
      hasLength(2),
    );
    expect(journeys.expand((journey) => journey.events).length, 4);
    expectPreservedCaptures(history, payloads, before);
  });

  test('相同站名和时间但原始1A进站终端不同的两批记录保持两段进行中', () {
    final payloads = [
      _snapshot(
        rails: [_rail(status: 1, withExit: false)],
        marker: 'first-entry-terminal',
      ),
      _snapshot(
        rails: [
          _rail(status: 1, withExit: false, entryTerminal: '0000003000010099'),
        ],
        marker: 'different-entry-terminal',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(2));
    expect(
      journeys.every((journey) => journey.state == JourneyState.inProgress),
      isTrue,
    );
    expect(journeys.every((journey) => journey.events.length == 1), isTrue);
    expectPreservedCaptures(history, payloads, before);
  });

  test('相同交易原文的两个已确认余额冲突不能静默采用最新金额', () {
    final payloads = [
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false, balance: 9700)],
        marker: 'first-confirmed-balance',
      ),
      _snapshot(
        trips: [_trip(entry: true), _trip(entry: false, balance: 9600)],
        marker: 'conflicting-confirmed-balance',
      ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, isNotEmpty);
    expect(
      journeys.every((journey) => journey.state == JourneyState.completed),
      isTrue,
    );
    if (journeys.length == 1) {
      expect(journeys.single.balanceAfterText, isNull);
    } else {
      expect(
        journeys.map((journey) => journey.balanceAfterText).toSet(),
        containsAll(['¥ 97.00', '¥ 96.00']),
      );
    }
    expect(journeys.expand((journey) => journey.events).length, 4);
    expectPreservedCaptures(history, payloads, before);
  });

  test('同一进站对应两个不同的已完成出站证据必须同时保留而不选择最新终点', () {
    final payloads = [
      _snapshot(rails: [_rail(destination: 2)], marker: 'destination-two'),
      _snapshot(rails: [_rail(destination: 3)], marker: 'destination-three'),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(journeys, hasLength(2));
    expect(
      journeys.every((journey) => journey.state == JourneyState.completed),
      isTrue,
    );
    expect(
      journeys.map((journey) => journey.end!.station).toSet(),
      hasLength(2),
    );
    expect(journeys.expand((journey) => journey.events).length, 4);
    expectPreservedCaptures(history, payloads, before);
  });

  test('八达通TU同一历史行程不随当前钱包观察变化拆分且不借用观察金额作行程后余额', () {
    for (final withVerifiedAccount in [false, true]) {
      final payloads = [
        _snapshot(
          rails: [_rail()],
          context: _octopusContext(
            10000,
            verifiedAmount: withVerifiedAccount ? 6000 : null,
            evidence: 'independent-account-read-a',
          ),
          marker: 'first-wallet-observation',
        ),
        _snapshot(
          rails: [_rail()],
          context: _octopusContext(
            9700,
            verifiedAmount: withVerifiedAccount ? 5700 : null,
            evidence: 'independent-account-read-b',
          ),
          marker: 'later-wallet-observation',
        ),
      ];
      final (history, before, journeys) = _projectReads(payloads);

      expect(journeys, hasLength(1), reason: 'verified=$withVerifiedAccount');
      expect(journeys.single.state, JourneyState.completed);
      expect(journeys.single.balanceAfterText, isNull);
      expect(journeys.single.events, hasLength(4));
      expect(
        history.batches.map((batch) {
          final interpretation =
              batch
                      .decoded
                      .snapshot!
                      .context
                      .extensions['balanceInterpretation']
                  as Map;
          expect(interpretation['product'], 'octopusTunion');
          expect(interpretation['semantics'], 'tuObservation');
          expect(interpretation['accountCurrency'], 'HKD');
          return interpretation['observedAmountMinor'];
        }).toSet(),
        {10000, 9700},
      );
      if (withVerifiedAccount) {
        expect(
          history.batches.map((batch) {
            final interpretation =
                batch
                        .decoded
                        .snapshot!
                        .context
                        .extensions['balanceInterpretation']
                    as Map;
            return interpretation['accountBalanceMinor'];
          }).toSet(),
          {6000, 5700},
        );
      }
      expectPreservedCaptures(history, payloads, before);
    }
  });

  test('八达通TU余额上下文语义账户币种或未知扩展不同不能按当前观察标量归一化合并', () {
    for (final difference in [
      'semantics',
      'accountCurrency',
      'unknownExtension',
    ]) {
      final changed = Map<String, dynamic>.from(
        _octopusContext(9700).extensions['balanceInterpretation'] as Map,
      );
      if (difference == 'semantics') {
        changed['semantics'] = 'unknown';
      } else if (difference == 'accountCurrency') {
        changed['accountCurrency'] = 'CNY';
      } else {
        changed['futureWalletMeaning'] = {'rawCode': '0007'};
      }
      final payloads = [
        _snapshot(
          rails: [_rail()],
          context: _octopusContext(10000),
          marker: 'known-wallet-semantics',
        ),
        _snapshot(
          rails: [_rail()],
          context: ArchiveContext(
            systemId: _context.systemId,
            applicationId: _context.applicationId,
            currencyCode: _context.currencyCode,
            minorUnitDigits: _context.minorUnitDigits,
            timeZoneOffsetMinutes: _context.timeZoneOffsetMinutes,
            clockBasis: _context.clockBasis,
            extensions: {'balanceInterpretation': changed},
          ),
          marker: 'different-wallet-$difference',
        ),
      ];
      final (history, before, journeys) = _projectReads(payloads);

      expect(journeys, hasLength(2), reason: difference);
      expect(
        journeys.every((journey) => journey.state == JourneyState.completed),
        isTrue,
      );
      expect(
        journeys.every((journey) => journey.balanceAfterText == null),
        isTrue,
      );
      expect(journeys.expand((journey) => journey.events).length, 4);
      expectPreservedCaptures(history, payloads, before);
    }
  });

  for (final (label, context) in [
    (
      '币种',
      const ArchiveContext(
        systemId: 'TU',
        applicationId: 'A000000632010105',
        currencyCode: 'HKD',
        minorUnitDigits: 2,
        timeZoneOffsetMinutes: 480,
        clockBasis: 'device-local-card-time-unverified',
      ),
    ),
    (
      '应用',
      const ArchiveContext(
        systemId: 'TU',
        applicationId: 'A000000632010106',
        currencyCode: 'CNY',
        minorUnitDigits: 2,
        timeZoneOffsetMinutes: 480,
        clockBasis: 'device-local-card-time-unverified',
      ),
    ),
    (
      '时钟',
      const ArchiveContext(
        systemId: 'TU',
        applicationId: 'A000000632010105',
        currencyCode: 'CNY',
        minorUnitDigits: 2,
        timeZoneOffsetMinutes: 480,
        clockBasis: 'different-captured-clock',
      ),
    ),
  ]) {
    test('相同原文处在不同$label上下文时保持两段已完成行程', () {
      final payloads = [
        _snapshot(rails: [_rail()], marker: 'first-context'),
        _snapshot(rails: [_rail()], context: context, marker: 'other-context'),
      ];
      final (history, before, journeys) = _projectReads(payloads);

      expect(journeys, hasLength(2));
      expect(
        journeys.every((journey) => journey.state == JourneyState.completed),
        isTrue,
      );
      expect(journeys.expand((journey) => journey.events).length, 4);
      expectPreservedCaptures(history, payloads, before);
    });
  }

  test('截短交易原文不能作为跨批次重复操作凭据且原始档案保持不变', () {
    final payloads = [
      for (var i = 0; i < 2; i++)
        jsonEncode(
          jsonDecode(
            _snapshot(trips: [_trip(entry: false)], marker: 'short-raw-$i'),
          )..['trips'][0]['rawHex'] = '000042AB',
        ),
    ];
    final (history, before, journeys) = _projectReads(payloads);

    expect(history.records, hasLength(1));
    expect(history.records.single.sources, hasLength(2));
    expect(journeys, hasLength(2));
    expect(journeys.every((journey) => journey.events.length == 1), isTrue);
    expectPreservedCaptures(history, payloads, before);
  });
}

class _CountedFields extends MapView<String, dynamic> {
  _CountedFields(super.map);
  int reads = 0;

  @override
  dynamic operator [](Object? key) {
    reads++;
    return super[key];
  }
}

List<_Journey> _journeys(ArchiveHistoryResult history) =>
    projectCapturedTrips(history).journeys;

ArchiveHistoryResult _history(List<String> payloads) => historyFromCaptures(
  const SavedCard(
    id: 'multi-capture-card',
    cardFingerprint: 'synthetic-multi-capture-fingerprint',
    cardType: 'china_tunion',
    identificationSource: 'test',
    cardNumber: '00000001',
    createdAt: 1,
    updatedAt: 8,
  ),
  payloads,
  versionAt: (_) => 12,
);

String _snapshot({
  List<TransitRecord> rails = const [],
  List<TransitTrip> trips = const [],
  List<TUnionTripRecord> processes = const [],
  ArchiveContext context = _context,
  required String marker,
}) => CardSessionSnapshot(
  parseVersion: 12,
  context: context,
  cardCityCode: '1000',
  rails: rails,
  trips: trips,
  processTrips: processes,
  extensions: {
    'captureAttemptId': marker,
    'unknownCapturedField': {'raw': '0001', 'attempt': marker},
  },
  rawEvidence: [
    for (var i = 0; i < rails.length; i++)
      {'kind': 'record', 'sfi': 0x1A, 'number': 1, 'rawHex': rails[i].rawHex},
    for (var i = 0; i < processes.length; i++)
      {
        'kind': 'record',
        'sfi': 0x1E,
        'number': processes[i].isEntry ? 2 : 1,
        'rawHex': processes[i].rawHex,
      },
  ],
  recordProvenance: {
    for (var i = 0; i < rails.length; i++)
      'rails[$i]': {
        'sfi': 0x1A,
        'recordNumber': 1,
        'rawHex': rails[i].rawHex,
        'capturedDisplay': {
          'entry': {'line': '15号线', 'station': '金安桥'},
          'exit': {'line': '15号线', 'station': '终点${rails[i].exitStationId}'},
        },
      },
    for (var i = 0; i < processes.length; i++)
      'cycle[$i]': {
        'sfi': 0x1E,
        'recordNumber': processes[i].isEntry ? 2 : 1,
        'recordNumberIsReliable': true,
        'rawHex': processes[i].rawHex,
        'capturedDisplay': {
          'line': '15号线',
          'station': processes[i].isEntry ? '金安桥' : '终点站',
        },
      },
  },
).encode();

const _context = ArchiveContext(
  systemId: 'TU',
  applicationId: 'A000000632010105',
  currencyCode: 'CNY',
  minorUnitDigits: 2,
  timeZoneOffsetMinutes: 480,
  clockBasis: 'device-local-card-time-unverified',
);

ArchiveContext _octopusContext(
  int observedAmount, {
  int? verifiedAmount,
  String evidence = 'independent-account-read',
}) {
  final interpretation = BalanceInterpretation.fromCardInfo(
    TUnionCardInfo(
      applicationSerial: '03104850000000123456',
      balanceFen: observedAmount,
    ),
    parserId: CardParserIds.tunion,
    selectedAidHex: 'A000000632010105',
    verifiedAccountBalance: verifiedAmount == null
        ? null
        : VerifiedAccountBalance(
            amountMinor: verifiedAmount,
            currency: 'HKD',
            evidenceSource: evidence,
          ),
  );
  expect(interpretation.product, BalanceProduct.octopusTunion);
  expect(interpretation.semantics, BalanceSemantics.tuObservation);
  return ArchiveContext(
    systemId: _context.systemId,
    applicationId: _context.applicationId,
    currencyCode: _context.currencyCode,
    minorUnitDigits: _context.minorUnitDigits,
    timeZoneOffsetMinutes: _context.timeZoneOffsetMinutes,
    clockBasis: _context.clockBasis,
    extensions: {'balanceInterpretation': interpretation.toJson()},
  );
}

// Complete synthetic 85-byte 0x1A rail bodies, optionally with the documented
// 128-byte record envelope. Every side is decoded by the real parser.
TransitRecord _rail({
  int status = 2,
  bool withExit = true,
  int destination = 2,
  int? issuerMarker,
  String entryTerminal = '0000003000010001',
}) {
  final raw = List<int>.filled(0x55, 0);
  raw[0] = status;
  _putHex(raw, 0x01, '1000');
  _putHex(raw, 0x05, '01011000FFFFFFFF');
  _putHex(raw, 0x15, '1000751301000001');
  _putHex(raw, 0x25, entryTerminal);
  _putHex(raw, 0x35, '20261031140229');
  raw[0x47] = 0x15;
  _putInt(raw, 0x4D, 10000);
  if (withExit) {
    _putHex(raw, 0x03, '1000');
    _putHex(raw, 0x0D, '01011000FFFFFFFF');
    _putHex(raw, 0x1D, '1000751301000000');
    raw[0x24] = destination;
    _putHex(raw, 0x2D, '0000003000010002');
    _putHex(raw, 0x3C, '20261031143029');
    raw[0x48] = 0x15;
    _putInt(raw, 0x51, 300);
  }
  final payload = issuerMarker == null
      ? raw
      : <int>[
          0x27,
          1,
          0x7D,
          1,
          1,
          0,
          ...List<int>.filled(8, 0),
          ...raw,
          issuerMarker,
          ...List<int>.filled(28, 0),
        ];
  final parsed = const TUnionProcessParser().parseRailTransit(1, payload);
  expect(parsed, isNotNull);
  return parsed!;
}

TUnionTripRecord _cycle({required bool entry}) {
  final raw = List<int>.filled(48, 0);
  raw[0] = entry ? 3 : 4;
  _putHex(raw, 1, entry ? '0000003000010001' : '0000003000010002');
  raw[9] = 1;
  _putHex(raw, 0x0A, entry ? '00150001000100' : '00150002000100');
  _putInt(raw, 0x11, entry ? 0 : 300);
  _putInt(raw, 0x15, 10000);
  _putHex(raw, 0x19, entry ? '20261031140229' : '20261031143029');
  _putHex(raw, 0x20, '1000');
  _putHex(raw, 0x22, '01011000FFFFFFFF');
  final parsed = const TUnionProcessParser().parseCycleTrip(raw);
  expect(parsed, isNotNull);
  return parsed!;
}

TransitTrip _trip({required bool entry, int? balance, String? applicationKey}) {
  final process = _cycle(entry: entry);
  final raw = List<int>.filled(23, 0);
  raw[1] = entry ? 40 : 41;
  _putInt(raw, 5, entry ? 0 : 300);
  raw[9] = 9;
  _putHex(raw, 10, entry ? '003000010001' : '003000010002');
  _putHex(raw, 16, entry ? '20261031140229' : '20261031143029');
  return TransitTrip(
    time: process.time,
    amountFen: entry ? 0 : 300,
    overdraftLimitFen: 0,
    isConsume: true,
    isCompositeConsume: true,
    typeName: '复合消费',
    sequence: entry ? 40 : 41,
    terminalId: entry ? '003000010001' : '003000010002',
    cityCode: '1000',
    cityName: '北京市',
    lineLabel: '15号线',
    stationLabel: entry ? '金安桥' : '终点站',
    stationType: '地铁',
    appTypeName: '城市轨道交通',
    rideStatusName: entry ? '进站' : '出站',
    isEntry: entry,
    balanceAfterFen: balance,
    balanceAfterIsRecorded: balance == null ? null : false,
    displayProcessKey: cycleDisplayKey(process),
    displayApplicationKey: applicationKey,
    matchedProcessTrip: process,
    rawHex: toHex(raw),
  );
}

void _putHex(List<int> target, int start, String hex) {
  target.setRange(start, start + hex.length ~/ 2, fromHex(hex));
}

void _putInt(List<int> target, int start, int value) {
  for (var i = 0; i < 4; i++) {
    target[start + i] = (value >> ((3 - i) * 8)) & 0xFF;
  }
}

List<int> _hexBytes(String hex) {
  final normalized = hex.replaceAll(RegExp(r'\s+'), '');
  expect(normalized.length.isEven, isTrue);
  return fromHex(normalized);
}

(ArchiveHistoryResult, String, List<_Journey>) _projectReads(
  List<String> payloads,
) {
  final history = _history(payloads);
  return (history, savedRecordFields(history), _journeys(history));
}
