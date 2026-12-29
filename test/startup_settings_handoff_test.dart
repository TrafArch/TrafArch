import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/settings/presentation/firebase_analytics_tile.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/test_database.dart';

class _Staging extends Fake implements Directory {
  @override
  String get path => 'staging';
  @override
  Future<Directory> createTemp([String? prefix]) async => this;
  @override
  Future<Directory> delete({bool recursive = false}) async => this;
}

class _LaunchFile extends Fake implements File {
  _LaunchFile(this.content);
  String content;
  int reads = 0, probes = 0;
  @override
  String get path => FileSettingsStore.fileName;
  @override
  Directory get parent => _Staging();
  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    content = utf8.decode(bytes);
    return this;
  }

  @override
  Future<File> rename(String newPath) async => this;
  @override
  Future<File> delete({bool recursive = false}) async => this;
  @override
  Future<bool> exists() async {
    probes++;
    return true;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    return utf8.encode(content);
  }
}

final class _LaunchFiles extends IOOverrides {
  _LaunchFiles(this.settings);
  final _LaunchFile settings;
  @override
  File createFile(String path) => path.endsWith(FileSettingsStore.fileName)
      ? settings
      : super.createFile(path);
}

void main() {
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const analytics = MethodChannel('transit_card_analyzer/analytics');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(
      paths,
      (call) async => call.method == 'getApplicationDocumentsDirectory'
          ? 'fake-documents'
          : null,
    );
  });
  tearDown(() {
    for (final channel in [paths, analytics, DynamicColorPlugin.channel]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  for (final revoke in [true, false]) {
    testWidgets('平台回执等待期间跨实例写入，只有协议变化才复核授权，撤回=$revoke', (tester) async {
      final file = _LaunchFile(
        'accepted_eula_and_privacy=v3:analytics-on\nmonet_enabled=false\n',
      );
      final query = Completer<bool>();
      final updates = <bool>[];
      messenger.setMockMethodCallHandler(analytics, (call) async {
        if (call.method == 'isAvailable') return query.future;
        updates.add(call.arguments as bool);
        return null;
      });
      await IOOverrides.runWithIOOverrides(() async {
        await tester.mountAndSettle(const LegalConsentGate(child: SizedBox()));
        expect(file.reads, 1);
        expect(updates, isEmpty);
        final writer = FileSettingsStore();
        await (revoke
            ? writer.write(SettingsKeys.legalConsent, 'v3:analytics-off')
            : writer.write(SettingsKeys.themeMode, 'light'));
        final reads = file.reads;
        query.complete(true);
        await tester.pumpAndSettle();
        expect(file.reads - reads, revoke ? 1 : 0);
        expect(updates, [!revoke]);
        expect(
          tester
              .widget<AnalyticsPreferenceScope>(
                find.byType(AnalyticsPreferenceScope),
              )
              .enabled,
          !revoke,
        );
        await tester.pumpWidget(const SizedBox());
      }, _LaunchFiles(file));
    });
  }

  for (final dynamicColor in [true, false]) {
    testWidgets('默认设置已到达时，首次挂载主应用即提交正确外观，莫奈=$dynamicColor', (tester) async {
      final file = _LaunchFile(
        'accepted_eula_and_privacy=v3:analytics-off\ntheme_mode=dark\n'
        'monet_enabled=$dynamicColor\ngallery_monet_palette=ff438157,,\n',
      );
      final query = Completer<bool>();
      var samples = 0;
      final requests = <String>[];
      messenger.setMockMethodCallHandler(analytics, (call) async {
        requests.add('analytics');
        return query.future;
      });
      messenger.setMockMethodCallHandler(DynamicColorPlugin.channel, (_) async {
        requests.add('wallpaper');
        samples++;
        return Int32List(65)..[4] = 0xff438157;
      });
      final database = testDatabase();
      var apps = 0;
      late final FileSettingsStore store;
      tester.binding.resetFirstFrameSent();
      await IOOverrides.runWithIOOverrides(() async {
        await tester.pumpWidget(
          LegalConsentGate(
            child: Builder(
              builder: (context) {
                return TransitCardAnalyzerApp(
                  enableUpdateChecks: false,
                  createDependencies: () {
                    apps++;
                    store = LegalConsentGate.startupStoreOf(context)!;
                    return AppDependencies(
                      database: database,
                      settingsStore: store,
                      nfcAdapterStates: const Stream.empty(),
                      felicaReaderSupport: () async => false,
                      logger: AppLogger(store: MemoryLogStore()),
                      bundle: MissingTestAssets(),
                    );
                  },
                );
              },
            ),
          ),
        );
        await tester.idle();
        expect(apps, 0);
        expect(samples, dynamicColor ? 1 : 0);
        expect(requests, [if (dynamicColor) 'wallpaper', 'analytics']);
        expect(tester.binding.sendFramesToEngine, isFalse);
        await tester.pump();
        final action = find.text('开始读取');
        expect(action, findsOneWidget);
        expect(tester.binding.sendFramesToEngine, isTrue);
        final tokens = Theme.of(tester.element(action))
            .extension<GalleryTokens>()!;
        expect(tokens.dynamic, dynamicColor);
        expect(tokens.dark, isTrue);
        expect((file.reads, file.probes), (1, 0));
        expect(query.isCompleted, isFalse);
        expect(store.hasStartupRead, isFalse);
        query.complete(false);
        await tester.pumpAndSettle();
        expect(apps, 1);
        expect(samples, dynamicColor ? 1 : 0);
        expect(file.reads, 1);
        file.content = 'theme_mode=light\n';
        final theme = store.read(SettingsKeys.themeMode);
        await tester.pump();
        expect(await theme, 'light');
        expect(file.reads, 2);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, _LaunchFiles(file));
    });
  }
}
