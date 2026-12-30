import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tft_balances.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/shared/domain/tft_balance_source.dart';

ApplicationEvidence _local(Map<String, Object?> months, {int? fen}) =>
    ApplicationEvidence.succeeded(
      'tft',
      '天府通',
      balanceFen: fen,
      payload: ReadResult(
        info: CardInfo()..isTFT = true,
        records: const [],
        extras: CardExtras()
          ..slots.addAll({'tft.statsCount': 31, 'tft.monthlyCounts': months}),
      ),
    );

void main() {
  final november = DateTime.utc(2026, 11, 30, 15, 59);
  final december = DateTime.utc(2026, 11, 30, 16);

  test('只认同次已确认的天府通和 TU 钱包，电子现金和被拒绝的应用不能替代', () {
    final tu = ApplicationEvidence.succeeded('tu', '交通联合', balanceFen: 800);
    expect(TftBalances.fromApplications([tu], november), isNull);
    expect(
      TftBalances.fromApplications([
        tu,
        ApplicationEvidence.rejected('tft', '天府通'),
      ], november),
      isNull,
    );
    final single = TftBalances.fromApplications([
      ApplicationEvidence.rejected('tu', '交通联合'),
      ApplicationEvidence.succeeded('tuCash', '电子现金', balanceFen: 23),
      _local({}, fen: 0),
    ], november)!;
    expect(single.kind, TftCardKind.standalone);
    expect(single.localFen, 0);
    expect(single.tuFen, isNull);
    expect(single.remainingTrips, isNull);
  });

  test('按成都读卡月份取余次，月界与零值在快照恢复后保持一致', () {
    final evidence = [
      ApplicationEvidence.succeeded('tu', '交通联合', balanceFen: 0),
      _local({'2026-11': 5, '2026-12': 0}, fen: -20),
    ];
    final restored = ApplicationEvidence.parseList(
      jsonDecode(jsonEncode(evidence)),
    );
    for (final apps in [evidence, restored]) {
      final earlier = TftBalances.fromApplications(apps, november)!;
      expect(earlier.kind, TftCardKind.tunion);
      expect(earlier.tuFen, 0);
      expect(earlier.localFen, -20);
      expect(earlier.remainingTrips, 5);
      expect(TftBalances.fromApplications(apps, december)!.remainingTrips, 0);
      expect(TftBalances.fromApplications(apps, null)!.remainingTrips, isNull);
    }
  });

  test('缺失或异常余次不借用其他月份、地铁累计次数或钱包金额', () {
    for (final invalid in [null, '4', -1, 65536, 1.5]) {
      final balance = TftBalances.fromApplications([
        ApplicationEvidence.confirmed('tu', '交通联合'),
        _local({'2026-11': invalid, '2026-12': 8}, fen: 200),
      ], november)!;
      expect(balance.kind, TftCardKind.tunion);
      expect(balance.tuFen, isNull);
      expect(balance.remainingTrips, isNull);
    }
  });
}
