import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/archive/application/octopus_archive_capture.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/protocols/octopus/octopus_balance.dart';

const _idm = '0102030405060708';
const _fingerprint = 'felica:octopus:idm:$_idm';

String _purse(String format, int amount, {int second = 0}) => jsonEncode({
  'v': 3,
  'context': {},
  'parseVersion': 1,
  'octopusPurse': {
    'idm': _idm,
    'format': format,
    'raw': 855,
    'amountMinor': amount,
    'capturedAt': DateTime.utc(2026, 12, 1, 0, 0, second).toIso8601String(),
  },
});

void main() {
  late AppDatabase db;
  late Database sqlite;
  late CardRepository repository;
  setUp(() async {
    sqlite = sqlite3.openInMemory();
    db = AppDatabase(NativeDatabase.opened(sqlite));
    addTearDown(db.close);
    repository = CardRepository(db);
    await db.customSelect('SELECT 1').get();
  });

  void card(String id, String fingerprint, int at, String? payload) {
    sqlite.execute(
      '''
      INSERT INTO saved_cards
        (id, card_fingerprint, card_type, last_read_at, created_at, updated_at, session_data_json)
      VALUES (?, ?, 'test', ?, ?, ?, ?)
    ''',
      [id, fingerprint, at, at, at, payload],
    );
  }

  void batch(String id, String cardId, int at, String payload) {
    sqlite.execute(
      '''
      INSERT INTO card_read_batches (id, card_id, card_fingerprint, read_at, payload_json)
      SELECT ?, id, card_fingerprint, ?, ? FROM saved_cards WHERE id = ?
    ''',
      [id, at, payload, cardId],
    );
  }

  for (final fingerprint in [_fingerprint, 'imported-combination-card']) {
    test('有效摘要命中 $fingerprint 后跳过更早的批次正文', () async {
      card('old-card', 'another-card', 1, null);
      batch('old-batch', 'old-card', 1, _purse('8+1', 5050));
      card('current', fingerprint, 2, _purse('9+1', 3550));
      // Observe reads of the real payload column without relying on elapsed
      // time or the spelling of the production query.
      final readIds = <String>{};
      sqlite.createFunction(
        functionName: 'observe_payload',
        argumentCount: const AllowedArgumentCount(2),
        directOnly: false,
        function: (args) {
          readIds.add(args[0] as String);
          return args[1];
        },
      );
      sqlite.execute('''
        CREATE TEMP VIEW card_read_batches AS
        SELECT id, card_id, card_fingerprint, read_at, parse_version,
               observe_payload(id, payload_json) AS payload_json
        FROM main.card_read_batches
      ''');
      expect(
        await readSavedOctopusFormat(repository, _idm),
        OctopusCardNumberFormat.nineDigits,
      );
      expect(readIds, isNot(contains('old-batch')));
    });
  }

  test('可疑摘要不能截断旧历史，其他指纹的同刻或更新记录参与格式选择', () async {
    card('standalone', _fingerprint, 8, _purse('9+1', 9999));
    card('mixed', 'imported-mixed', 9, null);
    batch('first', 'mixed', 3, _purse('8+1', 5050));
    expect(
      await readSavedOctopusFormat(repository, _idm),
      OctopusCardNumberFormat.eightDigits,
    );

    sqlite.execute('UPDATE saved_cards SET session_data_json=? WHERE id=?', [
      _purse('9+1', 3550),
      'standalone',
    ]);
    batch('tied', 'mixed', 8, _purse('8+1', 5050, second: 1));
    expect(
      await readSavedOctopusFormat(repository, _idm),
      OctopusCardNumberFormat.eightDigits,
    );
    batch('newest', 'mixed', 9, _purse('9+1', 3550));
    expect(
      await readSavedOctopusFormat(repository, _idm),
      OctopusCardNumberFormat.nineDigits,
    );
  });
}
