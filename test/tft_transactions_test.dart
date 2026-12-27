import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/card_records_export.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/local_application_capture.dart';

import 'support/archive_field_round_trip.dart';

const _sale = '0001000000000001230911223344556620261124173859';

Future<ApplicationEvidence> _scan(Map<(String, String), String> files) async {
  var directory = '';
  final scan = await LocalCardReader((bytes) async {
    final command = LocalHex.bytesToHex(bytes);
    if (bytes[1] == 0xA4) {
      directory = switch (command) {
        '00A404000DD156000015B9ABB9B2D3A6D3C3' => 'TFT',
        '00A40000021002' when directory == 'TFT' => '1002',
        _ => '',
      };
      return directory.isEmpty ? [0x6A, 0x82] : [0x90, 0];
    }
    final body = files[(directory, command)];
    return body == null
        ? [0x6A, 0x83]
        : [...LocalHex.hexToBytes(body), 0x90, 0];
  }).scan();
  return scan.applications.singleWhere((app) => app.appId == 'tft');
}

ArchiveBatchEvidence _batch(String id, CardSessionSnapshot snapshot) =>
    ArchiveBatchEvidence(
      id: id,
      readAt: 0,
      storedParseVersion: 1,
      origin: 'nfc',
      timeSource: 'captured',
      issues: const [],
      decoded: CardSessionSnapshot.decodeResult(snapshot.encode()),
    );

ArchiveHistoryResult _history(List<ArchiveBatchEvidence> batches) =>
    ArchiveHistoryResult(
      card: null,
      batches: batches,
      localCardRecords: ArchiveHistory.projectLocalCardRecords(batches),
    );

