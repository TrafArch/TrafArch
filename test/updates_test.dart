import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_updates.dart';
import 'package:transit_card_analyzer/features/updates/cnb_release.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/platform/updates/android_update_platform.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_view.dart';
import 'support/published_reference_fixture.dart';
import 'support/online_reference_fixture.dart';
import 'support/test_database.dart';

Map<String, dynamic> appManifest(int build) => {
  'format_version': 1,
  'app': {
    'build': build,
    'version': 'next',
    'notes': '更新说明',
    'download_url': 'https://example.com/app.apk',
  },
};

Uint8List _manifestBytes(int build) =>
    Uint8List.fromList(utf8.encode(jsonEncode(appManifest(build))));

UpdateService _customService(UpdateFetch fetch) => UpdateService(
  currentBuild: 1,
  manifestUrl: 'https://example.com/manifest',
  fetch: fetch,
);

class _DirectUpdates extends Fake implements AndroidUpdatePlatform {
  @override
  void listen(VoidCallback? changed) {}

  @override
  Future<UpdateDevice> device() async => UpdateDevice.fromMap({
    'distributionChannel': 'direct',
    'trusted': true,
    'build': 2337,
    'version': '2.0.0-beta.5',
    'sdk': 34,
    'abis': ['arm64-v8a'],
  });

  @override
  Future<InstallStatus> status() async =>
      InstallStatus.fromMap({'state': 'idle'});

  @override
  Future<bool> cached(Map<String, Object> target) async => false;
}

class _DelayedClose extends Fake implements ForegroundNfcChannel {
  final closed = Completer<void>();
  final tag = Completer<NfcScanResult>();

  @override
  Future<NfcScanResult> waitForTag(
    String sessionId, {
    bool silentRetry = false,
  }) => tag.future;

