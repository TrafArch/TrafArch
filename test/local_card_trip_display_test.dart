import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_record_count.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/card_records_export.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/local_application_capture.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_field_round_trip.dart';
import 'support/test_database.dart';

ApduRecord _trip({
  int recordNumber = 1,
  int? fileSelector,
  int statusCode = 0,
  int posType = 0x09,
  int balanceDelta = -320,
  DateTime? timestamp,
  bool isMetro = false,
  bool isBus = false,
  int cityCode = 0,
  String? terminalHex,
  List<int>? rawBody,
}) {
  final record = ApduRecord()
    ..recordNumber = recordNumber
    ..fileSelector = fileSelector ?? TripFile.metro.p2
    ..statusCode = statusCode
    ..posType = posType
    ..balanceDelta = balanceDelta
    ..timestamp = timestamp ?? DateTime(2026, 10, 21, 12, 30)
    ..isMetro = isMetro
    ..isBus = isBus
    ..cityCode = cityCode
    ..terminalHex = terminalHex
    ..type = 2;
  if (rawBody != null) record.rawBody = Uint8List.fromList(rawBody);
  return record;
}

ParsedCard _whctcCard({List<ApduRecord> trips = const []}) {
  final info = CardInfo()
    ..isWHCTC = true
    ..cardNumber = '0102030405'
    ..cityCode = 5210
    ..balance = 1000;
  return ParsedCard(
    parserId: CardParserIds.localCard,
    parserName: '地方交通卡 · 武汉通',
    info: const TUnionCardInfo(applicationSerial: '0102030405'),
    transactions: const [],
    localCard: ReadResult(info: info, records: trips, extras: CardExtras()),
  );
}

ParsedCard _walletCard(
  String parser, {
  required List<ApduRecord> localTrips,
  List<TUnionTransaction> tuTrips = const [],
}) {
  final info = CardInfo()
    ..cardNumber = parser == CardParserIds.shenzhenTunion
        ? '4045620583'
        : '9534635882'
    ..currencyCode = 'CNY';
  if (parser == CardParserIds.lingnanTong ||
      parser == CardParserIds.lingnanTunion) {
    info.isLNT = true;
  } else {
    info.isSZT = true;
  }
  return ParsedCard(
    parserId: parser,
    parserName: info.cardKindLabel,
    info: TUnionCardInfo(
      issuerId: parser == CardParserIds.lingnanTong
          ? '01015100'
          : '0200290012345678',
      applicationSerial: parser == CardParserIds.lingnanTong
          ? '9534635882'
          : parser == CardParserIds.lingnanTunion
          ? '00310487039534635882'
          : '00310487040000000001',
    ),
    transactions: tuTrips,
    transactionFileObserved: tuTrips.isNotEmpty,
    localCard: ReadResult(
      info: info,
      records: localTrips,
      extras: CardExtras(),
    ),
  );
}

