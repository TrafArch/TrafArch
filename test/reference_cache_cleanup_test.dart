import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_cache.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';

import 'support/published_reference_fixture.dart';
import 'support/online_reference_fixture.dart';

class _AssetOverrides extends CachingAssetBundle {
  _AssetOverrides(this.assets);

  final Map<String, Uint8List?> assets;

  @override
  Future<ByteData> load(String key) {
    if (!assets.containsKey(key)) return rootBundle.load(key);
    final bytes = assets[key];
    if (bytes == null) throw StateError('Missing test asset: $key');
    return Future.value(ByteData.sublistView(bytes));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory support;
  late StationFixtureBundle source;

  setUp(() async {
    source = StationFixtureBundle();
    support = await Directory.systemTemp.createTemp('trafarch-cache-cleanup-');
    messenger.setMockMethodCallHandler(paths, (_) async => support.path);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    await support.delete(recursive: true);
  });

  File file(String path) => File('${support.path}/$path');

  const marker = 'obsolete cached reference';
  final hash = sha256.convert(utf8.encode(marker)).toString();
  final obsolete = [
    'trafarch_reference/tu-$hash.sqlite',
    'trafarch_reference/cu-$hash.sqlite',
    'trafarch_suica_reference/$hash.db',
  ];

  Future<void> writeMarkers(List<String> paths) async {
    for (final path in paths) {
      await file(path).parent.create(recursive: true);
      await file(path).writeAsString(marker);
    }
  }

  test('successful cold start removes obsolete runtime copies only', () async {
    final legacy = file('trafarch_db/trafarch_database_tu.sqlite');
    await legacy.parent.create(recursive: true);
    final legacyDb = sqlite3.open(legacy.path);
    try {
      TuStationRepository.ensureAppTables(legacyDb);
      legacyDb.execute('''
        INSERT INTO tu_user_station_overrides
          (region_code, source_key, station_name, updated_at)
        VALUES ('1000', '0001', '用户站名', '2025-01-01');
        INSERT INTO tu_unknown_station_reports
          (region_code, source_key, first_seen_at, last_seen_at, hit_count)
        VALUES ('1000', '0002', '2025-01-01', '2025-01-02', 3);
      ''');
    } finally {
      legacyDb.close();
    }
    final legacyBytes = await legacy.readAsBytes();
    final protected = [
      'transit_card_analyzer.sqlite',
      'trafarch_reference/tu-backup.sqlite',
      'trafarch_reference/user-$hash.sqlite',
      'trafarch_reference/install-pending/tu-$hash.sqlite',
      'trafarch_reference_updates/$hash.sqlite',
      'trafarch_suica_reference/user.db',
    ];
    await writeMarkers(protected);

    final first = ReferenceDataController(rootBundle);
    late Map<String, String> builtin;
    late String activeTu;
    try {
      await first.initialize();
      expect(first.knowledge!.loadIssues, isEmpty);
      builtin = first.knowledge!.packageHashes;
      final fixture = publishTuFixture(null, const {
        'tunion_card_prefixes': '{"entries":[]}',
      });
      final spec = fixture.spec;
      activeTu = spec['sha256'] as String;
      expect(activeTu, isNot(builtin['TU']));
      await writeMarkers(obsolete);
      await first.installUpdate(
        'TU',
        ReferenceUpdate.fromJson({
          'url': 'https://example.com/TU.sqlite',
          'package': spec,
        }),
        fetch: (_, _) async => fixture.bytes,
      );
      for (final path in obsolete) {
        expect(await file(path).exists(), isTrue, reason: 'hot install: $path');
      }
    } finally {
      first.dispose();
    }

    final users = sqlite3.open(file('reference_user.sqlite').path);
    try {
      users.execute('CREATE TABLE user_marker(note TEXT)');
      users.execute("INSERT INTO user_marker VALUES ('my station edit')");
    } finally {
      users.close();
    }

    final retainedHashes = {
      'trafarch_reference/tu-$activeTu.sqlite': activeTu,
      'trafarch_suica_reference/${builtin['SUICA']}.db': builtin['SUICA'],
      'trafarch_reference_updates/$activeTu.sqlite': activeTu,
    };
    final activeRecord = file('trafarch_reference_updates/TU.json');
    final recordBytes = await activeRecord.readAsBytes();
    for (var start = 0; start < 2; start++) {
      final restart = ReferenceDataController(rootBundle);
      try {
        await restart.initialize();
        expect(restart.error, isNull);
        expect(restart.knowledge!.loadIssues, isEmpty);
        expect(restart.knowledge!.packageHashes, {...builtin, 'TU': activeTu});
        for (final path in obsolete) {
          expect(await file(path).exists(), isFalse, reason: path);
        }
        for (final entry in retainedHashes.entries) {
          final digest = await sha256.bind(file(entry.key).openRead()).first;
          expect(digest.toString(), entry.value, reason: entry.key);
        }
        for (final path in protected) {
          expect(await file(path).readAsString(), marker, reason: path);
        }
        expect(await legacy.readAsBytes(), legacyBytes);
        expect(await activeRecord.readAsBytes(), recordBytes);
        final userDb = sqlite3.open(
          file('reference_user.sqlite').path,
          mode: OpenMode.readOnly,
        );
        try {
          // A download followed by multiple restarts must not re-import edits.
          expect(
            userDb
                .select('SELECT station_name FROM tu_user_station_overrides')
                .single['station_name'],
            '用户站名',
          );
          expect(
            userDb
                .select('SELECT hit_count FROM tu_unknown_station_reports')
                .single['hit_count'],
            3,
          );
          expect(
            userDb.select('SELECT * FROM reference_legacy_rows'),
            hasLength(2),
          );
          expect(
            userDb.select('SELECT note FROM user_marker').single['note'],
            'my station edit',
          );
        } finally {
          userDb.close();
        }
      } finally {
        restart.dispose();
      }
    }
  });

  test('partial cold start preserves all obsolete runtime copies', () async {
    await writeMarkers(obsolete);
    final controller = ReferenceDataController(
      _AssetOverrides({'assets/suica/suica_stationcode.db': null}),
    );
    try {
      await controller.initialize();
      expect(controller.knowledge!.loadIssues.keys, ['SUICA']);
      expect(controller.knowledge!.packageHashes.keys, isEmpty);
      for (final path in obsolete) {
        expect(await file(path).readAsString(), marker, reason: path);
      }
    } finally {
      controller.dispose();
    }
  });

  test(
    'another controller can reopen its old TU package until disposed',
    () async {
      final fixture = publishTuFixture(null, const {
        'tunion_card_prefixes': '{"entries":[]}',
      });
      final oldSpec = fixture.spec;
      final currentHash = source.packages['TU']!.spec['sha256'];
      expect(oldSpec['sha256'], isNot(currentHash));
      final old = ReferenceDataController(
        StationPackageBundle(rootBundle, {...source.packages, 'TU': fixture}),
      );
      final current = ReferenceDataController(source);
      late File oldFile;
      try {
        await old.initialize();
        expect(old.knowledge!.loadIssues, isEmpty);
        oldFile = File(old.knowledge!.packagePaths['TU']!);

        await current.initialize();
        expect(current.knowledge!.loadIssues, isEmpty);
        expect(current.knowledge!.packageHashes['TU'], currentHash);
        expect(await oldFile.exists(), isTrue);
        final reader = sqlite3.open(oldFile.path, mode: OpenMode.readOnly);
        try {
          expect(
            reader
                .select(
                  "SELECT value FROM reference_package WHERE key = 'content_version'",
                )
                .single['value'],
            oldSpec['content_version'],
          );
        } finally {
          reader.close();
        }
      } finally {
        current.dispose();
        old.dispose();
      }

      final restart = ReferenceDataController(source);
      try {
        await restart.initialize();
        expect(restart.knowledge!.loadIssues, isEmpty);
        expect(restart.knowledge!.packageHashes['TU'], currentHash);
        expect(await oldFile.exists(), isFalse);
      } finally {
        restart.dispose();
      }
    },
  );

  test(
    'corrupt update record preserves old copies on an empty install',
    () async {
      final record = file('trafarch_reference_updates/TU.json');
      await record.parent.create(recursive: true);
      const incomplete = '{"url":';
      await record.writeAsString(incomplete);
      await writeMarkers(obsolete);

      final controller = ReferenceDataController(rootBundle);
      try {
        await controller.initialize();
        expect(controller.error, isNull);
        expect(controller.knowledge!.loadIssues, isEmpty);
        expect(controller.knowledge!.packageHashes.keys, ['SUICA']);
        for (final path in obsolete) {
          expect(await file(path).readAsString(), marker, reason: path);
        }
        expect(await record.readAsString(), incomplete);
      } finally {
        controller.dispose();
      }
    },
  );

  test(
    'background reader protects both paths and releases them on error',
    () async {
      // Model two generations of validated packages during an update.
      final packages = <String, StationPackageData>{};
      for (final protocol in ['TU', 'CU']) {
        final original = source.packages[protocol]!;
        final spec = Map.of(original.spec);
        final copy = file('$protocol-fixture.sqlite');
        await copy.writeAsBytes(original.bytes);
        final database = sqlite3.open(copy.path);
        try {
          database.execute('PRAGMA user_version = 42');
        } finally {
          database.close();
        }
        final updated = await copy.readAsBytes();
        final updatedHash = sha256.convert(updated).toString();
        expect(updatedHash, isNot(spec['sha256']));
        spec['sha256'] = updatedHash;
        spec['bytes'] = updated.length;
        packages[protocol] = (spec: spec, bytes: updated);
      }
      final nextBundle = StationPackageBundle(rootBundle, packages);
      Future<void> coldStart() async {
        final next = ReferenceDataController(nextBundle);
        try {
          await next.initialize();
          expect(next.knowledge!.loadIssues, isEmpty);
        } finally {
          next.dispose();
        }
      }

      final old = ReferenceDataController(source);
      late Map<String, String> oldPaths;
      final enteredRead = Completer<void>();
      final allowOpen = Completer<void>();
      final readFailure = StateError('background read failed');
      late Future<void> checkedRead;
      try {
        await old.initialize();
        expect(old.knowledge!.loadIssues, isEmpty);
        oldPaths = old.knowledge!.packagePaths;
        expect(oldPaths.keys, unorderedEquals(['TU', 'CU']));
        final pending = ReferenceCache.withReaders<void>(
          oldPaths.values,
          () async {
            enteredRead.complete();
            await allowOpen.future;
            for (final entry in oldPaths.entries) {
              final db = sqlite3.open(entry.value, mode: OpenMode.readOnly);
              try {
                final row = db
                    .select(
                      "SELECT value FROM reference_package WHERE key = 'protocol'",
                    )
                    .single;
                expect(row['value'], entry.key);
              } finally {
                db.close();
              }
            }
            throw readFailure;
          },
        );
        checkedRead = expectLater(pending, throwsA(same(readFailure)));
        await enteredRead.future;
      } finally {
        old.dispose();
      }

      try {
        await coldStart();
      } finally {
        allowOpen.complete();
        await checkedRead;
      }
      await coldStart();
      for (final path in oldPaths.values) {
        expect(await File(path).exists(), isFalse, reason: path);
      }
    },
  );
}