  @override
  Future<void> closeSession(String sessionId) async {
    tag.completeError(PlatformException(code: 'NFC_STOPPED'));
    await closed.future;
  }
}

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
    final service = _customService((_, _) {
      requests++;
      return result.future;
    });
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
    result.complete(_manifestBytes(2));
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
    await tester.tapAndSettle(find.text('暂不更新'));
    idle.value = false;
    idle.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(requests, 1);
    expect(presentations, 1);
  });

  for (final (waitingForPresenter, resumeEarly) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    final phase = waitingForPresenter ? '等待展示' : '等待清单';
    final resume = resumeEarly ? '先回前台' : '完成后回前台';
    testWidgets('手动检查自定义源$phase时切到后台，$resume不弹旧结果且可重新检查', (tester) async {
      final response = Completer<Uint8List>();
      final resumePresentation = Completer<void>();
      var requests = 0;
      var presentations = 0;
      final service = _customService((_, _) {
        requests++;
        return response.future;
      });
      void lifecycle(AppLifecycleState state) =>
          tester.binding.handleAppLifecycleStateChanged(state);
      void interrupt() {
        lifecycle(AppLifecycleState.inactive);
        if (resumeEarly) lifecycle(AppLifecycleState.resumed);
      }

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
      if (!waitingForPresenter) interrupt();
      response.complete(_manifestBytes(2));
      await tester.pump();
      if (waitingForPresenter) interrupt();
      resumePresentation.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(presentations, waitingForPresenter ? 1 : 0);
      if (!resumeEarly) lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(requests, 1);
      await tester.tapAndSettle(find.text('检查更新'));
      expect(find.text('发现新版本 next'), findsOneWidget);
      expect(requests, 2);
      expect(presentations, waitingForPresenter ? 2 : 1);
      await tester.tapAndSettle(find.text('暂不更新'));
    });
  }

  for (final (cnb, waitingForPresenter) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    final source = cnb ? '默认 CNB 源' : '自定义源';
    final phase = waitingForPresenter ? '等待展示' : '等待清单';
    testWidgets('手动检查$source$phase时进入致谢再返回，不弹旧结果且可重新检查', (tester) async {
      tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final response = Completer<Uint8List>();
      final reader = _DelayedClose();
      var requests = 0;
      final manifest = cnb
          ? File('test/fixtures/cnb/latest-2338.json').readAsBytesSync()
          : _manifestBytes(2);
      Future<Uint8List> fetch(Uri _, int _) {
        requests++;
        return response.future;
      }

      final app = AppDependencies(
        channel: reader,
        database: testDatabase(),
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
        updatePlatform: cnb ? _DirectUpdates() : null,
        updateService: cnb
            ? UpdateService(
                currentBuild: 2337,
                manifestUrl: CnbRelease.latest,
                fetch: fetch,
              )
            : _customService(fetch),
      );
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      await tester.mountAndSettle(
        GalleryApp(
          liveApp: app,
          railLineCatalog: GalleryRailLineCatalog.empty(),
        ),
      );
      await tester.tapAndSettle(find.byTooltip('设置'));
      final check = find.text('检查更新');
      await tester.scrollGalleryTo(check, 250);
      await Scrollable.ensureVisible(tester.element(check), alignment: .5);
      await tester.pumpAndSettle();
      final row = tester.element(find.byType(UpdateCheckButton));
      await tester.tapAndPump(check);
      expect(requests, 1);
      if (waitingForPresenter) {
        // The real presenter waits for passive listening to close.
        unawaited(app.scan.waitForTag());
        response.complete(manifest);
        await tester.pump();
        expect(app.scan.releasing, isTrue);
      }
      await tester.tapAndPump(find.text('致谢'), advanceMs: 400);
      expect(find.text('读卡识途数据源'), findsOneWidget);
      await tester.tapAndPump(find.byTooltip('返回'), advanceMs: 400);
      expect(tester.element(find.byType(UpdateCheckButton)), same(row));
      if (waitingForPresenter) {
        reader.closed.complete();
      } else {
        response.complete(manifest);
      }
      await tester.pumpAndSettle();
      final prompt = find.text(cnb ? '发现新版本' : '发现新版本 next');
      expect(find.byType(AlertDialog), findsNothing);
      expect(prompt, findsNothing);
      expect(find.text('请先完成当前操作，再查看更新'), findsNothing);
      expect(requests, 1);
      await tester.tapAndSettle(check);
      expect(prompt, findsOneWidget);
      expect(requests, 2);
      await tester.tapAndSettle(find.text('暂不更新'));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (delayed, failed) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets('仅成功的手动检查替代等待中的自定义清单，准备展示=$delayed 失败=$failed', (tester) async {
      final idle = ValueNotifier(delayed);
      addTearDown(idle.dispose);
      final ready = Completer<void>();
      var requests = 0;
      final feedback = <String>[];
      final service = _customService((_, _) async {
        final version = ++requests == 1 ? 2 : 1;
        if (requests > 1 && failed) throw const SocketException('offline');
        return _manifestBytes(version);
      });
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
      await tester.tapAndSettle(find.text('检查更新'));
      expect(feedback, failed ? [contains('检查更新失败')] : [latestVersionMessage]);
      ready.complete();
      idle.value = true;
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), failed ? findsOneWidget : findsNothing);
      expect(requests, 2);
      if (failed) {
        await tester.tapAndSettle(find.text('暂不更新'));
      }
    });
  }

  testWidgets('自动与手动重叠检查同一更新只弹一次，之后手动检查仍可再次提示', (t) async {
    final response = Completer<Uint8List>();
    var requests = 0;
    final service = _customService((_, _) {
      requests++;
      return response.future;
    });
    await t.pumpWidget(
      MaterialApp(
        home: UpdatePrompt(
          service: service,
          child: Scaffold(body: UpdateCheckButton(service: service)),
        ),
      ),
    );
    await t.tap(find.text('检查更新'));
    response.complete(_manifestBytes(2));
    await t.pumpAndSettle();
    await t.tapAndSettle(find.text('暂不更新'));
    expect(find.text('发现新版本 next'), findsNothing);
    expect(requests, 1);
    await t.tapAndSettle(find.text('检查更新'));
    expect(find.text('发现新版本 next'), findsOneWidget);
    expect(requests, 2);
  });

  testWidgets('设置行已被回收时下载失败仍在原弹窗提示并可重试', (tester) async {
    final service = _customService((_, _) async => _manifestBytes(2));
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
                    openUrl: (_) async =>
                        ++launches == 1 ? result.future : true,
                    onFeedback: (message, _) => errors.add(message),
                  )
                : const SizedBox(),
          ),
        ),
      ),
    );
    final settings = tester.element(find.byType(UpdateCheckButton));
    await tester.tapAndSettle(find.text('检查更新'));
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
    await tester.tapAndSettle(find.text('前往下载'));
    expect(launches, 2);
    expect(find.byType(AlertDialog), findsNothing);
  });

  test('manual checks bypass startup cache without replacing it', () async {
    var calls = 0;
    final service = UpdateService(
      currentBuild: 1,
      manifestUrl: 'https://example.com/manifest.json',
      fetch: (_, _) async => _manifestBytes(++calls),
    );
    expect((await service.checkOnce())!.build, 1);
    expect((await service.checkNow())!.build, 2);
    expect((await service.checkNow())!.build, 3);
    expect((await service.checkOnce())!.build, 1);
    expect(calls, 3);
  });

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  void useStorage(Directory? directory) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          paths,
          directory == null ? null : (_) async => directory.path,
        );
  }

  ReferenceUpdate packageUpdate(String code, Map<String, dynamic> spec) =>
      ReferenceUpdate.fromJson({
        'url': 'https://example.com/$code.sqlite',
        'package': spec,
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
      useStorage(directory);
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
        useStorage(null);
        await directory.delete(recursive: true);
      }
    });
  }

  test('CU independent install and restart preserve TU', () async {
    final directory = await Directory.systemTemp.createTemp('cu-updates-test-');
    useStorage(directory);
    final bundle = StationFixtureBundle();
    final spec = bundle.packages['CU']!.spec;
    final update = packageUpdate('CU', spec);
    final controller = ReferenceDataController(rootBundle);
    final restart = ReferenceDataController(rootBundle);
    try {
      await controller.initialize();
      await controller.installUpdate(
        'TU',
        packageUpdate('TU', bundle.packages['TU']!.spec),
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
      useStorage(null);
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
        Uri.http('example.com').toString(),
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
          return _manifestBytes(2087);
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
      await tester.mountAndSettle(app());
      expect(find.text('发现新版本 next'), findsOneWidget);
      await tester.tapAndSettle(find.text('暂不更新'));
      await tester.pumpWidget(app());
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.mountAndSettle(app());
      await tester.tapAndSettle(find.text('前往下载'));
      expect(opened.toString(), 'https://example.com/app.apk');
      expect(calls, 1);
    },
  );

  test('TU install and restart retain validated data, corrupt storage leaves TU unavailable', () async {
    final directory = await Directory.systemTemp.createTemp('updates-test-');
    useStorage(directory);
    final previous = publishTuFixture(null, {});
    final updated = publishTuFixture(null, {
      'tunion_card_prefixes':
          '{"entries":[{"prefix":"12345678","issuer":"1234","city":"新城市"}]}',
    });
    final spec = updated.spec;
    final update = packageUpdate('TU', spec);
    final bytes = updated.bytes;
    final controller = ReferenceDataController(rootBundle);
    ReferenceDataController? restarted;
    try {
      await controller.initialize();
      await controller.installUpdate(
        'TU',
        packageUpdate('TU', previous.spec),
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
      final invalidUpdate = packageUpdate('TU', {
        ...spec,
        'bytes': invalid.length,
        'sha256': sha256.convert(invalid).toString(),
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
      useStorage(null);
      await directory.delete(recursive: true);
    }
  });
}
