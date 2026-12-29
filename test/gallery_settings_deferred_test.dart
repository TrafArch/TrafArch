import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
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
    tester.useGallerySize(const Size(412, 320));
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
    await tester.mountAndSettle(
      GalleryApp(liveApp: app, preferences: preferences),
    );
    await tester.tapAndSettle(find.byTooltip('设置'));
    expect(find.text('读卡与数据'), findsOneWidget);
    expect(find.text('外观主题'), findsNothing);
    expect((preferences.errorReads, updates.configurationReads), (0, 0));

    Future<void> reveal(String label) async {
      await tester.scrollGalleryTo(find.text(label), 180);
      await tester.pumpAndSettle();
    }

    await reveal('外观主题');
    expect(preferences.errorReads, greaterThan(0));
    expect(updates.configurationReads, 0);
    expect(find.text('青绿'), findsNothing);
    await tester.tapAndSettle(find.text('深色'));
    expect(app.settings.themeMode, ThemeMode.dark);
    await tester.tapAndSettle(find.text('莫奈取色'));
    expect(app.monetEnabled, isFalse);
    await reveal('青绿');
    await tester.tapAndSettle(find.text('青绿'));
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
    await tester.scrollGalleryTo(find.text('青绿'), -180);
    await tester.pumpAndSettle();
    final swatch = find.widgetWithText(TextButton, '青绿');
    final fill = swatch.descendant(find.byType(Container));
    final check = swatch.descendant(find.byIcon(Icons.check_rounded));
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
    await tester.tapAndSettle(find.text('下沉'));
    expect(app.settings.dockedNavigation, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