void main() {
  group('local_card_trip_presenter', () {
    test('岭南通推断年份和未知秒数只作展示，不伪造行程端点', () {
      final record = _trip(
        posType: 0x09,
        balanceDelta: -100,
        timestamp: DateTime.utc(2024, 10, 27, 21, 13),
        isMetro: true,
        rawBody: [0x00, 0x0B],
      );
      final presentation = describeLocalTrip(
        record,
        currencySymbol: '¥',
        profile: LocalTripProfile.lingnan,
      );
      expect(presentation.mode, TripModeFilter.rail);
      expect(presentation.info.timeText, '2024-10-27 21:13（年份推断，秒未知）');
      expect(presentation.journeyEvent!.endpoint.time, isNull);
      expect(presentation.info.amountText, '-¥1.00');
      final old = {
        'recordNumber': 1,
        'fileSelector': 0xC4,
        'timestamp': record.timestamp.millisecondsSinceEpoch,
        'subtype': 9,
        'amountDelta': -100,
        'isMetro': true,
        'rawBody': [0, 11],
      };
      final restored = restoreLocalTripRecord(
        old,
        profile: localTripProfileOf(old, cardType: 'lingnanTong'),
      )!;
      expect(restored.timestamp.hour, 21);
      expect(restored.balanceDelta, -100);
      expect(restored.posType, 9);
    });

    test('深圳通 SFI 18 不按文件号猜地铁和站点', () {
      final record = _trip(balanceDelta: -300, rawBody: [0x00, 0x17]);
      final trip = describeLocalTrip(
        record,
        currencySymbol: '¥',
        profile: LocalTripProfile.shenzhen,
      );
      expect(trip.source, LocalTripSourceFilter.shenzhen);
      expect(trip.mode, TripModeFilter.other);
      expect(trip.info.category, isNull);
      expect(trip.info.amountText, '-¥3.00');
    });

    test('通用行程适配票据卡：消费、序号、时间、金额与详情字段', () {
      final record = _trip(
        recordNumber: 2,
        posType: 0x06,
        balanceDelta: -1000,
        timestamp: DateTime(2026, 10, 21, 12, 30),
        terminalHex: '123456789012',
        rawBody: [0x00, 0x02],
      );
      final presentation = describeLocalTrip(record, currencySymbol: '¥');
      expect(presentation.source, LocalTripSourceFilter.metro);
      expect(presentation.mode, TripModeFilter.rail);
      expect(presentation.info.title, '消费 · 序号 2');
      expect(presentation.info.timeText, '2026-10-21 12:30:00');
      expect(presentation.info.amountText, '-¥10.00');
      expect(presentation.info.isConsume, isTrue);
      expect(presentation.info.subText, isNull);
      expect(presentation.info.fields, contains(('记录类型', '消费')));
      expect(presentation.info.fields, contains(('交易序号', '2')));
      expect(
        presentation.info.fields.map((field) => field.$1),
        isNot(contains('类型字节')),
      );
      expect(presentation.info.fields, contains(('终端 HEX', '123456789012')));
      expect(presentation.journeyEvent!.endpoint.time!.year, 2026);
    });

    test('公交行程按 isBus 映射方式，充值按平衡增量展示为正', () {
      final bus = describeLocalTrip(
        _trip(isBus: true, fileSelector: TripFile.bus.p2, balanceDelta: -200),
        currencySymbol: '¥',
      );
      expect(bus.mode, TripModeFilter.bus);
      expect(bus.source, LocalTripSourceFilter.bus);
      final recharge = describeLocalTrip(
        _trip(posType: 0x02, balanceDelta: 5000),
        currencySymbol: '¥',
      );
      expect(recharge.mode, TripModeFilter.other);
      expect(recharge.info.title, '充值');
      expect(recharge.info.amountText, '+¥50.00');
      expect(recharge.info.isConsume, isFalse);
    });

    test('武汉通未知交易码保留原金额，不能仅凭正数识别为充值', () {
      final profile = localTripProfileOf({'profile': 'wuhan'});
      final unknown = describeLocalTrip(
        _trip(posType: 0xFE, balanceDelta: 5000),
        currencySymbol: '¥',
        profile: profile,
      );
      expect(unknown.info.title, '交易');
      expect(unknown.info.fields, contains(('卡内交易序号', '未知')));
      expect(unknown.info.isRecharge, isFalse);
      expect(unknown.info.amountText, '+¥50.00');
      expect(unknown.mode, TripModeFilter.other);
    });

    test('未知时间与缺失原始字节：时间未知、金额为空、不展示余额', () {
      final unknown = describeLocalTrip(
        _trip(
          balanceDelta: 0,
          timestamp: DateTime.fromMillisecondsSinceEpoch(0),
        ),
        currencySymbol: '¥',
      );
      expect(unknown.info.timeText, isNull);
      expect(unknown.info.amountText, isNull);
      expect(unknown.info.rawHex, isNull);
      expect(unknown.journeyEvent!.endpoint.time, isNull);
      expect(
        projectJourneys([unknown.journeyEvent!]).single.balanceAfterText,
        isNull,
      );
    });

    test('快照中的越界时间统一按未知展示，保留金额与原文', () {
      for (final timestamp in [8640000000000001, -9223372036854775808]) {
        final fields = {
          'timestamp': timestamp,
          'recordNumber': 1,
          'balanceDelta': -150,
          'rawBody': [1, 2, 3],
        };
        for (final restored in [
          restoreLocalTripRecord(fields)!,
          restoreApplicationRecord(fields),
        ]) {
          final trip = describeLocalTrip(restored, currencySymbol: '¥');
          expect(trip.info.timeText, isNull);
          expect(trip.dateText, '日期未知');
          expect(trip.info.amountText, '-¥1.50');
          expect(trip.info.rawHex, '010203');
        }
        expect(fields['timestamp'], timestamp);
      }
    });

    test('天府通换算当地时间越界时保留原始时刻，不显示错误日期', () {
      final record = restoreLocalTripRecord({
        'timestamp': 8640000000000000,
        'utc': true,
        'recordNumber': 1,
        'balanceDelta': -150,
      }, profile: LocalTripProfile.tft)!;
      final trip = describeLocalTrip(
        record,
        currencySymbol: '¥',
        profile: LocalTripProfile.tft,
      );
      expect(trip.info.timeText, isNull);
      expect(trip.journeyEvent?.endpoint.time, isNull);
      expect(record.timestamp.millisecondsSinceEpoch, 8640000000000000);
    });

    test('归档字段还原：restoreLocalTripRecord 往返保留关键字段', () {
      final original = _trip(
        recordNumber: 3,
        posType: 0x06,
        balanceDelta: -1000,
        timestamp: DateTime(2026, 10, 21, 12, 30),
        isBus: true,
        terminalHex: '123456789012',
        rawBody: [0x00, 0x03, 0x01],
      );
      final fields = <String, dynamic>{
        'recordNumber': original.recordNumber,
        'fileSelector': original.fileSelector,
        'statusCode': original.statusCode,
        'posType': original.posType,
        'timestamp': original.timestamp.millisecondsSinceEpoch,
        'balanceDelta': original.balanceDelta,
        'cityCode': original.cityCode,
        'isMetro': original.isMetro,
        'isBus': original.isBus,
        'label': original.label,
        'terminalHex': original.terminalHex,
        'rawBody': original.rawBody == null
            ? null
            : List<int>.of(original.rawBody!),
      };
      final restored = restoreLocalTripRecord(fields);
      expect(restored, isNotNull);
      expect(restored!.recordNumber, 3);
      expect(restored.posType, 0x06);
      expect(restored.balanceDelta, -1000);
      expect(restored.isBus, isTrue);
      expect(restored.terminalHex, '123456789012');
      final presentation = describeLocalTrip(restored, currencySymbol: '¥');
      expect(presentation.mode, TripModeFilter.bus);
      expect(presentation.info.rawHex, '000301');
      expect(restoreLocalTripRecord(const {}), isNull);
    });
  });

  for (final parser in [
    CardParserIds.lingnanTong,
    CardParserIds.lingnanTunion,
    CardParserIds.shenzhenTunion,
  ]) {
    if (parser != CardParserIds.lingnanTong) {
      test('$parser 的交通联合流水仍使用 TU 行程分析', () {
        final card = _walletCard(
          parser,
          localTrips: [_trip(balanceDelta: -100)],
          tuTrips: [
            TUnionTransaction(
              sequence: 1,
              overdraftLimitFen: 0,
              amountFen: 200,
              rawType: 0x06,
              terminalId: '1234567890123456',
              time: DateTime(2026, 10, 31, 12, 30),
              recordNumber: 1,
              rawHex: '0001',
            ),
          ],
        );
        final view = ScanPresentation(
          TransitReadOutcome(card),
          KnowledgeBase.empty(),
        );
        expect(view.analysis, isNotNull);
        expect(view.analysis!.trips, hasLength(1));
        expect(view.localReadResult!.trips, hasLength(1));
      });
    }
  }

  test('岭南通旧快照和深圳通新快照独立投影为票据，不改写原文', () {
    final oldLingnan = {
      'recordNumber': 1,
      'fileSelector': 0xC4,
      'timestamp': DateTime.utc(2024, 10, 27, 21, 13).millisecondsSinceEpoch,
      'subtype': 0x09,
      'amountDelta': -100,
      'isMetro': true,
      'rawBody': [0, 11],
    };
    final shenzhen = {
      'profile': 'shenzhen',
      'recordNumber': 2,
      'fileSelector': 0xC4,
      'timestamp': DateTime(2026, 10, 31, 12, 34).millisecondsSinceEpoch,
      'posType': 0x09,
      'balanceDelta': -300,
      'rawBody': [0, 23],
    };
    final snapshot = CardSessionSnapshot(
      extensions: {
        'lingnanTong': {
          'records': [oldLingnan],
        },
        'shenzhenTong': {
          'records': [shenzhen],
        },
      },
    );
    final encoded = snapshot.encode();
    final decoded = CardSessionSnapshot.decodeResult(encoded);
    final batch = ArchiveBatchEvidence(
      id: 'dual-wallet',
      readAt: DateTime(2026, 11, 11).millisecondsSinceEpoch,
      storedParseVersion: snapshot.parseVersion,
      origin: 'read',
      timeSource: 'captured',
      decoded: decoded,
      issues: const [],
    );
    final local = ArchiveHistory.projectLocalCardRecords([batch]);
    expect(local.map((r) => r.cardType).toSet(), {
      'lingnanTong',
      'shenzhenTong',
    });
    final lingnan = local.singleWhere((r) => r.cardType == 'lingnanTong');
    final szt = local.singleWhere((r) => r.cardType == 'shenzhenTong');
    expect(
      localTripProfileOf(lingnan.fields, cardType: lingnan.cardType),
      LocalTripProfile.lingnan,
    );
    expect(
      restoreLocalTripRecord(
        lingnan.fields,
        profile: LocalTripProfile.lingnan,
      )!.balanceDelta,
      -100,
    );
    expect(
      restoreLocalTripRecord(
        szt.fields,
        profile: LocalTripProfile.shenzhen,
      )!.balanceDelta,
      -300,
    );
    expect(decoded.snapshot!.encode(), encoded);
  });

  test('旧苏州计次卡只有地方卡摘要时，不把旧值当作人民币扣款或推算次数', () async {
    final snapshot = CardSessionSnapshot(
      extensions: {
        'localCardTrips': {
          'cardKindLabel': '苏州·计次卡',
          'version': 1,
          'records': [
            for (final slot in [1, 2])
              {
                'recordNumber': slot,
                'fileSelector': 0xC4,
                'timestamp': 0,
                'posType': 0x02,
                'isMetro': true,
                'balanceDelta': slot == 1 ? -1 : 0,
                if (slot == 2) 'tripDelta': -2,
              },
          ],
        },
      },
    ).encode();
    final imported = await reimportArchiveFields(snapshot);
    expect(projectGalleryArchiveSpending(imported).total, 0);
    final rows = imported.importedRecords;
    expect(rows, hasLength(2));
    expect(rows.map((r) => r['source']), everyElement('苏州计次卡流水'));
    expect(rows.map((r) => r['currency']), everyElement(isNull));
    expect(rows.map((r) => r['amount']), everyElement(isNull));
    final legacy = rows.singleWhere((r) => r['amount_raw'] == '-1');
    expect(legacy['amount_unit'], 'unknown');
    expect(legacy['record_type'], '交易');
    final counted = rows.singleWhere((r) => r['amount_raw'] == '-2');
    expect(counted['amount_unit'], '次');
    expect(counted['record_type'], '扣次');

    final repo = CardRepository(testDatabase());
    await repo.saveIdentity(
      fingerprint: 'test:legacy-cika',
      identity: const CardArchiveIdentity(cardType: CardTypes.localCard),
      sessionDataJson: snapshot,
    );
    final history = (await ArchiveHistory(repo).loadAll()).single;
    final text = buildArchiveHistoryExport([history]);
    expect(text, isNot(contains('¥0.01')));
    expect(text, contains('次数变化未知'));
    expect(text, contains('次数变化 -2 次'));
    final old = history.localCardRecords.singleWhere(
      (row) => row.fields['recordNumber'] == 1,
    );
    expect(old.fields['balanceDelta'], -1);
  });

  test('旧深圳通本地快照仍按深圳通来源展示，不按 SFI 18 推断地铁', () {
    final snapshot = CardSessionSnapshot(
      extensions: {
        'localCardTrips': {
          'cardKindLabel': '深圳通',
          'records': [
            {
              'recordNumber': 1,
              'fileSelector': 0xC4,
              'timestamp': DateTime(
                2026,
                10,
                31,
                12,
                34,
              ).millisecondsSinceEpoch,
              'balanceDelta': -300,
              'rawBody': [0, 23],
            },
          ],
        },
      },
    );
    final raw = snapshot.encode();
    final decoded = CardSessionSnapshot.decodeResult(raw);
    final batch = ArchiveBatchEvidence(
      id: 'old-szt',
      readAt: DateTime(2026, 11, 11).millisecondsSinceEpoch,
      storedParseVersion: snapshot.parseVersion,
      origin: 'read',
      timeSource: 'captured',
      decoded: decoded,
      issues: const [],
    );
    final row = ArchiveHistory.projectLocalCardRecords([batch]).single;
    expect(
      localTripProfileOf(row.fields, cardType: row.cardType),
      LocalTripProfile.shenzhen,
    );
    final presentation = describeLocalTrip(
      restoreLocalTripRecord(row.fields, profile: LocalTripProfile.shenzhen)!,
      currencySymbol: '¥',
      profile: LocalTripProfile.shenzhen,
    );
    expect(presentation.mode, TripModeFilter.other);
    expect(decoded.snapshot!.encode(), raw);
  });

  for (final parser in [
    CardParserIds.lingnanTong,
    CardParserIds.lingnanTunion,
    CardParserIds.shenzhenTunion,
  ]) {
    test('归档 $parser 冻结本地流水且可恢复票据字段', () async {
      final repository = CardRepository(testDatabase());
      final controller = ArchiveController(
        repository,
        const MethodChannelLogExporter(),
        (_) {},
      );
      addTearDown(controller.dispose);
      final card = _walletCard(
        parser,
        localTrips: [
          _trip(recordNumber: 1, balanceDelta: -100, rawBody: [0, 11]),
        ],
      );
      controller.stage(
        ScanPresentation(TransitReadOutcome(card), KnowledgeBase.empty()),
        'wallet-capture',
        DateTime.utc(2026, 11, 11),
        const [],
      );
      final pending = controller.pending;
      expect(pending, isNotNull);
      expect(pending!.transactionCount, 1);
      final snapshot = CardSessionSnapshot.decodeResult(
        pending.sessionDataJson!,
      ).snapshot!;
      final section = parser == CardParserIds.shenzhenTunion
          ? 'shenzhenTong'
          : 'lingnanTong';
      final fields =
          (snapshot.extensions[section] as Map)['records'][0]
              as Map<String, dynamic>;
      final profile = localTripProfileOf(fields, cardType: section);
      expect(
        restoreLocalTripRecord(fields, profile: profile)!.balanceDelta,
        -100,
      );
      expect(snapshot.encode(), pending.sessionDataJson);
      expect(await controller.accept(pending.pendingSaveId), isTrue);
      final saved = (await repository.getAllCards()).single;
      final history = await ArchiveHistory(repository).load(saved.id);
      expect(ArchiveRecordCount.fromHistory(history).savedRecordCount, 1);
      final projected = history.localCardRecords
          .where((r) => r.cardType == section)
          .toList();
      expect(projected, hasLength(1));
      expect(
        restoreLocalTripRecord(
          projected.single.fields,
          profile: profile,
        )!.balanceDelta,
        -100,
      );
      final exported = buildArchiveHistoryExport([history]);
      expect(exported, contains('地方交通卡行程（1 条）'));
      expect(exported, contains('-¥1.00'));
      final selected = projectArchiveRecords([history]);
      expect(selected, hasLength(1));
      expect(
        selected.single['source'],
        parser == CardParserIds.shenzhenTunion ? '深圳通流水' : '岭南通流水',
      );
      expect(selected.single['amount'], '-1.00');
      expect(selected.single['currency'], 'CNY');
    });
  }

  test('归档保存 localCardTrips 扩展并可导出', () async {
    final repository = CardRepository(testDatabase());
    final controller = ArchiveController(
      repository,
      const MethodChannelLogExporter(),
      (_) {},
    );
    addTearDown(controller.dispose);
    final card = _whctcCard(
      trips: [
        _trip(
          recordNumber: 1,
          posType: 0x06,
          balanceDelta: -1000,
          timestamp: DateTime(2026, 10, 21, 12, 30),
          terminalHex: '123456789012',
        ),
      ],
    );
    controller.stage(
      ScanPresentation(TransitReadOutcome(card), KnowledgeBase.empty()),
      'whctc-capture',
      DateTime.utc(2026, 10, 26),
      const [],
    );
    final pending = controller.pending!;
    expect(pending.transactionCount, 1);
    final captured = pending.sessionDataJson!;
    final decoded = CardSessionSnapshot.decodeResult(captured).snapshot!;
    expect(decoded.extensions['localCardTrips'], isA<Map<String, dynamic>>());
    expect(decoded.encode(), captured);
    expect(await controller.accept(pending.pendingSaveId), isTrue);

    final saved = (await repository.getAllCards()).single;
    final history = await ArchiveHistory(repository).load(saved.id);
    final local = history.localCardRecords
        .where((record) => record.cardType == 'localCardTrips')
        .toList();
    expect(local, hasLength(1));
    expect(restoreLocalTripRecord(local.single.fields), isNotNull);

    final exported = buildArchiveHistoryExport([history]);
    expect(exported, contains('地方交通卡行程（1 条）'));
    expect(exported, contains('· 消费\n'));
    expect(exported, isNot(contains('消费 · 序号 1')));
    expect(exported, contains('-¥10.00'));
  });
}
