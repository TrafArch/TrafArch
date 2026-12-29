import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_fixture.dart';

class _ObservedLicense extends LicenseEntry {
  _ObservedLicense(this.index);
  final int index;
  int reads = 0;
  String get name => 'package-${index.toString().padLeft(3, '0')}';
  @override
  Iterable<String> get packages => [name];
  @override
  Iterable<LicenseParagraph> get paragraphs {
    reads++;
    return [LicenseParagraph('License terms for $name', 0)];
  }
}

void main() {
  late GalleryController c;
  setUp(() {
    LicenseRegistry.reset();
    c = sampleGalleryController()..monet = false;
  });
  tearDown(() {
    c.dispose();
    LicenseRegistry.reset();
  });

  Future<void> mount(WidgetTester tester) async {
    tester.useGallerySize(const Size(360, 892));
    c.navigate(GalleryPage.settings);
    await tester.mountAndSettle(GalleryApp(controller: c));
    await tester.scrollGalleryTo(find.text('开放源代码许可'), 350);
    await tester.pumpAndSettle();
    await tester.ensureVisibleAndSettle(find.text('开放源代码许可'));
    await tester.tapAndSettle(find.text('开放源代码许可'));
  }

  Future<void> closeSheet(WidgetTester tester) async {
    await tester.tapAndSettle(find.byTooltip('关闭'));
  }

  testWidgets(
    'opening a long license list parses no closed body and only builds nearby rows',
    (tester) async {
      final entries = List.generate(120, _ObservedLicense.new);
      LicenseRegistry.addLicense(
        () => Stream<LicenseEntry>.fromIterable(entries),
      );
      await mount(tester);
      expect(c.page, GalleryPage.licenses);
      expect(entries.fold(0, (sum, item) => sum + item.reads), 0);
      expect(find.byValueKey('license-row-119'), findsNothing);
      await tester.tapAndSettle(find.text(entries.first.name));
      expect(c.overlay, GalleryOverlay.licenseDetail);
      expect(entries.first.reads, 1);
      expect(
        find.text('License terms for ${entries.first.name}'),
        findsOneWidget,
      );
      await closeSheet(tester);
      expect(c.overlay, isNull);
      c.update(() => c.themeMode = ThemeMode.dark);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text(entries.first.name));
      expect(
        entries.first.reads,
        1,
        reason: 'Reopening the sheet reuses parsed paragraphs',
      );
      await closeSheet(tester);
      await tester.scrollGalleryTo(find.text(entries.last.name), 600);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text(entries.last.name));
      expect(entries.last.reads, 1);
      expect(entries.fold(0, (sum, item) => sum + item.reads), 2);
      expect(
        find.text('License terms for ${entries.last.name}'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed license collection can be retried without parsing collapsed text',
    (tester) async {
      var attempts = 0;
      final entry = _ObservedLicense(1);
      LicenseRegistry.addLicense(() {
        attempts++;
        return attempts == 1
            ? Stream<LicenseEntry>.error(
                StateError('temporary license read failure'),
              )
            : Stream<LicenseEntry>.value(entry);
      });
      await mount(tester);
      expect(find.text('重新加载许可'), findsOneWidget);
      await tester.tapAndSettle(find.text('重新加载许可'));
      expect(attempts, 2);
      expect(find.text(entry.name), findsOneWidget);
      expect(entry.reads, 0);
      await tester.tapAndSettle(find.text(entry.name));
      expect(entry.reads, 1);
      expect(find.text('License terms for ${entry.name}'), findsOneWidget);
      expect(find.text('其他许可证'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
