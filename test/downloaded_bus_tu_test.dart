import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/services/downloaded_bus_tu.dart';

import 'support/online_reference_fixture.dart';

void main() {
  late Directory work;
  late DownloadedBusTuStore store;
  late Uint8List original;
  late String digest;

  setUpAll(() {
    original = busFixture();
    digest = _digest(original);
  });

  setUp(() async {
    work = await Directory.systemTemp.createTemp('trafarch-bus-tu-test-');
    addTearDown(() => work.delete(recursive: true));
    store = DownloadedBusTuStore(() async => work);
  });

  Future<void> install(int revision, Uint8List bytes) => store.install(
    revision: revision,
    sha256: _digest(bytes),
    sqliteBytes: bytes,
  );

  Future<Uint8List> editCopy(String statement) async {
    final copy = await File.fromUri(work.uri.resolve('fixture.sqlite'))
        .writeAsBytes(original);
    final db = sqlite3.open(copy.path);
    try {
      db.execute(statement);
    } finally {
      db.close();
    }
    return copy.readAsBytes();
  }

  test(
    'overlapping checks and scans share verification but own their readers',
    () async {
      await install(8, original);
      for (final scanFirst in [false, true]) {
        final directory = Completer<Directory>();
        var requests = 0;
        final restarted = DownloadedBusTuStore(() {
          requests++;
          return directory.future;
        });
        final early = scanFirst ? restarted.openWithIdentity() : null;
        final check = restarted.cachedRevision();
        final first = early ?? restarted.openWithIdentity();
        final second = restarted.open();
        directory.complete(work);

        final reader = (await first)!;
        reader.database.close();
        final peer = (await second)!;
        try {
          expect((reader.revision, reader.sha256), (8, digest));
          expect(await check, (revision: 8, sha256: digest, available: true));
          expect(peer.select('PRAGMA query_only').single.values.single, 1);
          expect(requests, 1, reason: 'scanFirst=$scanFirst');
        } finally {
          peer.close();
        }
      }
    },
  );

  test(
    'a repair detaches an unfinished check, including across stores',
    () async {
      await install(8, original);
      final payload = File.fromUri(work.uri.resolve('$digest.sqlite'));
      await payload.delete();
      final previous = Completer<Directory>();
      final current = Completer<Directory>();
      var requests = 0;
      final restarted = DownloadedBusTuStore(
        () => ++requests == 1 ? previous.future : current.future,
      );
      final old = restarted.cachedRevision();
      await install(8, original);
      final reader = restarted.openWithIdentity();
      previous.complete(Directory.fromUri(work.uri.resolve('unavailable/')));
      expect((await old).available, isFalse);
      final check = restarted.cachedRevision();
      current.complete(work);
      final opened = (await reader)!;
      try {
        expect((opened.revision, opened.sha256), (8, digest));
        expect((await check).available, isTrue);
        expect(requests, 2);
      } finally {
        opened.database.close();
      }
    },
  );

  test(
    'each new read rechecks the whole file even with unchanged attributes',
    () async {
      final bytes = await editCopy(
        "INSERT INTO metadata VALUES('padding', hex(zeroblob(150000)))",
      );
      await install(9, bytes);
      final hash = _digest(bytes);
      final payload = File.fromUri(work.uri.resolve('$hash.sqlite'));
      final modified = await payload.lastModified();
      expect((await store.cachedRevision()).available, isTrue);
      final changed = Uint8List.fromList(bytes);
      final offset = changed.lastIndexOf(0x30);
      expect(offset, greaterThan(256 * 1024));
      changed[offset] = 0x31;
      await payload.writeAsBytes(changed);
      await payload.setLastModified(modified);
      expect(await store.open(), isNull);
      expect(await store.cachedRevision(), (
        revision: 9,
        sha256: hash,
        available: false,
      ));
      await install(9, bytes);
      expect((await store.cachedRevision()).available, isTrue);
    },
  );

  test(
    'concurrent callers handle a bad pointer independently and retry',
    () async {
      await install(8, original);
      final pointer = File.fromUri(work.uri.resolve('active.json'));
      final saved = await pointer.readAsString();
      await pointer.writeAsString('{');
      final scan = store.open();
      await expectLater(store.cachedRevision(), throwsFormatException);
      expect(await scan, isNull);
      await pointer.writeAsString(saved);
      expect((await store.cachedRevision()).available, isTrue);
    },
  );

  test(
    'persisted identity survives a missing payload and permits exact repair',
    () async {
      expect(await store.cachedRevision(), (
        revision: 0,
        sha256: null,
        available: false,
      ));
      expect(await store.open(), isNull);
      final notices = <int>[];
      store.changes.addListener(() => notices.add(store.changes.value));
      await install(8, original);
      final payload = File.fromUri(work.uri.resolve('$digest.sqlite'));
      await payload.delete();

      final restarted = DownloadedBusTuStore(() async => work);
      expect(await restarted.identity(), (revision: 8, sha256: digest));
      expect(await restarted.cachedRevision(), (
        revision: 8,
        sha256: digest,
        available: false,
      ));
      expect(await restarted.open(), isNull);
      final variant = await editCopy(
        "INSERT INTO metadata VALUES('fixture', 'next')",
      );
      await expectLater(install(7, original), throwsStateError);
      await expectLater(install(8, variant), throwsStateError);
      expect(notices, [8]);

      await install(8, original);
      expect(notices, [8, 8]);
      expect((await restarted.cachedRevision()).available, isTrue);
      final db = (await restarted.open())!;
      try {
        expect(db.select('PRAGMA trusted_schema').single.values.single, 0);
        expect(db.select('PRAGMA query_only').single.values.single, 1);
        expect(
          db
              .select('SELECT tu_city_code FROM regions')
              .map((row) => row['tu_city_code']),
          containsAll(['1000', '2900', '5810', '5840', '6900']),
        );
      } finally {
        db.close();
      }
    },
  );

  test('rejects digest, schema and catalog mismatches without switching', () async {
    await install(1, original);
    await expectLater(
      store.install(revision: 2, sha256: 'a' * 64, sqliteBytes: original),
      throwsFormatException,
    );
    for (final sql in [
      'PRAGMA user_version=1',
      'CREATE TABLE TU_0000(placeholder TEXT)',
      'CREATE TABLE unexpected(name TEXT)',
      'CREATE TRIGGER unexpected AFTER INSERT ON metadata BEGIN SELECT 1; END',
      "UPDATE regions SET entry_count=0 WHERE tu_city_code='1000'",
      'UPDATE TU_1000 SET value_json=\'non-JSON\'',
      // Valid SQLite and an intact city row count, but incompatible lookup schema.
      'DROP VIEW bus_entries; '
          'ALTER TABLE TU_1000 RENAME COLUMN lookup_code TO terminal_code',
    ]) {
      await expectLater(
        install(2, await editCopy(sql)),
        throwsA(isA<Exception>()),
        reason: sql,
      );
      expect(await store.identity(), (revision: 1, sha256: digest));
    }
    expect((await store.cachedRevision()).available, isTrue);
  });

  test(
    'allows a missing lookup key but rejects WAL or appended bytes',
    () async {
      final nullableKey = await editCopy('UPDATE TU_1000 SET lookup_code=NULL');
      await install(1, nullableKey);
      final invalidMode = Uint8List.fromList(nullableKey)..[18] = 2;
      final trailingBytes = Uint8List.fromList([...nullableKey, 0]);
      await expectLater(install(2, invalidMode), throwsFormatException);
      await expectLater(install(2, trailingBytes), throwsFormatException);
      expect(await store.identity(), (
        revision: 1,
        sha256: _digest(nullableKey),
      ));
    },
  );

  test(
    'a corrupt payload fails closed while a malformed pointer is not reset',
    () async {
      await install(8, original);
      final payload = File.fromUri(work.uri.resolve('$digest.sqlite'));
      await payload.writeAsBytes([0, 1, 2]);
      expect(await store.open(), isNull);
      expect((await store.cachedRevision()).available, isFalse);
      await install(8, original);
      expect((await store.cachedRevision()).available, isTrue);

      final pointer = File.fromUri(work.uri.resolve('active.json'));
      await pointer.writeAsString('{');
      expect(await store.open(), isNull);
      await expectLater(store.cachedRevision(), throwsFormatException);
      await expectLater(install(9, original), throwsFormatException);
      expect(await pointer.readAsString(), '{');
    },
  );

  test(
    'atomic activation keeps an already opened reader on its revision',
    () async {
      await install(1, original);
      final old = (await store.openWithIdentity())!;
      try {
        const label = "SELECT value FROM metadata WHERE name='fixture'";
        final bytes = await editCopy(
          "INSERT INTO metadata VALUES('fixture', 'new')",
        );
        await install(2, bytes);
        final current = (await store.openWithIdentity())!;
        try {
          expect(current.revision, 2);
          expect(current.sha256, _digest(bytes));
          expect(current.database.select(label).single['value'], 'new');
          expect(old.revision, 1);
          expect(old.sha256, digest);
          expect(old.database.select(label), isEmpty);
        } finally {
          current.database.close();
        }
      } finally {
        old.database.close();
      }
    },
  );
}

String _digest(Uint8List bytes) => sha256.convert(bytes).toString();
