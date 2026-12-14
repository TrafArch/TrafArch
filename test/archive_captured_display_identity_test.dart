import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';

void main() {
  test('当前快照只解码一次，相同原文的批次仍保留独立的解析版本和诊断', () {
    final raw = _payload('trips');
    final history = ArchiveHistory.project(
      ArchiveRows(
        card: _card.copyWith(sessionDataJson: Value(raw)),
        batches: [
          for (final version in [7, 8])
            CardReadBatch(
              id: 'v$version',
              cardId: _card.id,
              cardFingerprint: _card.cardFingerprint,
              readAt: version,
              parseVersion: version,
              payloadJson: raw,
            ),
        ],
      ),
    );
    expect(history.records.single.sources.map((s) => s.batchId), ['v8', 'v7']);
    expect(history.batches.first.decoded, same(history.latestCapture));
    expect(history.batches.last.decoded, same(history.latestCapture));
    expect(
      history.batches.first.issues.where((i) => i.path == 'parseVersion'),
      isEmpty,
    );
    expect(
      history.batches.last.issues.where((i) => i.path == 'parseVersion'),
      hasLength(1),
    );
    expect(
      () => history.records.single.sources.clear(),
      throwsUnsupportedError,
    );
  });

  test('幸存的损坏快照也只解码一次，诊断和原文可追溯', () {
    final history = ArchiveHistory.project(
      ArchiveRows(
        card: _card.copyWith(sessionDataJson: const Value('{broken')),
        batches: const [],
      ),
    );
    expect(history.batches.single.decoded, same(history.latestCapture));
    expect(history.batches.single.decoded.rawJson, '{broken');
    expect(history.batches.single.issues, isNotEmpty);
    expect(history.records, isEmpty);
  });

  test('当前余额复用已核验的快照，币种不符时仍拒绝该来源', () {
    final captured = jsonDecode(_payload('trips')) as Map<String, dynamic>;
    captured['context']['observedFields'] = {'balanceFen': true};
    captured['observations'] = {'balanceFen': 9000, 'currencyCode': 'CNY'};
    final card = _card.copyWith(
      sessionDataJson: Value(jsonEncode(captured)),
      currencyCode: const Value('CNY'),
      balanceFen: const Value(9000),
    );
    final history = ArchiveHistory.project(
      ArchiveRows(card: card, batches: []),
    );
    final snapshot = history.latestCapture!.snapshot!;
    expect(history.balanceSnapshot, same(snapshot));
    final other = ArchiveHistory.project(
      ArchiveRows(
        card: card.copyWith(currencyCode: const Value('HKD')),
        batches: [],
      ),
    );
    expect(other.balanceSnapshot, isNull);
  });

  test('单个批次内的相同原文按路径保留，两批同名路径仍核对全部字段', () {
    final envelope = jsonDecode(_payload('trips')) as Map<String, dynamic>;
    final rows = envelope['trips'] as List;
    rows.addAll([null, rows.single]);
    final batch = _history([jsonEncode(envelope)]).batches.single;
    final other = _history([_payload('trips', raw: '001100')]).batches.single;
    final one = ArchiveHistory.projectRecords([
      batch,
    ], preserveOccurrences: true);
    expect(one.map((r) => r.sources.single.path), ['trips[0]', 'trips[2]']);
    final both = ArchiveHistory.projectRecords([
      batch,
      other,
    ], preserveOccurrences: true);
    expect(both, hasLength(3));
    expect(
      both.map((r) => r.fields['rawHex']),
      unorderedEquals(['000001', '000001', '001100']),
    );
  });

  for (final section in ['trips', 'rails', 'buses', 'cycle']) {
    test('$section新显示证据不拆分同一原始记录且保留各批原文来源', () {
      final payloads = [
        _payload(section, referenceVersion: 'v0'),
        _payload(
          section,
          display: const {'line': '旧显示', 'station': '甲站'},
          referenceVersion: 'v1',
        ),
        _payload(
          section,
          display: const {'line': '新显示', 'station': '乙站'},
          referenceVersion: 'v2',
        ),
      ];
      final history = _history(payloads);
      expect(history.records, hasLength(1));
      final record = history.records.single;
      expect(
        record.sources.map((source) => source.batchId),
        containsAll(['batch-0', 'batch-1', 'batch-2']),
      );
      expect(record.sources, hasLength(3));
      expect(record.fields['rawHex'], '000001');
      expect(record.fields['futureRawField'], {'code': '0010'});
      expect(record.fields['capturedDisplay'], {
        'line': '新显示',
        'station': '乙站',
      });
      expect(record.context.applicationId, 'A000000632010105');
      expect(record.context.referencePackages, {
        'TU': {'contentVersion': 'v2'},
      });
      for (final batch in history.batches) {
        final index = int.parse(batch.id.split('-').last);
        expect(batch.decoded.rawJson, payloads[index]);
        expect(batch.decoded.snapshot!.encode(), payloads[index]);
      }
      for (final source in record.sources) {
        final provenance = source.provenance as Map;
        expect((provenance['record'] as Map)['originalSource'], '0001');
        final index = int.parse(source.batchId.split('-').last);
        expect(provenance['referencePackages'], {
          'TU': {'contentVersion': 'v$index'},
        });
      }
    });

    test('$section仍以未知原字段原始码及上下文区分记录', () {
      for (final changed in [
        _payload(section, unknown: '0011'),
        _payload(section, raw: '000002'),
        _payload(section, currency: 'HKD'),
      ]) {
        final history = _history([_payload(section), changed]);
        expect(history.records, hasLength(2));
        expect(
          history.records.every((record) => record.sources.length == 1),
          isTrue,
        );
      }
    });
  }
}

