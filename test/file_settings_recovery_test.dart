import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('损坏的设置行不阻断同意记录读取、重写及后续启动', () async {
    final dir = await Directory.systemTemp.createTemp('trafarch-settings-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(dir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/${FileSettingsStore.fileName}');
    await file.writeAsBytes([
      ...utf8.encode('theme_mode=dark\n'),
      ...utf8.encode('accepted_eula_and_privacy='),
      0xe4,
      0xb8,
      10,
      ...utf8.encode('haptic_enabled=false\n'),
    ]);
    final store = FileSettingsStore();
    await expectLater(store.read(SettingsKeys.legalConsent), throwsA(isA<FileSystemException>()));
    await store.write(SettingsKeys.legalConsent, 'v2:analytics-off');
    final restarted = FileSettingsStore();
    expect(await restarted.read(SettingsKeys.legalConsent), 'v2:analytics-off');
    expect(await restarted.read(SettingsKeys.themeMode), 'dark');
    expect(await restarted.read(SettingsKeys.hapticEnabled), 'false');
    // Even a wholly unreadable legacy file can acquire a fresh consent receipt.
    await file.writeAsBytes([0xff, 0xfe]);
    await expectLater(
      store.read(SettingsKeys.legalConsent),
      throwsA(isA<FileSystemException>()),
    );
    await store.write(SettingsKeys.legalConsent, 'v2:analytics-off');
    expect(await restarted.read(SettingsKeys.legalConsent), 'v2:analytics-off');
    expect((await file.readAsBytes()).take(2), [0xff, 0xfe]);
  });
}
