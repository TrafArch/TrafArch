import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_updates.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';

import 'support/published_reference_fixture.dart';
import 'support/online_reference_fixture.dart';

Map<String, dynamic> appManifest(int build) => {
  'format_version': 1,
  'app': {
    'build': build,
    'version': 'next',
    'notes': '更新说明',
    'download_url': 'https://example.com/app.apk',
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('自定义更新提示等待读卡结束且应用回到前台后只展示一次', (tester) async {
    final idle = ValueNotifier(false);
    addTearDown(idle.dispose);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    final result = Completer<Uint8List>();
    var requests = 0;
    var presentations = 0;
    final service = UpdateService(
      currentBuild: 1,
      manifestUrl: 'https://example.com/manifest',
      fetch: (_, _) {
        requests++;
        return result.future;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: UpdatePrompt(
          service: service,
          readiness: idle,
          canPresent: () => idle.value,
          presenter: (show) async {
            presentations++;
            await show();
            return true;
          },
          child: const Scaffold(),
        ),
      ),
    );
    result.complete(
      Uint8List.fromList(utf8.encode(jsonEncode(appManifest(2)))),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(presentations, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    idle.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 next'), findsOneWidget);
    await tester.tap(find.text('暂不更新'));
    await tester.pumpAndSettle();
    idle.value = false;
    idle.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(requests, 1);
    expect(presentations, 1);
  });

  for (final waitingForPresenter in [false, true]) {
    testWidgets('手动检查自定义源切到后台不弹窗，返回后可重新检查（已收到清单=$waitingForPresenter）', (
      tester,
    ) async {
      final response = Completer<Uint8List>();
      final resumePresentation = Completer<void>();
      var requests = 0;
      var presentations = 0;
      final service = UpdateService(
        currentBuild: 1,
        manifestUrl: 'https://example.com/manifest',
        fetch: (_, _) {
          requests++;
          return response.future;
        },
      );
      void lifecycle(AppLifecycleState state) =>
          tester.binding.handleAppLifecycleStateChanged(state);
      lifecycle(AppLifecycleState.resumed);
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdateCheckButton(
              service: service,
              presenter: (show) async {
                presentations++;
                await resumePresentation.future;
                await show();
                return true;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('检查更新'));
      await tester.pump();
      if (!waitingForPresenter) lifecycle(AppLifecycleState.inactive);
      response.complete(
        Uint8List.fromList(utf8.encode(jsonEncode(appManifest(2)))),
      );
      await tester.pump();
      if (waitingForPresenter) lifecycle(AppLifecycleState.inactive);
      resumePresentation.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(presentations, waitingForPresenter ? 1 : 0);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(requests, 1);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 next'), findsOneWidget);
      expect(requests, 2);
      expect(presentations, waitingForPresenter ? 2 : 1);
      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();
    });
  }

  for (final (delayed, failed) in [(false, false), (true, false), (false, true)]) {
    testWidgets('仅成功的手动检查替代等待中的自定义清单，准备展示=$delayed 失败=$failed', (
      tester,
    ) async {
      final idle = ValueNotifier(delayed);
      addTearDown(idle.dispose);
      final ready = Completer<void>();
      var requests = 0;
      final feedback = <String>[];
      final service = UpdateService(
        currentBuild: 1,
        manifestUrl: 'https://example.com/manifest',
        fetch: (_, _) async {
          final version = ++requests == 1 ? 2 : 1;
          if (requests > 1 && failed) throw const SocketException('offline');
          return Uint8List.fromList(
            utf8.encode(jsonEncode(appManifest(version))),
          );
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: UpdatePrompt(
            service: service,
            readiness: idle,
            canPresent: () => idle.value,
            presenter: (show) async {
              await ready.future;
              await show();
              return true;
            },
            child: Scaffold(
              body: UpdateCheckButton(
                service: service,
                onFeedback: (message, _) => feedback.add(message),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests, 1);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(feedback, failed ? [contains('检查更新失败')] : [latestVersionMessage]);
      ready.complete();
      idle.value = true;
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), failed ? findsOneWidget : findsNothing);
      expect(requests, 2);
      if (failed) {
        await tester.tap(find.text('暂不更新'));
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('自动与手动重叠检查同一更新只弹一次，之后手动检查仍可再次提示', (t) async {
    final response = Completer<Uint8List>();
    var requests = 0;
    final service = UpdateService(
      currentBuild: 1,
      manifestUrl: 'https://example.com/manifest',
      fetch: (_, _) {
        requests++;
        return response.future;
      },
    );
    await t.pumpWidget(
      MaterialApp(
        home: UpdatePrompt(
          service: service,
          child: Scaffold(body: UpdateCheckButton(service: service)),
        ),
      ),
    );
    await t.tap(find.text('检查更新'));
    response.complete(
      Uint8List.fromList(utf8.encode(jsonEncode(appManifest(2)))),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('暂不更新'));
    await t.pumpAndSettle();
    expect(find.text('发现新版本 next'), findsNothing);
    expect(requests, 1);
    await t.tap(find.text('检查更新'));
    await t.pumpAndSettle();
    expect(find.text('发现新版本 next'), findsOneWidget);
    expect(requests, 2);
  });

  testWidgets('设置行已被回收时下载失败仍在原弹窗提示并可重试', (tester) async {
    final service = UpdateService(
      currentBuild: 1,
      manifestUrl: 'https://example.com/manifest',
      fetch: (_, _) async =>
          Uint8List.fromList(utf8.encode(jsonEncode(appManifest(2)))),
    );
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final result = Completer<bool>();
    final errors = <String>[];
    var launches = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: active,
            builder: (_, visible, _) => visible
                ? UpdateCheckButton(
                    service: service,
                    openUrl: (_) async => ++launches == 1 ? result.future : true,
                    onFeedback: (message, _) => errors.add(message),
                  )
                : const SizedBox(),
          ),
        ),
      ),
    );
    final settings = tester.element(find.byType(UpdateCheckButton));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('前往下载'));
    active.value = false;
    await tester.pumpAndSettle();
    expect(settings.mounted, isFalse);
    result.complete(false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(errors, isEmpty);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('无法打开下载链接'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('前往下载'));
    await tester.pumpAndSettle();
    expect(launches, 2);
    expect(find.byType(AlertDialog), findsNothing);
  });

  test('manual checks bypass startup cache without replacing it', () async {
    var calls = 0;
    final service = UpdateService(
      currentBuild: 1,
      manifestUrl: 'https://example.com/manifest.json',
      fetch: (_, _) async =>
          Uint8List.fromList(utf8.encode(jsonEncode(appManifest(++calls)))),
    );
    expect((await service.checkOnce())!.build, 1);
    expect((await service.checkNow())!.build, 2);
    expect((await service.checkNow())!.build, 3);
    expect((await service.checkOnce())!.build, 1);
    expect(calls, 3);
  });

  for (final variant in [
    'missing document',
    'missing both fields',
    'missing issuerNames',
    'missing nameOverrides',
    'issuerNames not list',
    'empty issuerNames',
    'nameOverrides not list',
    'empty nameOverrides',
  ]) {
    test('CU naming contract and restore: $variant', () async {
      final directory = await Directory.systemTemp.createTemp('cu-contract-');
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, (_) async => directory.path);
      final controller = ReferenceDataController(rootBundle);
      try {
        // Isolate naming validation from digest verification.
        final source = StationFixtureBundle();
        final originalSpec = source.packages['CU']!.spec;
        final candidate = File('${directory.path}/candidate.sqlite');
        await candidate.writeAsBytes(source.cu);
        final db = sqlite3.open(candidate.path);
        try {
          final catalog = jsonDecode(
            db
                    .select(
                      "SELECT json FROM reference_documents WHERE name = 'card_catalog'",
                    )
                    .single['json']
                as String,
          ) as Map<String, dynamic>;
          switch (variant) {
            case 'missing both fields':
              catalog.remove('issuerNames');
              catalog.remove('nameOverrides');
            case 'missing issuerNames':
              catalog.remove('issuerNames');
            case 'missing nameOverrides':
              catalog.remove('nameOverrides');
            case 'issuerNames not list':
              catalog['issuerNames'] = {};
            case 'empty issuerNames':
              catalog['issuerNames'] = [];
            case 'nameOverrides not list':
              catalog['nameOverrides'] = {};
            case 'empty nameOverrides':
              catalog['nameOverrides'] = [];
          }
          if (variant == 'missing document') {
            db.execute(
              "DELETE FROM reference_documents WHERE name = 'card_catalog'",
            );
          } else {
            db.execute(
              "UPDATE reference_documents SET json = ? WHERE name = 'card_catalog'",
              [jsonEncode(catalog)],
            );
          }
        } finally {
          db.close();
        }
        final bytes = await candidate.readAsBytes();
        final spec = {
          ...originalSpec,
          'bytes': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
        };
        final bundle = StationPackageBundle(rootBundle, {
          'CU': (spec: spec, bytes: bytes),
        });
        final valid = variant == 'empty nameOverrides';
        if (valid) {
          final package = await ReferencePackage.open('CU', bundle: bundle);
          package.close();
        } else {
          await expectLater(
            ReferencePackage.open('CU', bundle: bundle),
            throwsFormatException,
          );
        }

        // Simulate a package persisted by an older app, bypassing stage's
        // current validation. Keep its metadata/content version unchanged.
        final stored = await Directory(
          '${directory.path}/trafarch_reference_updates',
        ).create();
        final oldFile = File('${stored.path}/${spec['sha256']}.sqlite');
        await oldFile.writeAsBytes(bytes);
        final record = File('${stored.path}/CU.json');
        final recordText = jsonEncode({
          'url': 'https://example.com/CU.sqlite',
          'package': spec,
        });
        await record.writeAsString(recordText);
        final updates = ReferenceUpdates(rootBundle);
        await updates.restore();
        expect(updates.active.containsKey('CU'), valid);
        await controller.initialize();
        expect(controller.error, isNull);
        expect(controller.knowledge!.loadIssues, isEmpty);
        expect(
          controller.knowledge!.packageHashes['CU'],
          valid ? spec['sha256'] : null,
        );
        expect(controller.knowledge!.packageHashes['TU'], isNull);
        expect(
          controller.knowledge!.cityUnionCards
              .resolveCard(rawHex: '86980009${'00' * 26}')
              ?.cardName,
          valid ? '示例交通卡' : null,
        );
        expect(await record.readAsString(), recordText);
        expect(await oldFile.readAsBytes(), bytes);
      } finally {
        controller.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(paths, null);
        await directory.delete(recursive: true);
      }
    });
  }

  test('CU independent install and restart preserve TU', () async {
    final directory = await Directory.systemTemp.createTemp('cu-updates-test-');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => directory.path);
    final bundle = StationFixtureBundle();
    final spec = bundle.packages['CU']!.spec;
    final update = ReferenceUpdate.fromJson({
      'url': 'https://example.com/CU.sqlite',
      'package': spec,
    });
    final controller = ReferenceDataController(rootBundle);
    final restart = ReferenceDataController(rootBundle);
    try {
      await controller.initialize();
      await controller.installUpdate(
        'TU',
        ReferenceUpdate.fromJson({
          'url': 'https://example.com/TU.sqlite',
          'package': bundle.packages['TU']!.spec,
        }),
        fetch: (_, _) async => bundle.tu,
      );
      final tuHash = controller.knowledge!.packageHashes['TU'];
      expect(tuHash, bundle.packages['TU']!.spec['sha256']);
      final suicaHash = controller.knowledge!.packageHashes['SUICA'];
      expect(
        suicaHash,
        '57d4fe1af5154e9adab0a4a38619fe8095c7f509ac28c743bf554ba199a43abd',
      );
      await controller.installUpdate(
        'CU',
        update,
        fetch: (_, _) async => bundle.cu,
      );
      expect(controller.knowledge!.loadIssues, isEmpty);
      expect(controller.knowledge!.packageHashes['TU'], tuHash);
      expect(controller.knowledge!.packageHashes['SUICA'], suicaHash);
      await restart.initialize();
      expect(restart.knowledge!.packageHashes['CU'], spec['sha256']);
      expect(restart.knowledge!.packageHashes['TU'], tuHash);
      expect(restart.knowledge!.packageHashes['SUICA'], suicaHash);
      expect(
        restart.knowledge!.suicaStations!
            .lookup(areaCode: 0, lineCode: 1, stationCode: 1)
            ?.stationName,
        '東京',
      );
    } finally {
      restart.dispose();
      controller.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    }
  });
  test(
    'disabled means zero fetches; build comparison and invalid URLs',
    () async {
      var calls = 0;
      final service = UpdateService(
        currentBuild: 2086,
        manifestUrl: '',
        fetch: (_, _) async {
          calls++;
          throw StateError('must not fetch');
        },
      );
      expect(await service.checkOnce(), isNull);
      expect(calls, 0);
      for (final build in [2085, 2086, 2087]) {
        expect(
          UpdateManifest.fromJson(appManifest(build)).isNewerThan(2086),
          build > 2086,
        );
      }
      for (final url in [
        'http://example.com',
        'file:///tmp/a',
        'https://user:pass@example.com',
        'https:///',
      ]) {
        expect(() => secureUpdateUri(url), throwsFormatException);
        expect(
          await UpdateService(
            currentBuild: 1,
            manifestUrl: url,
            fetch: (_, _) async {
              calls++;
              throw StateError('invalid');
            },
          ).checkOnce(),
          isNull,
        );
      }
      expect(calls, 0);
    },
  );

  testWidgets(
    'first frame prompt, once only, cancellable and external download',
    (tester) async {
      var calls = 0;
      Uri? opened;
      final service = UpdateService(
        currentBuild: 2086,
        manifestUrl: 'https://example.com/manifest.json',
        fetch: (_, _) async {
          calls++;
          return Uint8List.fromList(utf8.encode(jsonEncode(appManifest(2087))));
        },
      );
      Widget app() => MaterialApp(
        home: UpdatePrompt(
          service: service,
          openUrl: (uri) async {
            opened = uri;
            return true;
          },
          child: const Scaffold(),
        ),
      );
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 next'), findsOneWidget);
      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(app());
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('前往下载'));
      await tester.pumpAndSettle();
      expect(opened.toString(), 'https://example.com/app.apk');
      expect(calls, 1);
    },
  );

  test('TU install and restart retain validated data, corrupt storage leaves TU unavailable', () async {
    final directory = await Directory.systemTemp.createTemp('updates-test-');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => directory.path);
    final previous = publishTuFixture(null, {});
    final updated = publishTuFixture(null, {
      'tunion_card_prefixes':
          '{"entries":[{"prefix":"12345678","issuer":"1234","city":"新城市"}]}',
    });
    final spec = updated.spec;
    final update = ReferenceUpdate.fromJson({
      'url': 'https://example.com/TU.sqlite',
      'package': spec,
    });
    final bytes = updated.bytes;
    final controller = ReferenceDataController(rootBundle);
    ReferenceDataController? restarted;
    try {
      await controller.initialize();
      await controller.installUpdate(
        'TU',
        ReferenceUpdate.fromJson({
          'url': 'https://example.com/TU.sqlite',
          'package': previous.spec,
        }),
        fetch: (_, _) async => previous.bytes,
      );
      final old = controller.knowledge!;
      expect(old.packageHashes['TU'], previous.spec['sha256']);
      await controller.installUpdate(
        'TU',
        update,
        fetch: (_, _) async => bytes,
      );
      expect(controller.knowledge!.packageHashes['TU'], spec['sha256']);
      expect(old.packageHashes['TU'], isNot(spec['sha256']));
      // Prior ScanPresentation's snapshot remains queryable.
      expect(old.cities.lookup('1234'), isNull);
      final current = controller.knowledge;
      final bad = Uint8List.fromList(bytes)..[0] ^= 1;
      await expectLater(
        controller.installUpdate('TU', update, fetch: (_, _) async => bad),
        throwsFormatException,
      );
      expect(controller.knowledge, same(current));
      final invalid = Uint8List.fromList(utf8.encode('not sqlite'));
      final invalidUpdate = ReferenceUpdate.fromJson({
        'url': 'https://example.com/TU.sqlite',
        'package': {
          ...spec,
          'bytes': invalid.length,
          'sha256': sha256.convert(invalid).toString(),
        },
      });
      await expectLater(
        controller.installUpdate(
          'TU',
          invalidUpdate,
          fetch: (_, _) async => invalid,
        ),
        throwsA(anything),
      );
      expect(controller.knowledge, same(current));
      restarted = ReferenceDataController(rootBundle);
      await restarted.initialize();
      expect(restarted.knowledge!.packageHashes['TU'], spec['sha256']);
      restarted.dispose();
      restarted = null;
      await File(
        '${directory.path}/trafarch_reference_updates/${spec['sha256']}.sqlite',
      ).writeAsBytes([0]);
      restarted = ReferenceDataController(rootBundle);
      await restarted.initialize();
      expect(restarted.knowledge!.packageHashes['TU'], isNull);
      expect(restarted.knowledge!.packagePaths['TU'], isNull);
    } finally {
      restarted?.dispose();
      controller.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    }
  });
}
