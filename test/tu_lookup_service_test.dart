import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';

import 'support/tu_scenario.dart';

void main() {
  late TuLookupService lookup;
  late TuStationRepository repository;
  setUp(() {
    final db = tuScenario((data) {
      data.add('2220', '22200801', 'M0.i0.a', '测试线', '完整键站', prefix: '222008');
      data.add('1121', '112100060032', 'M0.i0.a', '测试线', '长键站');
      data.add('1121', '00060032', 'M0.i0.a', '测试线', '短键站');
      data.add('6020', '602000020208', 'M0.e0.a', '测试线', '甲站');
      data.add('6020', '602000020208', 'M0.e0.a', '测试线', '乙站');
      data.add('3310', '331000020001', 'M0.W.a', '测试线', '新站');
      data.aliases.addAll([
        for (final (field, target) in [
          ('M0.t.a', '00029999'),
          ('M0.s.a', '00020001'),
        ])
          {
            'source_field': field,
            'source_key': 'ABC000000001',
            'raw_value': target,
          },
      ]);
      data.history.add({
        'source_field': 'M0.W.b',
        'source_key': '331000020001',
        'raw_value': [
          [
            {r'$date_literal': '2020-01-01T00:00:00Z'},
            '*',
            '*',
            '旧站',
          ],
        ],
      });
    });
    addTearDown(db.close);
    repository = TuStationRepository(db);
    lookup = TuLookupService(repository);
  });

  test('complete keys take precedence and conflicts remain ambiguous', () {
    final table = StationCodeTable.empty.withLive(
      TuRegionLiveSource(repository),
    );
    expect(
      table
          .matchLineStationField(cityCode: '2220', field: '08010000000000')
          .stationName,
      '完整键站',
    );
    final hit = lookup.resolveCycle(
      city: '1121',
      field: '00060032000000',
      appType: 1,
    );
    expect(hit.stationName, '长键站');
    expect(hit.entry?.sourceKey, '112100060032');
    final conflict = lookup.resolveCycle(
      city: '6020',
      field: '00020208000000',
      appType: 1,
    );
    expect(conflict.confidence, StationMatchConfidence.ambiguous);
    expect(
      conflict.candidates.map((e) => e.station),
      unorderedEquals(['甲站', '乙站']),
    );
  });

  test(
    'terminal aliases respect source priority, city and the history cutoff',
    () {
      final cutoff = DateTime.utc(2020);
      final before = lookup.resolveBasic(
        city: '3310',
        terminal: 'ABC000000001',
        time: cutoff.subtract(const Duration(microseconds: 1)),
      );
      expect(before.stationName, '旧站');
      final floating = lookup.resolveBasic(
        city: '3310',
        terminal: 'ABC000000001',
        time: cutoff.subtract(const Duration(microseconds: 1)),
        wallClockUsesUtcCarrier: true,
      );
      expect(floating.stationName, '新站');
      expect(before.lineName, '测试线');
      expect(
        before.evidence.map((e) => e.sourceField),
        containsAll(['M0.s.a', 'M0.W.b']),
      );
      final at = lookup.resolveBasic(
        city: '3310',
        terminal: 'ABC000000001',
        time: cutoff,
      );
      expect(at.stationName, '新站');
      expect(at.entry?.sourceKey, '331000020001');
      expect(
        lookup.resolveBasic(city: '3370', terminal: 'ABC000000001').isUnmatched,
        isTrue,
      );
    },
  );

  test(
    'unknown app types and different namespaces never enter rail lookup',
    () {
      for (final type in [null, 0, 2, 0x39, 0xFF]) {
        expect(
          lookup
              .resolveCycle(
                city: '2220',
                field: '08010000000000',
                appType: type,
              )
              .isUnmatched,
          isTrue,
        );
      }
      expect(
        lookup
            .resolveCycle(city: null, field: '08010000000000', appType: 1)
            .isUnmatched,
        isTrue,
      );
      expect(
        lookup.resolveRailKey(city: '3040', key: '22200801').isUnmatched,
        isTrue,
      );
      expect(
        lookup
            .resolveBasic(city: '3310', terminal: '0000413101784816')
            .isUnmatched,
        isTrue,
      );
      expect(
        lookup
            .resolveCycle(
              city: '3310',
              field: '00000000000000',
              terminalId: '413101784816',
              appType: 1,
            )
            .isUnmatched,
        isTrue,
      );
    },
  );
}