void main() {
  test('天府通同批确认的镜像在重读只剩副文件时不重复计费', () async {
    const card = '0123456789ABCDEF00009876543210112233445520200101202911300000';
    const mirror = '0003000000000001230911223344556620261124173859';
    Future<ArchiveBatchEvidence> read(
      String id, {
      bool primary = true,
      bool auxiliary = true,
      String number = card,
      String? next,
      String? counter,
      bool twoAuxiliary = false,
    }) async {
      final app = await _scan({
        ('TFT', '00B095001E'): number,
        if (primary) ('TFT', '00B201C417'): _sale,
        ('TFT', '00B202C417'): ?next,
        if (auxiliary) ('TFT', '00B2018417'): mirror,
        if (twoAuxiliary) ('TFT', '00B2028417'): _sale,
        ('1002', '00B201C417'): ?counter,
      });
      return _batch(
        id,
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [app.toJson()],
          },
        ),
      );
    }

    final full = await read('full', counter: _sale);
    final onlyMirror = await read('short', primary: false, counter: mirror);
    final onlyMain = await read('main', auxiliary: false);
    for (final pair in [
      [full, onlyMirror],
      [onlyMirror, full],
    ]) {
      final history = _history(pair);
      expect(projectGalleryArchiveSpending(history).total, 291);
      expect(
        history.localCardRecords.where((r) => r.fields['directory'] == 'TFT'),
        hasLength(1),
      );
      expect(
        history.localCardRecords.where((r) => r.fields['directory'] == '1002'),
        hasLength(2),
      );
      final fields = await reimportArchiveFields(
        pair.last.decoded.rawJson,
        previousSnapshots: [pair.first.decoded.rawJson],
      );
      expect(projectGalleryArchiveSpending(fields).total, 291);
    }
    // No capture witnessed the two file bodies together.
    expect(
      projectGalleryArchiveSpending(_history([onlyMain, onlyMirror])).total,
      582,
    );
    final other = await read(
      'other',
      primary: false,
      number: '0123456789ABCDEF00009876543210112233445620200101202911300000',
    );
    expect(projectGalleryArchiveSpending(_history([full, other])).total, 582);
    final independent = await read('second', next: mirror, auxiliary: false);
    final distinct = await read('aux', primary: false, twoAuxiliary: true);
    expect(
      projectGalleryArchiveSpending(_history([full, distinct])).total,
      582,
    );
    expect(
      projectGalleryArchiveSpending(_history([full, independent])).total,
      582,
    );
    const third = '0002000000000001230911223344556620261124173859';
    final two = await read('two', next: third);
    expect(
      projectGalleryArchiveSpending(_history([two, onlyMirror])).total,
      582,
    );
  });

  test('TFT history recognizes rotated slots by wallet, directory and complete body', () async {
    const firstNumber =
        '0123456789ABCDEF00009876543210112233445520200101202911300000';
    const otherNumber =
        '0123456789ABCDEF00009876543210112233445620200101202911300000';
    const otherSale = '0002000000000001230911223344556620261124173859';
    final first = await _scan({
      ('TFT', '00B095001E'): firstNumber,
      ('TFT', '00B201C417'): _sale,
      ('1002', '00B201C417'): _sale,
    });
    final rotated = await _scan({
      ('TFT', '00B095001E'): firstNumber,
      ('TFT', '00B201C417'): otherSale,
      ('TFT', '00B202C417'): _sale,
      ('1002', '00B201C417'): _sale,
    });
    final otherWallet = await _scan({
      ('TFT', '00B095001E'): otherNumber,
      ('TFT', '00B201C417'): _sale,
    });
    final batches = [
      for (final (id, app) in [
        ('new', rotated),
        ('old', first),
        ('other', otherWallet),
      ])
        _batch(
          id,
          CardSessionSnapshot(
            extensions: {
              'applicationEvidence': [app.toJson()],
            },
          ),
        ),
    ];
    final history = _history(batches);
    expect(
      history.localCardRecords.map(
        (r) => (r.batchId, r.fields['directory'], r.fields['statusCode']),
      ),
      unorderedEquals([
        ('new', 'TFT', 2),
        ('new', 'TFT', 1),
        ('new', '1002', 1),
        ('other', 'TFT', 1),
      ]),
    );
    final spending = projectGalleryArchiveSpending(history);
    expect(spending.format(spending.total), '¥8.73');
    expect(spending.entries, hasLength(3));
  });

  test('天府通仅统计币种明确的主钱包扣款，并按成都当地日期归类', () async {
    const midnight = '0001000000000000C80911223344556620261125000123';
    const credit = '0002000000000003E80211223344556620261125000200';
    final app = await _scan({
      ('TFT', '00B201C417'): midnight,
      ('TFT', '00B202C417'): credit,
      ('1002', '00B201C417'): midnight,
    });
    final captured = app.toJson();
    final payload = Map<String, dynamic>.from(captured['payload'] as Map)
      ..remove('currencyCode');
    ArchiveBatchEvidence capture(String? code) => _batch(
      code ?? 'unknown',
      CardSessionSnapshot(
        context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
        extensions: {
          'applicationEvidence': [
            {
              ...captured,
              'payload': {...payload, 'currencyCode': ?code},
            },
          ],
        },
      ),
    );
    for (final code in ['CNY', null, 'HKD']) {
      final spending = projectGalleryArchiveSpending(_history([capture(code)]));
      if (code == 'CNY') {
        expect(spending.daily, {DateTime.utc(2026, 11, 25): 200});
        expect(spending.total, 200);
      } else {
        expect(spending.entries, isEmpty);
      }
    }
    expect(
      projectGalleryArchiveSpending(_history([capture(null), capture('CNY')]))
          .total,
      200,
    );
    expect(
      projectGalleryArchiveSpending(_history([capture('CNY'), capture('HKD')]))
          .entries,
      isEmpty,
    );
  });

  test('旧天府通次卡与主钱包仅留目录标签时，相同槽号和原文仍保留两笔', () async {
    final app = await _scan({
      ('TFT', '00B201C417'): _sale,
      ('1002', '00B201C417'): _sale,
    });
    expect(app.trips.map((r) => r.tripDelta), [null, -291]);
    final batch = _batch(
      'legacy',
      CardSessionSnapshot(
        context: const ArchiveContext(
          systemId: 'local_card',
          currencyCode: 'CNY',
          minorUnitDigits: 2,
        ),
        extensions: {
          'localCardTrips': {
            'cardKindLabel': '天府通',
            'records': [
              for (final row in app.trips.reversed)
                {
                  'recordNumber': row.recordNumber,
                  'fileSelector': row.fileSelector,
                  'timestamp': row.timestamp.millisecondsSinceEpoch,
                  'label': row.label,
                  'balanceDelta': row.balanceDelta,
                  'rawBody': row.rawBody,
                },
            ],
          },
        },
      ),
    );
    final history = _history([batch, batch]);
    expect(
      history.localCardRecords.map((row) => row.fields['label']),
      unorderedEquals(['TFT / 0x18 #1', '1002 / 0x18 #1']),
    );
    expect(projectGalleryArchiveSpending(history).total, 291);
    final fields = await reimportArchiveFields(batch.decoded.rawJson);
    expect(fields.importedRecords, hasLength(2));
    expect(projectGalleryArchiveSpending(fields).total, 291);
  });

  test('旧天府通次卡缺少次数时不把原值显示成消费或充值', () async {
    final app = await _scan({
      ('1002', '00B201C417'): _sale,
      ('1002', '00B2014C17'): '00020000000000000A0211223344556620261124173900',
    });
    expect(app.trips.map((r) => r.tripDelta), [-291, 10]);
    final batch = _batch(
      'legacy',
      CardSessionSnapshot(
        extensions: {
          'localCardTrips': {
            'cardKindLabel': '天府通',
            'records': [
              for (final r in app.trips)
                captureLocalRecord(r)
                  ..remove('tripDelta')
                  ..removeWhere((key, _) => key == 'directory' && r.posType == 9)
                  ..['balanceDelta'] = r.tripDelta,
            ],
          },
        },
      ),
    );
    final history = ArchiveHistoryResult(
      card: const SavedCard(
        id: 'tft',
        cardFingerprint: 'local_card::tft',
        cardType: 'local_card',
        identificationSource: 'parser_only',
        createdAt: 0,
        updatedAt: 0,
      ),
      batches: [batch],
      localCardRecords: ArchiveHistory.projectLocalCardRecords([batch]),
    );
    for (final row in history.localCardRecords) {
      const profile = LocalTripProfile.tft;
      final trip = restoreLocalTripRecord(row.fields, profile: profile)!;
      final info = describeLocalTrip(
        trip,
        currencySymbol: '¥',
        profile: profile,
      ).info;
      expect(info.amountText, isNull);
      expect(info.fields, contains(('次数变化', '未知')));
      expect(info.isRecharge, isFalse);
      expect(info.isConsume, isFalse);
    }
    expect(projectGalleryArchiveSpending(history).total, 0);
    final rows = projectArchiveRecords([history]);
    expect(rows.map((r) => r['amount_raw']), unorderedEquals(['-291', '10']));
    expect(rows.map((r) => r['amount_unit']), everyElement('unknown'));
    expect(rows.map((r) => r['record_type']), everyElement('交易'));
    final export = buildArchiveHistoryExport([history]);
    expect('次数变化未知'.allMatches(export), hasLength(2));
    expect(export, isNot(contains('¥')));
  });

  test('旧天府通独立档案用原目录标签和同钱包币种识别人民币流水', () {
    for (final system in ['local_card', 'tunion']) {
      final batch = _batch(
        'legacy',
        CardSessionSnapshot(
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
        ),
      );
      final spending = projectGalleryArchiveSpending(_history([batch]));
      expect(spending.total, system == 'local_card' ? 300 : 0);
    }
  });

  test(
    'TFT counts mirrored slots once in each ledger, retaining raw reads',
    () async {
      const laterSale = '0002000000000001230911223344556620261124173859';
      const mirror = '0003000000000001230911223344556620261124173859';
      final wallet = await _scan({
        ('TFT', '00B201C417'): _sale,
        ('TFT', '00B202C417'): _sale,
        ('TFT', '00B203C417'): laterSale,
        ('TFT', '00B2018417'): mirror,
        ('TFT', '00B2014C17'): mirror,
        ('1002', '00B201C417'): _sale,
        ('1002', '00B2014C17'): mirror,
      });
      expect(wallet.trips.map((r) => (r.directory, r.statusCode)), [
        ('TFT', 1),
        ('TFT', 2),
        ('1002', 1),
      ]);
      expect(wallet.trips.map((r) => r.tripDelta), [null, null, -291]);
      expect(
        wallet.records.where(
          (r) => r.commandHex != null && r.response?.length == 25,
        ),
        hasLength(7),
      );
    },
  );

  test(
    'TFT preserves unknown terminals without treating their prefix as a city',
    () async {
      final wallet = await _scan({('TFT', '00B201C417'): _sale});
      expect(wallet.trips.single.terminalHex, '112233445566');
      expect(wallet.trips.single.cityCode, 0);
    },
  );

  test(
    'TFT keeps undated purse entries and skips undated auxiliary slots',
    () async {
      const missingTime = '0001000000000001230911223344556600000000000000';
      final wallet = await _scan({
        ('TFT', '00B201C417'): missingTime,
        ('TFT', '00B2018417'): missingTime,
        ('TFT', '00B2014C17'): missingTime,
        ('TFT', '00B2024C17'): _sale,
        ('1002', '00B2014C17'): missingTime,
      });
      expect(wallet.trips.map((r) => (r.fileSelector, r.recordNumber)), [
        (0xC4, 1),
        (0x4C, 2),
      ]);
      expect(wallet.trips.first.timestamp.millisecondsSinceEpoch, 0);
      expect(
        wallet.records.where(
          (r) => r.commandHex == '00B2014C17' && r.response?.length == 25,
        ),
        hasLength(2),
      );
    },
  );
}
