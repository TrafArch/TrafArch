import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_reader.dart';

import 'support/archive_field_round_trip.dart';

void main() {
  test('设备当地跳过 02:30 时，钱包读取、备份与字段导出保留卡内民用时刻', () async {
    final raw = [
      0,
      1,
      0,
      0,
      0,
      0,
      0,
      0,
      200,
      6,
      0x12,
      0x34,
      0x56,
      0x78,
      0x90,
      0x12,
      0x20,
      0x26,
      3,
      8,
      2,
      0x30,
      0,
    ];
    final tx = CommonUnitTu.decodeWalletTransaction(
      raw,
      recordNumber: 1,
      // Model a device whose spring transition advances 02:30 to 03:30.
      localCalendar: (y, m, d, h, min, s) =>
          DateTime.utc(y, m, d, h + 1, min, s),
    )!;
    expect(tx.wallClockUsesUtcCarrier, isTrue);
    expect(tx.time.hour, 2);
    final analysis = AnalysisEngine(KnowledgeBase.empty()).analyze(
      ParsedCard(
        parserName: '交通联合',
        info: const TUnionCardInfo(),
        transactions: [tx],
      ),
    );
    final snapshot = CardSessionSnapshot(
      trips: analysis.trips,
      context: const ArchiveContext(timeZoneOffsetMinutes: -420),
    );
    final encoded = snapshot.encode();
    final decoded = CardSessionSnapshot.decode(encoded)!.trips.single;
    expect(decoded.wallClockUsesUtcCarrier, isTrue);
    expect(decoded.time, tx.time);
    final history = await reimportArchiveFields(encoded);
    final row = projectArchiveRecords([history]).single;
    expect(row['time'], '2026-03-08T02:30:00.000');
    expect(row['time_basis'], 'card_local_unverified');

    // An older capture with an explicit UTC basis keeps its verified UTC time.
    final old = jsonDecode(encoded) as Map<String, dynamic>;
    old['trips'][0]['capturedTimes']['time'] = {
      'civil': '2026-03-08T02:30:00.000Z',
      'basis': 'utc',
      'conversionOffsetMinutes': 0,
    };
    final original = jsonEncode(old);
    final preserved = CardSessionSnapshot.decode(original)!;
    expect(preserved.trips.single.wallClockUsesUtcCarrier, isFalse);
    expect(preserved.encode(), original);
    final prior = projectArchiveRecords([await reimportArchiveFields(original)])
        .single;
    expect(prior['time'], '2026-03-08T02:30:00.000Z');
    expect(prior['time_basis'], 'UTC+00:00');
  });
}
