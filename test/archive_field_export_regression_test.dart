import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/gallery/gallery_calendar.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';

import 'support/archive_captures.dart';
import 'support/archive_field_round_trip.dart';
import 'support/archive_fixtures.dart';

const _wallet = ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2);

void main() {
  test('相同公交原码重读缺名时采用无冲突的既有站线名', () async {
    final time = DateTime.utc(2026, 12, 9, 10);
    String capture(String id, String? station, String? line) =>
        CardSessionSnapshot(
          context: _wallet,
          extensions: {'captureAttemptId': id},
          buses: [
            BusTransitRecord(
              statusCode: 0,
              entryTime: time,
              exitTime: time.add(const Duration(minutes: 8)),
              entryStationCode: '01',
              exitStationCode: '02',
              entryLineCode: '0010',
              exitLineCode: '0020',
            ),
          ],
          recordProvenance: {
            'buses[0]': {
              'capturedDisplay': {
                'entry': {'station': ?station, 'line': ?line},
                if (station != null) 'exit': {'station': '下车站', 'line': '下车线'},
              },
            },
          },
        ).encode();
    final first = capture('earlier', '上车站', '上车线');
    final missing = capture('latest', null, null);
    final restored = await reimportArchiveFields(
      missing,
      previousSnapshots: [first],
    );
    final row = restored.importedRecords.single;
    expect(
      [
        row['entry_station'],
        row['entry_line'],
        row['exit_station'],
        row['exit_line'],
      ],
      ['上车站', '上车线', '下车站', '下车线'],
    );
    final conflict = await reimportArchiveFields(
      missing,
      previousSnapshots: [first, capture('middle', '另一站', '上车线')],
    );
    expect(conflict.importedRecords.single['entry_station'], isNull);
    expect(conflict.importedRecords.single['entry_line'], '上车线');
    final current = await reimportArchiveFields(
      capture('new', '现名', null),
      previousSnapshots: [first],
    );
    expect(current.importedRecords.single['entry_station'], '现名');
  });

  test('公交下车早于本次上车时各字段组合都只保留原始金额', () async {
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      buses: [
        BusTransitRecord(
          statusCode: 0,
          entryTime: DateTime.utc(2026, 10, 2, 10),
          exitTime: DateTime.utc(2026, 10, 1, 18),
          entryStationCode: '11',
          exitStationCode: '22',
          entryLineCode: '0010',
          exitLineCode: '0020',
          transactionAmountFen: 560,
        ),
      ],
      recordProvenance: {
        'buses[0]': {
          'capturedDisplay': {
            'entry': {'station': '本次上车', 'line': '10路'},
            'exit': {'station': '上趟下车', 'line': '20路'},
          },
        },
      },
    ).encode();
    for (final omitted in [
      <ArchiveExportField>{},
      {ArchiveExportField.entryTime},
      {ArchiveExportField.exitTime},
      {ArchiveExportField.exitTime, ArchiveExportField.entryTime},
    ]) {
      final imported = await reimportArchiveFields(
        snapshot,
        fields: ArchiveExportField.values.toSet().difference(omitted),
      );
      final row = imported.importedRecords.single;
      expect(row['amount_raw'], '560');
      expect(row['amount'], isNull);
      expect(row['entry_station'], '本次上车');
      expect(row['entry_line'], '10路');
      expect(row['entry_station_code'], '11');
      expect(row['entry_line_code'], '0010');
      expect(
        galleryFieldRecordTime(row),
        omitted.contains(ArchiveExportField.entryTime)
            ? isNull
            : startsWith('2026-10-02'),
      );
      for (final field in [
        'time',
        'station',
        'station_code',
        'line',
        'line_code',
      ]) {
        expect(row['exit_$field'], isNull);
      }
      expect(projectGalleryArchiveSpending(imported).total, 0);
    }
  });

  test('公交混合民用钟与旧毫秒钟按捕获时刻核对，完整与精简字段车费一致', () async {
    for (final localSide in ['entryTime', 'exitTime']) {
      for (final exitMinutes in [-30, 30]) {
        final start = DateTime.utc(2026, 10, 2, 2);
        final end = start.add(Duration(minutes: exitMinutes));
        final data = jsonDecode(
          CardSessionSnapshot(
            context: _wallet,
            buses: [
              BusTransitRecord(
                statusCode: 0,
                entryTime: start,
                exitTime: end,
                transactionAmountFen: 560,
              ),
            ],
          ).encode(),
        );
        final local = localSide == 'entryTime' ? start : end;
        data['buses'][0]['capturedTimes'] = {
          localSide: {
            'civil': local
                .add(const Duration(hours: 8))
                .toIso8601String()
                .replaceFirst('Z', ''),
            'basis': 'parser-local-unverified',
            'conversionOffsetMinutes': 480,
          },
        };
        for (final fields in [
          ArchiveExportOptions.defaultFields,
          {ArchiveExportField.amount, ArchiveExportField.currency},
        ]) {
          final imported = await reimportArchiveFields(
            jsonEncode(data),
            fields: fields,
          );
          expect(
            imported.importedRecords.single['amount'],
            exitMinutes < 0 ? null : '-5.60',
          );
          expect(
            projectGalleryArchiveSpending(imported).total,
            exitMinutes < 0 ? 0 : 560,
          );
        }
        if (exitMinutes > 0) {
          final captured = data['buses'][0]['capturedTimes'][localSide];
          captured['conversionOffsetMinutes'] = 60;
          final imported = await reimportArchiveFields(jsonEncode(data));
          final row = imported.importedRecords.single;
          expect(
            row[localSide == 'entryTime' ? 'entry_time' : 'exit_time'],
            captured['civil'],
          );
          expect(
            row['amount'],
            '-5.60',
          ); // The original epoch pair still confirms the fare.
          expect(
            projectGalleryArchiveSpending(imported).total,
            0,
          ); // The field file cannot confirm the offset.
        }
      }
    }
  });

  test('0x1A 混合旧时间戳按出站证据归月，裁剪时间列不借用进站日', () async {
    final start = DateTime.utc(2026, 11, 30, 16);
    final end = start.add(const Duration(minutes: 30));
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        rails: [
          for (final amount in [300, 400, 500])
            TransitRecord(
              statusCode: 2,
              entryTime: start,
              exitTime: end,
              exitAmountFen: amount,
            ),
        ],
        buses: [
          for (final amount in [600, 700])
            BusTransitRecord(
              statusCode: 0,
              entryTime: start,
              exitTime: end,
              transactionAmountFen: amount,
            ),
        ],
      ).encode(),
    );
    for (final rows in [data['rails'], data['buses']]) {
      rows[0]['capturedTimes'] = {
        'entryTime': {
          'civil': '2026-12-01T00:00:00',
          'basis': 'parser-local-unverified',
          'conversionOffsetMinutes': 480,
        },
      };
      rows[1]['capturedTimes'] = {
        'exitTime': {
          'civil': '2026-12-01T00:30:00',
          'basis': 'parser-local-unverified',
          'conversionOffsetMinutes': 480,
        },
      };
    }
    // Identical UTC text is a valid calendar date for an explicit UTC exit.
    data['rails'][2]['capturedTimes'].remove('entryTime');
    final snapshot = jsonEncode(data);
    final original = capturedHistory([capturedBatch('first', snapshot)]);
    final before = projectGalleryArchiveSpending(original);
    expect(before.total, 2500);
    expect(before.undatedCount, 2);
    expect(before.daily, {
      DateTime.utc(2026, 11, 30): 500,
      DateTime.utc(2026, 12, 1): 1100,
    });
    for (final omitTime in [false, true]) {
      for (final omitBasis in [false, true]) {
        for (final omitExit in [false, true]) {
          final fields = ArchiveExportOptions.defaultFields.difference({
            if (omitTime) ArchiveExportField.time,
            if (omitBasis) ArchiveExportField.timeBasis,
            if (omitExit) ArchiveExportField.exitTime,
          });
          final restored = await reimportArchiveFields(
            snapshot,
            fields: fields,
          );
          final after = projectGalleryArchiveSpending(restored);
          expect(after.total, 2500);
          expect(after.undatedCount, omitExit ? 5 : 2);
          expect(after.daily, omitExit ? isEmpty : before.daily);
          final cropped = decodeArchiveRecords(
            encodeArchiveRecords(
              projectArchiveRecords([restored]),
              fields: fields.difference({ArchiveExportField.exitTime}),
            ),
          );
          expect(
            cropped.records.map(galleryFieldRecordTime),
            everyElement(isNull),
          );
          expect(
            cropped.records.map((row) => archiveFieldDebit(row)?.amount),
            unorderedEquals([300, 400, 500, 600, 700]),
          );
          for (final row in restored.importedRecords) {
            final oldExit = const {'300', '600'}.contains(row['amount_raw']);
            if (omitBasis) {
              expect(row.containsKey('entry_time'), isFalse);
              if (oldExit) expect(row.containsKey('exit_time'), isFalse);
            } else {
              expect(
                row['entry_time'],
                oldExit ? '2026-12-01T00:00:00+08:00' : start.toIso8601String(),
              );
              if (!omitExit && oldExit) {
                expect(row['exit_time'], end.toIso8601String());
              }
            }
            if (omitExit || oldExit) {
              expect(galleryFieldRecordTime(row), isNull);
            } else {
              expect(
                row['exit_time'],
                row['amount_raw'] == '500'
                    ? end.toIso8601String()
                    : '2026-12-01T00:30:00+08:00',
              );
            }
          }
        }
      }
    }
  });

  test('跨月 0x1A 扣款裁掉出站列后仍计总额，不借进站日归月', () async {
    final start = DateTime.utc(2026, 11, 30, 16);
    final boarding = DateTime.utc(2026, 11, 30, 23, 55);
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        rails: [
          TransitRecord(
            statusCode: 2,
            entryTime: start,
            exitTime: start.add(const Duration(minutes: 30)),
            exitAmountFen: 300,
          ),
          TransitRecord(statusCode: 1, entryTime: start),
        ],
        buses: [
          BusTransitRecord(
            statusCode: 0,
            entryTime: boarding,
            exitTime: DateTime.utc(2026, 12, 1, 0, 10),
            transactionAmountFen: 200,
          ),
          BusTransitRecord(statusCode: 0, entryTime: boarding),
        ],
      ).encode(),
    );
    data['rails'][0]['capturedTimes']['exitTime'] = {
      'civil': '2026-12-01T00:30:00+08:00',
      'conversionOffsetMinutes': 480,
    };
    final snapshot = jsonEncode(data);
    final original = capturedHistory([capturedBatch('first', snapshot)]);
    final full = await reimportArchiveFields(snapshot);
    for (final history in [original, full]) {
      expect(projectGalleryArchiveSpending(history).daily, {
        DateTime.utc(2026, 12, 1): 500,
      });
    }
    for (final omitBasis in [false, true]) {
      final fields = ArchiveExportOptions.defaultFields.difference({
        ArchiveExportField.exitTime,
        if (omitBasis) ArchiveExportField.timeBasis,
      });
      final direct = await reimportArchiveFields(snapshot, fields: fields);
      final reexported = decodeArchiveRecords(
        encodeArchiveRecords(projectArchiveRecords([full]), fields: fields),
      );
      expect(reexported.records, direct.importedRecords);
      final again = ArchiveHistoryResult(
        card: full.card,
        importedRecords: reexported.records,
      );
      for (final history in [direct, again]) {
        final summary = projectGalleryArchiveSpending(history);
        expect(summary.total, 500);
        expect(summary.undatedCount, 2);
        expect(summary.daily, isEmpty);
        expect(history.importedRecords, hasLength(4));
        for (final row in history.importedRecords) {
          final entry = row['record_type'] == '公交上下车' ? boarding : start;
          expect(row['entry_time'], entry.toIso8601String());
          expect(row.containsKey('exit_time'), isFalse);
          expect(row.containsKey('time_basis'), !omitBasis);
          expect(
            galleryFieldRecordTime(row),
            row['amount'] == null ? entry.toIso8601String() : null,
          );
        }
      }
    }
  });

  test('旧字段只凭可辨认的 0x1A 扣款排除进站日，保留原交易时间和其他来源', () {
    const start = '2026-11-30T23:50:00';
    const end = '2026-12-01T00:10:00';
    const fare = {'entry_time': start, 'amount': '-3.00', 'currency': 'CNY'};
    for (final identity in [
      {'source': 'TU 0x1A'},
      {'record_type': '轨道进出站'},
      {'record_type': '公交上下车'},
      {'source': 'TU 0x1A', 'record_type': archiveFacilityDebitType},
    ]) {
      final row = {...fare, ...identity};
      expect(galleryFieldRecordTime(row), isNull);
      expect(galleryFieldRecordTime({...row, 'time': end}), end);
      expect(galleryFieldRecordTime({...row, 'exit_time': end}), end);
      expect(galleryFieldRecordTime({...row, 'amount': null}), start);
    }
    for (final source in [null, 'TU 0x18', 'TU 0x18 + 0x1A', '其他来源']) {
      expect(galleryFieldRecordTime({...fare, 'source': ?source}), start);
    }
  });

  test('混合旧时间戳的出站已并入钱包，剩余进站按自己的时间依据展示', () async {
    final start = DateTime.utc(2026, 11, 30, 16);
    final end = start.add(const Duration(minutes: 30));
    const terminal = '000102030405';
    const raw = '01020304';
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      rails: [
        TransitRecord(
          statusCode: 2,
          entryTime: start,
          exitTime: end,
          exitAmountFen: 300,
          exitTerminalId: terminal,
          rawHex: raw,
        ),
      ],
      trips: [
        TransitTrip(
          sequence: 1,
          time: end,
          terminalId: terminal,
          amountFen: 300,
          overdraftLimitFen: 0,
          isConsume: true,
          typeName: '消费',
          rideStatusName: '出站',
          displayApplicationKey: tunionDisplayKey(
            '1A-rail-false',
            end,
            terminal,
            raw,
          ),
        ),
      ],
    ).encode();
    for (final oldEntry in [false, true]) {
      final data = jsonDecode(snapshot);
      data['rails'][0]['capturedTimes'].remove(
        oldEntry ? 'entryTime' : 'exitTime',
      );
      final restored = await reimportArchiveFields(jsonEncode(data));
      expect(projectGalleryArchiveSpending(restored).total, 300);
      final row = restored.importedRecords.singleWhere(
        (r) => r['source'] == 'TU 0x1A',
      );
      expect(row['amount'], isNull);
      expect(row['entry_time'], start.toIso8601String());
      expect(row['exit_time'], isNull);
      expect(
        galleryFieldRecordTime(row),
        oldEntry ? null : start.toIso8601String(),
      );
    }
  });

  test('公交夏令时回拨时按两端的捕获偏移回导票价', () async {
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        buses: [
          BusTransitRecord(
            statusCode: 0,
            entryTime: DateTime.utc(2026, 10, 25, 0, 50),
            exitTime: DateTime.utc(2026, 10, 25, 1, 10),
            transactionAmountFen: 560,
          ),
        ],
      ).encode(),
    );
    data['buses'][0]['capturedTimes'] = {
      'entryTime': {
        'civil': '2026-10-25T02:50:00',
        'basis': 'parser-local-unverified',
        'conversionOffsetMinutes': 120,
      },
      'exitTime': {
        'civil': '2026-10-25T02:10:00',
        'basis': 'parser-local-unverified',
        'conversionOffsetMinutes': 60,
      },
    };
    final history = await reimportArchiveFields(jsonEncode(data));
    expect(projectGalleryArchiveSpending(history).total, 560);
    final row = history.importedRecords.single;
    expect(row['entry_time'], '2026-10-25T02:50:00+02:00');
    expect(row['exit_time'], '2026-10-25T02:10:00+01:00');
    expect(row['time_basis'], 'card_local_unverified');

    // A lone conversion offset cannot establish the order of these clocks.
    data['buses'][0]['capturedTimes']['exitTime'].remove(
      'conversionOffsetMinutes',
    );
    final partial = await reimportArchiveFields(jsonEncode(data));
    expect(projectGalleryArchiveSpending(partial).total, 0);
    expect(partial.importedRecords.single['entry_time'], '2026-10-25T02:50:00');
    expect(partial.importedRecords.single['exit_time'], '2026-10-25T02:10:00');
  });

  test('旧字段记录中的混合时间不能借用本机时区来确认票价', () {
    expect(
      archiveExitSupportsFare('2026-10-02T00:00:00', '2026-10-02T23:00:00Z'),
      isFalse,
    );
    expect(
      archiveExitSupportsFare('2026-10-02T00:00:00Z', '2026-10-02T23:00:00'),
      isFalse,
    );
    expect(
      archiveExitSupportsFare('2026-10-02T10:00:00', '2026-10-02T10:30:00'),
      isTrue,
    );
    expect(
      archiveExitSupportsFare(
        '2026-10-02T10:00:00+08:00',
        '2026-10-02T01:30:00Z',
      ),
      isFalse,
    );
  });
  test('轨道出闸时间缺失或倒序时精简字段不应多计票价', () async {
    final start = DateTime.utc(2026, 10, 2);
    for (final end in [null, start.subtract(const Duration(days: 1))]) {
      final snapshot = CardSessionSnapshot(
        context: _wallet,
        rails: [
          TransitRecord(
            statusCode: 2,
            entryTime: start,
            exitTime: end,
            entryStationName: '本次进站',
            exitStationName: '旧出站',
            exitAmountFen: 300,
          ),
        ],
      ).encode();
      for (final fields in [
        ArchiveExportOptions.defaultFields,
        ArchiveExportOptions.defaultFields.difference({
          ArchiveExportField.exitTime,
        }),
        {ArchiveExportField.amount, ArchiveExportField.currency},
      ]) {
        final imported = await reimportArchiveFields(snapshot, fields: fields);
        final row = imported.importedRecords.single;
        expect(projectGalleryArchiveSpending(imported).total, 0);
        if (row.containsKey('amount_raw')) expect(row['amount_raw'], '300');
        expect(row['amount'], isNull);
        if (end != null && fields.contains(ArchiveExportField.entryTime)) {
          expect(galleryFieldRecordTime(row), startsWith('2026-10-02'));
          expect(row['entry_station'], '本次进站');
          expect(row['exit_station'], isNull);
          expect(row['exit_time'], isNull);
        }
      }
    }
  });

  test('轨道已出站记录的本地钟与旧毫秒时间在默认字段回导后仍可比较', () async {
    final start = DateTime.utc(2026, 10, 2);
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        rails: [
          TransitRecord(
            statusCode: 2,
            entryTime: start,
            exitTime: start.add(const Duration(minutes: 30)),
            exitAmountFen: 300,
          ),
        ],
      ).encode(),
    );
    data['rails'][0]['capturedTimes'] = {
      'exitTime': {
        'civil': '2026-10-02T08:30:00.000',
        'basis': 'parser-local-unverified',
        'conversionOffsetMinutes': 480,
      },
    };
    final history = await reimportArchiveFields(jsonEncode(data));
    final row = history.importedRecords.single;
    expect(row['exit_time'], '2026-10-02T08:30:00.000+08:00');
    expect(row['amount'], '-3.00');
    expect(projectGalleryArchiveSpending(history).total, 300);
  });

  test('轨道进闸回导只呈现本次进站日期和站点', () async {
    final current = DateTime.utc(2026, 10, 2, 8);
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      rails: [
        TransitRecord(
          statusCode: 1,
          entryTime: current,
          entryStationId: '01',
          entryStationName: '本次进站',
          entryLineCode: 7,
          exitTime: current.subtract(const Duration(days: 1)),
          exitStationId: '02',
          exitStationName: '上次出站',
          exitLineCode: 9,
          exitAmountFen: 900,
        ),
      ],
      recordProvenance: const {
        'rails[0]': {
          'capturedDisplay': {
            'exit': {'line': '旧线路', 'station': '上次出站'},
          },
        },
      },
    );
    final history = await reimportArchiveFields(
      snapshot.encode(),
      fields: ArchiveExportField.values.toSet(),
    );
    final row = history.importedRecords.single;
    expect(row['entry_time'], current.toIso8601String());
    expect(row['entry_station'], '本次进站');
    expect(row['entry_station_code'], '01');
    expect(row['amount_raw'], '900');
    for (final field in [
      'exit_time',
      'exit_station',
      'exit_station_code',
      'exit_line',
      'exit_line_code',
      'amount',
    ]) {
      expect(row[field], isNull, reason: field);
    }
  });

  test('公交旧零下车时间只在独立民用时钟确证时才作为扣款依据', () async {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        buses: [
          BusTransitRecord(
            statusCode: 0,
            entryTime: DateTime.utc(2026, 12, 9),
            exitTime: epoch,
            transactionAmountFen: 560,
          ),
          BusTransitRecord(
            statusCode: 0,
            exitTime: epoch,
            transactionAmountFen: 200,
          ),
        ],
      ).encode(),
    ) as Map<String, dynamic>;
    (data['buses'][0]['capturedTimes'] as Map).remove('exitTime');
    final raw = jsonEncode(data);
    final stored = await reimportArchiveFields(raw);
    final unknown = stored.importedRecords.singleWhere(
      (r) => r['amount_raw'] == '560',
    );
    expect(unknown['exit_time'], isNull);
    expect(unknown['amount'], isNull);
    final cropped = await _reimportAmounts(raw);
    expect(projectGalleryArchiveSpending(cropped).total, 200);
  });

  test('天府通旧目录与子钱包币种证据决定按字段回导的人民币金额', () async {
    Future<List<Map<String, dynamic>>> amounts(String system) async {
      final snapshot = CardSessionSnapshot(
        context: ArchiveContext(
          systemId: system,
          currencyCode: 'CNY',
          minorUnitDigits: 2,
        ),
        extensions: {
          'localCardTrips': {
            'cardKindLabel': '天府通',
            'records': [
              for (final (slot, label) in [
                (1, 'TFT / 0x18 #1'),
                (2, '1002 / 0x18 #2'),
                (3, '0x18 #3'),
              ])
                {
                  'recordNumber': slot,
                  'fileSelector': 0xC4,
                  'label': label,
                  'balanceDelta': -300,
                  'timestamp': 0,
                },
            ],
          },
        },
      );
      final history = await reimportArchiveFields(snapshot.encode());
      expect(
        projectGalleryArchiveSpending(history).total,
        system == 'local_card' ? 300 : 0,
      );
      return history.importedRecords;
    }

    final known = await amounts('local_card');
    expect(known.where((r) => r['currency'] == 'CNY').length, 1);
    expect(
      known.where((r) => r['amount'] == null).map((r) => r['amount_raw']),
      ['-300', '-300'],
    );
    final unknown = await amounts('tunion');
    expect(
      unknown.every((r) => r['amount'] == null && r['currency'] == null),
      isTrue,
    );
  });

  test('默认字段回导统计独立的已完成轨道与公交车费', () async {
    final exit = DateTime.utc(2026, 10, 2, 8);
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      rails: [TransitRecord(statusCode: 2, exitTime: exit, exitAmountFen: 300)],
      buses: [
        BusTransitRecord(
          statusCode: 0,
          exitTime: exit,
          transactionAmountFen: 200,
        ),
      ],
    ).encode();
    final history = await reimportArchiveFields(snapshot);
    final stats = projectGalleryArchiveSpending(history);
    expect(stats.total, 500);
    expect(stats.categories, {'轨道交通': 300, '公共汽电车': 200});
    expect(stats.daily, {DateTime.utc(2026, 10, 2): 500});
  });

  for (final bus in [false, true]) {
    final exit = DateTime.utc(2026, 10, 2, 8);
    const terminal = '000102030405';
    const raw = '01020304';
    final rail = TransitRecord(
      statusCode: 2,
      exitTime: exit,
      exitAmountFen: 300,
      exitTerminalId: terminal,
      rawHex: raw,
    );
    final ride = BusTransitRecord(
      statusCode: 0,
      exitTime: exit,
      transactionAmountFen: 300,
      exitTerminalId: terminal,
      rawHex: raw,
    );
    TransitTrip wallet(int sequence, {int amount = 300}) => TransitTrip(
      time: exit,
      amountFen: amount,
      overdraftLimitFen: 0,
      isConsume: true,
      typeName: '消费',
      rideStatusName: bus ? '下车' : '出站',
      terminalId: terminal,
      sequence: sequence,
      displayApplicationKey: tunionDisplayKey(
        bus ? '1A-bus-false' : '1A-rail-false',
        exit,
        terminal,
        raw,
      ),
    );
    String capture(int count, {bool linked = false, TransitTrip? second}) =>
        CardSessionSnapshot(
          context: tunionContext,
          rails: List.filled(bus ? 0 : count, rail),
          buses: List.filled(bus ? count : 0, ride),
          trips: [if (linked) wallet(1), ?second],
        ).encode();
    const fare = ('TU 0x1A', '-3.00');
    const linked = [('TU 0x18 + 0x1A', '-3.00'), fare];
    const rolled = [('TU 0x18', '-3.00'), ('TU 0x1A', null), fare];
    const bothRolled = [
      ('TU 0x18', '-3.00'),
      ('TU 0x18', '-3.00'),
      ('TU 0x1A', null),
      ('TU 0x1A', null),
    ];
    final paidTwice = capture(2, linked: true, second: wallet(2));
    for (final (name, snapshots, expected) in [
      ('同批两笔相同扣款', [capture(2)], [fare, fare]),
      ('其中一笔已关联钱包', [capture(2, linked: true)], linked),
      ('重读少一笔', [capture(2), capture(1)], [fare, fare]),
      ('重读多一笔', [capture(1), capture(2)], [fare, fare]),
      (
        '两次读取均有关联',
        [capture(2, linked: true), capture(2, linked: true)],
        linked,
      ),
      ('重读时钱包已滚出', [capture(2, linked: true), capture(2)], rolled),
      ('钱包滚出且少读一笔', [capture(2, linked: true), capture(1)], rolled),
      ('钱包滚出且多读一笔', [capture(1, linked: true), capture(2)], rolled),
      ('两笔同键钱包均已滚出', [paidTwice, capture(2)], bothRolled),
      ('两批同键钱包相同再滚出', [paidTwice, paidTwice, capture(2)], bothRolled),
      (
        '两笔同键钱包滚出后少读一个槽位',
        [paidTwice, capture(1)],
        [('TU 0x18', '-3.00'), ('TU 0x18 + 0x1A', '-3.00'), ('TU 0x1A', null)],
      ),
    ]) {
      test('0x1A ${bus ? '公交' : '轨道'}$name，字段回导保留两笔', () async {
        final original = historyFromCaptures(
          savedCardFixture(),
          snapshots,
          versionAt: (_) => 1,
        );
        final before = projectGalleryArchiveSpending(original);
        expect(before.total, 600, reason: '原档消费');
        expect(before.entries, hasLength(2));
        final restored = await reimportArchiveFields(
          snapshots.last,
          previousSnapshots: snapshots.sublist(0, snapshots.length - 1),
        );
        final after = projectGalleryArchiveSpending(restored);
        expect(after.total, 600, reason: restored.importedRecords.toString());
        expect(after.entries, hasLength(2));
        final rows = restored.importedRecords;
        expect(countArchiveRecords(original), expected.length);
        expect(rows.map((row) => row['amount_raw']), everyElement('300'));
        expect(
          rows.map((row) => (row['source'], row['amount'])),
          unorderedEquals(expected),
        );
      });
    }
    test('0x1A ${bus ? '公交' : '轨道'}同键钱包争用槽位或证据冲突时不抵消独立金额', () async {
      for (final (count, previous) in [
        (1, [capture(1, linked: true, second: wallet(2))]),
        (3, [capture(3, linked: true, second: wallet(2))]),
        (2, [capture(2, linked: true, second: wallet(2, amount: 400))]),
        (2, [capture(2, linked: true, second: wallet(1))]),
        (2, [paidTwice, capture(2, linked: true, second: wallet(3))]),
      ]) {
        final restored = await reimportArchiveFields(
          capture(count),
          previousSnapshots: previous,
        );
        final rows = restored.importedRecords.where(
          (row) => row['source'] == 'TU 0x1A',
        );
        expect(rows, hasLength(count));
        expect(rows.map((row) => row['amount']), everyElement('-3.00'));
      }
    });
  }

  test('字段回导保留分别捕获的上下车站线名与原始编码', () async {
    final time = DateTime.utc(2026, 10, 2, 8);
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      buses: [
        BusTransitRecord(
          statusCode: 0,
          entryTime: time,
          exitTime: time.add(const Duration(minutes: 30)),
          entryStationCode: '01',
          exitStationCode: '02',
          entryLineCode: '0010',
          exitLineCode: '0020',
        ),
      ],
      recordProvenance: const {
        'buses[0]': {
          'capturedDisplay': {
            'entry': {'station': '起点甲', 'line': '线路甲'},
            'exit': {'station': '终点乙', 'line': '线路乙'},
          },
        },
      },
    );
    final imported = await reimportArchiveFields(
      snapshot.encode(),
      fields: {
        ArchiveExportField.entryStation,
        ArchiveExportField.exitStation,
        ArchiveExportField.entryLine,
        ArchiveExportField.exitLine,
        ArchiveExportField.entryStationCode,
        ArchiveExportField.exitStationCode,
        ArchiveExportField.entryLineCode,
        ArchiveExportField.exitLineCode,
      },
    );
    expect(imported.importedRecords.single, {
      'entry_station': '起点甲',
      'entry_line': '线路甲',
      'exit_station': '终点乙',
      'exit_line': '线路乙',
      'entry_station_code': '01',
      'exit_station_code': '02',
      'entry_line_code': '0010',
      'exit_line_code': '0020',
    });
  });

  test('旧快照的零时间戳保持日期未知，明确捕获的纪元日期可回导', () async {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final clocks = <Map<String, dynamic>?>[
      null,
      {'civil': '   '},
      {'civil': 'invalid'},
      {'civil': '1970-02-30T00:00:00'},
      {'civil': '1970-01-01T00:00:00+24:90'},
      {'civil': '1970-01-01T00:00:00Z', 'isUtc': false},
      {'civil': '1970-01-01T00:00:00Z', 'conversionOffsetMinutes': 480},
      {'civil': '1970-01-01T01:00:00Z'},
      {'civil': epoch.toIso8601String(), 'basis': 'utc'},
      {'civil': '1969-12-31T19:00:00-05:00'},
      {'civil': '1970-01-01T08:00:00', 'basis': 'parser-local-unverified'},
    ];
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      trips: [
        for (final (sequence, _) in clocks.indexed)
          TransitTrip(
            sequence: sequence,
            time: epoch,
            terminalId: '000102030405',
            amountFen: 200,
            overdraftLimitFen: 0,
            isConsume: true,
            typeName: '消费',
          ),
      ],
    );
    final data = jsonDecode(snapshot.encode()) as Map<String, dynamic>;
    for (final (i, clock) in clocks.indexed) {
      final trip = data['trips'][i] as Map;
      if (clock == null) {
        trip.remove('capturedTimes');
      } else {
        trip['capturedTimes'] = {'time': clock};
      }
    }
    final history = await reimportArchiveFields(jsonEncode(data));
    final rows = history.importedRecords;
    final undated = rows.where((row) => row['time'] == null);
    expect(undated, hasLength(8));
    expect(undated.every((row) => row['time_basis'] == 'unknown'), isTrue);
    expect(
      {
        for (final row in rows.where((r) => r['time'] != null))
          row['time']: row['time_basis'],
      },
      {
        epoch.toIso8601String(): 'UTC+00:00',
        '1969-12-31T19:00:00-05:00': 'UTC-05:00',
        '1970-01-01T08:00:00': 'card_local_unverified',
      },
    );
    final stats = projectGalleryArchiveSpending(history);
    expect(stats.undatedCount, 8);
    expect(stats.daily, {epoch: 400, DateTime.utc(1969, 12, 31): 200});
  });

  test('独立过程扣款保留一票制设施乘行，其他城市同号公交仍是普通消费', () async {
    for (final (city, line, rides) in [
      ('6900', '0703', 1),
      ('6900', '0704', 1),
      ('6900', '0702', 0),
      ('3100', '0703', 0),
    ]) {
      final snapshot = CardSessionSnapshot(
        context: _wallet,
        cardCityCode: '4401',
        processTrips: [
          TUnionTripRecord(
            typeCode: 6,
            appTypeCode: 2,
            cityCode: city,
            terminalId: '0000000000000073',
            lineStationCode: '${line}0000000000',
            time: DateTime(2025, 7, 12, 10, 34),
            amountFen: 100,
            balanceFen: 5000,
          ),
        ],
      ).encode();
      final imported = await reimportArchiveFields(snapshot);
      final summary = projectGalleryArchiveSpending(imported);
      expect(summary.total, 100);
      expect(summary.rideCount, rides, reason: '$city $line');
      expect(
        imported.importedRecords.single['record_type'],
        rides == 1 ? '一票制设施 · 消费' : '单次消费',
      );
    }
  });

  test('未另标上车的一票制设施在字段导回后仍按实际乘行计数', () async {
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      trips: [
        for (final (sequence, amount, line) in [
          (1, 100, '703'),
          (2, 200, '704'),
          (3, 200, '704'),
        ])
          TransitTrip(
            sequence: sequence,
            time: DateTime.utc(2025, 7, 12, 10, sequence),
            terminalId: '000102030405',
            amountFen: amount,
            overdraftLimitFen: 0,
            isConsume: true,
            isEntry: false,
            typeName: '消费',
            cityCode: '6900',
            lineLabel: line,
            appTypeName: '公共汽电车',
          ),
      ],
    ).encode();
    final imported = await reimportArchiveFields(snapshot);
    final summary = projectGalleryArchiveSpending(imported);
    expect(summary.total, 500);
    expect(summary.rideCount, 3);
    expect(
      summary.entries.map((entry) => entry.record['kind']),
      everyElement('facility'),
    );
    expect(
      imported.importedRecords.map((row) => row['line']),
      unorderedEquals(['703', '704', '704']),
    );
  });

  test('独立进站交易不计消费，已核实一票制设施仍保留实际扣款', () async {
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      trips: [
        for (final (sequence, amount, line) in [
          (1, 999, null),
          (2, 160, '702'),
          (3, 150, '701'),
        ])
          TransitTrip(
            sequence: sequence,
            time: DateTime.utc(2026, 11, 30, sequence),
            terminalId: '000102030405',
            amountFen: amount,
            overdraftLimitFen: 0,
            isConsume: true,
            isEntry: true,
            typeName: '消费',
            cityCode: '6900',
            lineLabel: line,
            appTypeName: line == null ? '轨道交通' : '公共汽电车',
            rideStatusName: line == null ? null : '上车',
          ),
      ],
    ).encode();
    final full = await reimportArchiveFields(snapshot);
    expect(
      {
        for (final row in full.importedRecords)
          row['amount_raw']: row['amount'],
      },
      {'999': null, '160': '-1.60', '150': '-1.50'},
    );
    expect(
      full.importedRecords.singleWhere(
        (r) => r['amount_raw'] == '160',
      )['record_type'],
      '上车',
    );
    final summary = projectGalleryArchiveSpending(full);
    expect(summary.total, 150);
    expect(summary.entries.single.record['kind'], 'facility');
    final minimal = await _reimportAmounts(snapshot);
    expect(projectGalleryArchiveSpending(minimal).total, 150);
  });

  test('TU 钱包和过程扣款时钟越界，回导保留有效卡内日并隔离无效日期', () async {
    final epoch = DateTime.utc(2026, 5, 1, 1);
    const clocks = [
      '2026-04-30T25:00:00',
      '2026-02-30T25:00:00',
      '2026-04-30T25:00:00Z',
      '2026-04-30T25:00:00',
    ];
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        trips: [
          for (final (i, amount) in [300, 10, 20, 30].indexed)
            TransitTrip(
              sequence: i + 1,
              time: epoch,
              terminalId: '000102030405',
              amountFen: amount,
              overdraftLimitFen: 0,
              isConsume: true,
              typeName: '消费',
            ),
        ],
        processTrips: [
          TUnionTripRecord(
            typeCode: 6,
            appTypeCode: 2,
            terminalId: '0000300000000001',
            lineStationCode: '00010002000300',
            time: epoch,
            amountFen: 200,
            balanceFen: 13000,
          ),
        ],
      ).encode(),
    );
    for (final (i, civil) in clocks.indexed) {
      data['trips'][i]['capturedTimes']['time'] = {
        'civil': civil,
        'basis': 'parser-local-unverified',
      };
    }
    data['trips'][3]['time'] = 0;
    data['cycle'][0]['capturedTimes']['time'] = {
      'civil': '2026-04-30T09:60:00',
      'basis': 'parser-local-unverified',
    };
    final snapshot = jsonEncode(data);
    final original = capturedHistory([capturedBatch('first', snapshot)]);
    final before = projectGalleryArchiveSpending(original);
    expect(before.total, 560);
    expect(before.daily, {DateTime.utc(2026, 4, 30): 500});
    expect(before.undatedCount, 3);
    for (final omitBasis in [false, true]) {
      final restored = await reimportArchiveFields(
        snapshot,
        fields: ArchiveExportOptions.defaultFields.difference({
          if (omitBasis) ArchiveExportField.timeBasis,
        }),
      );
      final after = projectGalleryArchiveSpending(restored);
      expect(after.total, 560);
      expect(after.daily, before.daily);
      expect(after.undatedCount, 3);
      expect(after.entries.map((e) => e.record['time']), everyElement(isNull));
      for (final row in restored.importedRecords) {
        if (const {'200', '300'}.contains(row['amount_raw'])) {
          expect(row['time'], '2026-04-30');
          if (!omitBasis) expect(row['time_basis'], '卡内日期，时刻未知');
        } else {
          expect(galleryFieldRecordTime(row), isNull);
        }
      }
    }
  });

  test('0x1A 已核实的扣款时钟越界只保留日期，不用日期补造出站时刻', () async {
    final exit = DateTime.utc(2026, 5, 1, 1);
    final data = jsonDecode(
      CardSessionSnapshot(
        context: _wallet,
        rails: [
          TransitRecord(statusCode: 2, exitTime: exit, exitAmountFen: 400),
          TransitRecord(statusCode: 2, exitAmountFen: 10),
          TransitRecord(statusCode: 1, exitTime: exit, exitAmountFen: 20),
        ],
        buses: [
          for (final (minutes, amount) in [(-30, 500), (30, 30)])
            BusTransitRecord(
              statusCode: 0,
              entryTime: exit.add(Duration(minutes: minutes)),
              exitTime: exit,
              transactionAmountFen: amount,
            ),
        ],
      ).encode(),
    );
    for (final row in [...data['rails'], ...data['buses']]) {
      row['capturedTimes']['exitTime'] = {
        'civil': '2026-04-30T20:00:60',
        'basis': 'parser-local-unverified',
      };
    }
    final snapshot = jsonEncode(data);
    final original = capturedHistory([capturedBatch('first', snapshot)]);
    final before = projectGalleryArchiveSpending(original);
    expect(before.total, 900);
    expect(before.daily, {DateTime.utc(2026, 4, 30): 900});
    for (final omit in [
      <ArchiveExportField>{},
      {ArchiveExportField.timeBasis},
      {ArchiveExportField.entryTime, ArchiveExportField.exitTime},
    ]) {
      final restored = await reimportArchiveFields(
        snapshot,
        fields: ArchiveExportOptions.defaultFields.difference(omit),
      );
      final after = projectGalleryArchiveSpending(restored);
      expect(after.total, 900);
      expect(after.daily, before.daily);
      expect(after.entries.map((e) => e.record['time']), everyElement(isNull));
      for (final row in restored.importedRecords) {
        if (const {'400', '500'}.contains(row['amount_raw'])) {
          expect(row['time'], '2026-04-30');
          if (omit.isEmpty) {
            expect(row['exit_time'], exit.toIso8601String());
            expect(row['time_basis'], '卡内日期，进出时间戳仅作核对');
          } else {
            expect(row.containsKey('exit_time'), isFalse);
          }
        } else {
          expect(row['time'], isNull);
          expect(row['amount'], isNull);
        }
      }
    }
    final minimal = await _reimportAmounts(snapshot);
    expect(projectGalleryArchiveSpending(minimal).total, 900);
    for (final keepBasis in [true, false]) {
      final cropped = await reimportArchiveFields(
        snapshot,
        fields: ArchiveExportOptions.defaultFields.difference({
          ArchiveExportField.time,
          if (!keepBasis) ArchiveExportField.timeBasis,
        }),
      );
      final summary = projectGalleryArchiveSpending(cropped);
      expect(summary.total, 900);
      expect(summary.undatedCount, 2);
    }

    // This unzoned entry cannot be compared with the stored UTC exit.
    // Cropping the clock evidence must not validate that field fare.
    data['buses'][0]['capturedTimes']['entryTime'] = {
      'civil': '2026-04-30T19:30:00',
      'basis': 'parser-local-unverified',
    };
    for (final fields in [
      ArchiveExportOptions.defaultFields,
      ArchiveExportOptions.defaultFields.difference({
        ArchiveExportField.timeBasis,
      }),
      {ArchiveExportField.amount, ArchiveExportField.currency},
    ]) {
      final cropped = await reimportArchiveFields(
        jsonEncode(data),
        fields: fields,
      );
      expect(projectGalleryArchiveSpending(cropped).total, 400);
    }
  });

  test('旧 TU 时间戳字段导回保留 UTC 原值，消费不借用 UTC 日期', () async {
    final time = DateTime.utc(2026, 11, 30, 16, 30);
    final raw = CardSessionSnapshot(
      context: _wallet,
      trips: [
        for (final sequence in [1, 2])
          TransitTrip(
            sequence: sequence,
            time: time,
            terminalId: '000102030405',
            amountFen: sequence * 100,
            overdraftLimitFen: 0,
            isConsume: true,
            typeName: '消费',
          ),
      ],
    ).encode();
    final data = jsonDecode(raw) as Map;
    data['trips'][0].remove('capturedTimes');
    final history = await reimportArchiveFields(jsonEncode(data));
    final rows = history.importedRecords;
    expect(
      rows.map((row) => row['time']),
      everyElement(time.toIso8601String()),
    );
    expect(
      rows.map((row) => row['time_basis']),
      unorderedEquals(['stored_epoch_unverified', 'UTC+00:00']),
    );
    final summary = projectGalleryArchiveSpending(history);
    expect(summary.total, 300);
    expect(summary.undatedCount, 1);
    expect(summary.daily, {DateTime.utc(2026, 11, 30): 200});

    final withoutBasis = ArchiveExportOptions.defaultFields.difference({
      ArchiveExportField.timeBasis,
    });
    final selected = await reimportArchiveFields(
      jsonEncode(data),
      fields: withoutBasis,
    );
    final filtered = projectGalleryArchiveSpending(selected);
    expect(filtered.daily, {DateTime.utc(2026, 11, 30): 200});
    expect(filtered.total, 300);
    expect(filtered.undatedCount, 1);
    expect(
      selected.importedRecords.any((row) => row.containsKey('time_basis')),
      isFalse,
    );
  });

  test('二次导出未选时间依据时，旧进出站时间戳不变成卡内日期，仍保留票价', () {
    final encoded = encodeArchiveRecords(
      [
        for (final exit in ['2026-11-30T16:30:00Z', null])
          {
            'source': 'TU 0x1A',
            'record_type': '轨道进出站',
            'time_basis': 'stored_epoch_unverified',
            'entry_time': '2026-11-30T16:10:00Z',
            'exit_time': exit,
            'amount': '-2.50',
            'currency': 'CNY',
          },
      ],
      fields: ArchiveExportOptions.defaultFields.difference({
        ArchiveExportField.timeBasis,
      }),
    );
    final rows = decodeArchiveRecords(encoded).records;
    expect(rows.map(galleryFieldRecordTime), [null, null]);
    expect(rows.map((row) => archiveFieldDebit(row)?.amount), [250, null]);
  });

  test('仅进站的轨道和公交应用记录不导出扣款，保留已完成票价', () async {
    final yesterday = DateTime.utc(2026, 10, 1);
    final today = DateTime.utc(2026, 10, 2);
    final snapshot = CardSessionSnapshot(
      context: _wallet,
      rails: [
        TransitRecord(
          statusCode: 1,
          entryTime: today,
          exitTime: yesterday,
          exitAmountFen: 900,
        ),
        TransitRecord(statusCode: 2, exitTime: today, exitAmountFen: 300),
      ],
      buses: [
        BusTransitRecord(
          statusCode: 0,
          entryTime: today,
          transactionAmountFen: 150,
        ),
        BusTransitRecord(
          statusCode: 0,
          exitTime: today,
          transactionAmountFen: 200,
        ),
      ],
    ).encode();
    final history = await reimportArchiveFields(snapshot);
    final amounts = {
      for (final row in history.importedRecords)
        row['amount_raw']: row['amount'],
    };
    expect(amounts, {'900': null, '150': null, '300': '-3.00', '200': '-2.00'});
    final minimal = await _reimportAmounts(snapshot);
    expect(projectGalleryArchiveSpending(minimal).total, 500);
  });
}

Future<ArchiveHistoryResult> _reimportAmounts(String snapshot) =>
    reimportArchiveFields(
      snapshot,
      fields: {ArchiveExportField.amount, ArchiveExportField.currency},
    );