String _payload(
  String section, {
  Map<String, dynamic>? display,
  String unknown = '0010',
  String raw = '000001',
  String currency = 'CNY',
  String referenceVersion = 'v1',
}) => jsonEncode({
  'v': 3,
  'parseVersion': 8,
  'context': {
    'systemId': 'TU',
    'applicationId': 'A000000632010105',
    'currencyCode': currency,
    'minorUnitDigits': 2,
    'clockBasis': 'device-local-card-time-unverified',
    'referencePackages': {
      'TU': {'contentVersion': referenceVersion},
    },
  },
  'trips': [],
  'rails': [],
  'buses': [],
  'cycle': [],
  section: [
    {
      if (section == 'rails' || section == 'buses') 'status': 2,
      if (section == 'trips' || section == 'cycle') ...{
        'time': 1792972800000,
        'amountFen': 300,
        'terminalId': '000000004100',
      },
      if (section == 'trips') ...{
        'sequence': 1,
        'consume': true,
        'typeName': '消费',
      },
      if (section == 'cycle') ...{
        'typeCode': 4,
        'appTypeCode': 2,
        'lineStationCode': '0001000A000100',
        'balanceFen': 9000,
      },
      'rawHex': raw,
      'futureRawField': {'code': unknown},
      'capturedDisplay': ?display,
    },
  ],
  'recordProvenance': {
    '$section[0]': {'originalSource': '0001'},
  },
  'unknownEnvelope': {'raw': '000F'},
});

ArchiveHistoryResult _history(List<String> payloads) => ArchiveHistory.project(
  ArchiveRows(
    card: _card,
    batches: [
      for (var i = 0; i < payloads.length; i++)
        CardReadBatch(
          id: 'batch-$i',
          cardId: _card.id,
          cardFingerprint: _card.cardFingerprint,
          readAt: i + 1,
          parseVersion: 8,
          payloadJson: payloads[i],
        ),
    ],
  ),
);

const _card = SavedCard(
  id: 'display-card',
  cardFingerprint: 'display-fingerprint',
  cardType: 'china_tunion',
  identificationSource: 'test',
  cardNumber: '00004041',
  createdAt: 1,
  updatedAt: 1,
);
