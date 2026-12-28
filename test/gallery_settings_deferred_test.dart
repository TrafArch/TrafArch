import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_scroll.dart';
import 'support/test_database.dart';

class _Preferences extends GalleryPreferences {
  int errorReads = 0;

  @override
  String? get error {
    errorReads++;
    return super.error;
  }
}

class _Updates extends UpdateService {
  _Updates()
    : super(
        currentBuild: 1,
        manifestUrl: 'https://example.invalid/manifest.json',
        fetch: (_, _) => throw StateError('打开设置时不应发起更新检查'),
      );

  int configurationReads = 0;

  @override
  bool get isConfigured {
    configurationReads++;
    return super.isConfigured;
  }
}

void main() {
  testWidgets('设置页仅在列表接近外观和关于区块时读取对应状态', (tester) async {
    tester.view.physicalSize = const Size(412, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final preferences = _Preferences();
    addTearDown(preferences.dispose);
    final updates = _Updates();
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      settingsStore: MemorySettingsStore(),
      logger: AppLogger(store: MemoryLogStore()),
      updateService: updates,
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('读卡与数据'), findsOneWidget);
    expect(find.text('外观主题'), findsNothing);
    expect((preferences.errorReads, updates.configurationReads), (0, 0));

    Future<void> reveal(String label) async {
      await tester.scrollUntilVisible(
        find.text(label),
        180,
        scrollable: galleryVerticalScroll(),
      );
      await tester.pumpAndSettle();
    }

    await reveal('外观主题');
    expect(preferences.errorReads, greaterThan(0));
    expect(updates.configurationReads, 0);
    expect(find.text('青绿'), findsNothing);
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(app.settings.themeMode, ThemeMode.dark);
    await tester.tap(find.text('莫奈取色'));
    await tester.pumpAndSettle();
    expect(app.monetEnabled, isFalse);
    await reveal('青绿');
    await tester.tap(find.text('青绿'));
    await tester.pumpAndSettle();
    expect(app.settings.manualPalette, 'teal');
    expect(updates.configurationReads, 0);

    await reveal('检查更新');
    expect(updates.configurationReads, greaterThan(0));
    expect(find.text('检查交通资料更新'), findsOneWidget);
    expect(find.text('外观主题'), findsNothing);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('青绿'),
      -180,
      scrollable: galleryVerticalScroll(),
    );
    await tester.pumpAndSettle();
    final swatch = find.widgetWithText(TextButton, '青绿');
    final fill = find.descendant(of: swatch, matching: find.byType(Container));
    final check = find.descendant(
      of: swatch,
      matching: find.byIcon(Icons.check_rounded),
    );
    final colors = GalleryColorEngine.generate(
      GalleryThemeSpec.byId('teal'),
      dark: true,
      highContrast: true,
    ).roles;
    final decoration =
        tester.widget<Container>(fill).decoration! as BoxDecoration;
    expect(decoration.color, colors.primary);
    expect(tester.widget<Icon>(check).color, colors.onPrimary);
    await reveal('下沉');
    await tester.tap(find.text('下沉'));
    await tester.pumpAndSettle();
    expect(app.settings.dockedNavigation, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
