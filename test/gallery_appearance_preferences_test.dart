import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_appearance.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/picked_image_fixture.dart';

class _ReadGate {
  final started = Completer<void>();
  final release = Completer<void>();

  Future<void> wait() {
    if (!started.isCompleted) started.complete();
    return release.future;
  }
}

class _Settings implements SettingsStore {
  final values = <String, String>{};
  _ReadGate? readGate;
  int failedReads = 0;
  bool fail = false;
  Completer<void>? block;
  Completer<void>? started;
  void Function()? afterWrite;

  @override
  Future<String?> read(String key) async {
    final saved = values[key];
    if (key == SettingsKeys.galleryAppearance) {
      if (readGate case final gate?) await gate.wait();
      if (failedReads > 0) {
        failedReads--;
        throw const FileSystemException('private-path');
      }
    }
    return saved;
  }

  @override
  Future<void> write(String key, String value) async {
    if (key == SettingsKeys.galleryAppearance) {
      if (started case final gate? when !gate.isCompleted) gate.complete();
      await block?.future;
      if (fail) throw const FileSystemException('private-path');
    }
    values[key] = value;
    if (key == SettingsKeys.galleryAppearance) afterWrite?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Settings settings;

  setUp(() => settings = _Settings());

  GalleryPreferences preferences() {
    final prefs = GalleryPreferences.fromStore(settings);
    addTearDown(prefs.dispose);
    return prefs;
  }

  Future<GalleryPreferences> reopen() async {
    final prefs = preferences();
    await prefs.load();
    return prefs;
  }

  Future<GalleryBackground> photo({bool alternate = false}) async {
    final path = alternate
        ? 'assets/gallery/city-union-logo.png'
        : 'assets/icon/app_icon.png';
    return GalleryBackground.decode(await File(path).readAsBytes());
  }

  Future<GalleryBackground> savedPhoto() async {
    final image = await photo();
    final style = (await reopen()).appearance;
    await style.setBackground(image);
    await style.setTransparency(78);
    await style.setMaterial(GalleryMaterial.acrylic);
    return image;
  }

  for (final directory in [false, true]) {
    test('等待${directory ? "背景图目录" : "外观设置文本"}时改选材质，恢复背景后才确认保存', () async {
      _ReadGate? supportGate;
      pickedImageCache(beforeSupport: () async => supportGate?.wait());
      final image = await savedPhoto();
      final original = settings.values[SettingsKeys.galleryAppearance];
      final gate = _ReadGate();
      if (directory) {
        supportGate = gate;
      } else {
        settings.readGate = gate;
      }
      final prefs = preferences();
      final style = prefs.appearance;
      final loading = prefs.load();
      await gate.started.future;
      unawaited(style.setMaterial(GalleryMaterial.micaAlt));
      unawaited(style.setMaterial(GalleryMaterial.mica));
      expect(style.material, GalleryMaterial.mica);
      var finished = false;
      final saving = prefs.finishPreferenceWrites().then(
        (_) => finished = true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      expect(settings.values[SettingsKeys.galleryAppearance], original);
      gate.release.complete();
      await loading;
      await saving;
      expect(finished, isTrue);
      expect(prefs.hasUnsavedPreferences, isFalse);
      for (final actual in [style, (await reopen()).appearance]) {
        expect(actual.material, GalleryMaterial.mica);
        expect(actual.transparency, 78);
        expect(actual.background?.bytes, image.bytes);
        expect(actual.error, isNull);
      }
    });
  }

  test('外观读取等待期间预览透明度，交接保存最新预览并保留原图和材质', () async {
    pickedImageCache();
    final image = await savedPhoto();
    final gate = settings.readGate = _ReadGate();
    final prefs = preferences();
    final loading = prefs.load();
    await gate.started.future;
    prefs.appearance.previewTransparency(17);
    final saving = prefs.finishPreferenceWrites();
    prefs.appearance.previewTransparency(29);
    gate.release.complete();
    await loading;
    await saving;
    for (final style in [prefs.appearance, (await reopen()).appearance]) {
      expect(style.transparency, 29);
      expect(style.material, GalleryMaterial.acrylic);
      expect(style.background?.bytes, image.bytes);
    }
  });

  test('再次加载不能让写入前的旧材质覆盖已确认的新选择', () async {
    final prefs = await reopen();
    await prefs.appearance.setMaterial(GalleryMaterial.acrylic);
    settings.started = Completer<void>();
    settings.block = Completer<void>();
    final saving = prefs.appearance.setMaterial(GalleryMaterial.mica);
    await settings.started!.future;
    final gate = settings.readGate = _ReadGate();
    final reloading = prefs.load();
    await Future<void>.delayed(Duration.zero);
    settings.block!.complete();
    await saving;
    gate.release.complete();
    await reloading;
    expect(prefs.appearance.material, GalleryMaterial.mica);
    expect((await reopen()).appearance.material, GalleryMaterial.mica);
  });

  for (final failures in [1, 2]) {
    test('读取外观失败 $failures 次，修改材质不以默认值清除原图和透明度', () async {
      pickedImageCache();
      final image = await savedPhoto();
      final original = settings.values[SettingsKeys.galleryAppearance];
      settings.failedReads = failures;
      final prefs = await reopen();
      expect(prefs.appearance.error, isNotNull);
      await prefs.appearance.setMaterial(GalleryMaterial.mica);
      expect(prefs.appearance.material, GalleryMaterial.mica);
      if (failures == 2) {
        expect(settings.values[SettingsKeys.galleryAppearance], original);
        expect(prefs.hasUnsavedPreferences, isTrue);
        expect(prefs.appearance.error, isNot(contains('private-path')));
        await prefs.retryUnsavedPreferences();
      }
      expect(prefs.hasUnsavedPreferences, isFalse);
      for (final style in [prefs.appearance, (await reopen()).appearance]) {
        expect(style.material, GalleryMaterial.mica);
        expect(style.transparency, 78);
        expect(style.background?.bytes, image.bytes);
        expect(style.error, isNull);
      }
    });
  }

  test('缺省外观不改变画布，损坏配置不阻断其他设置加载', () async {
    final initial = await reopen();
    expect(initial.appearance.material, GalleryMaterial.none);
    expect(initial.appearance.background, isNull);
    settings.values[SettingsKeys.galleryAppearance] = '{';
    settings.values[SettingsKeys.galleryPredictiveBackEnabled] = 'false';
    final restored = await reopen();
    expect(restored.appearance.error, isNotNull);
    expect(restored.appearance.material, GalleryMaterial.none);
    expect(restored.enabled, isFalse);
    expect(restored.hasUnsavedPreferences, isFalse);
    settings.values[SettingsKeys.galleryAppearance] =
        '{"material":"newer","transparency":130}';
    final future = await reopen();
    expect(future.appearance.material, GalleryMaterial.none);
    expect(future.appearance.transparency, inInclusiveRange(0, 100));
  });

  test('写入失败保留选择，可从应用统一重试，重新进入仍还原材质与透明度', () async {
    final prefs = await reopen();
    settings.fail = true;
    await prefs.appearance.setMaterial(GalleryMaterial.micaAlt);
    expect(prefs.hasUnsavedPreferences, isTrue);
    expect(prefs.appearance.error, isNot(contains('private-path')));
    expect(prefs.appearance.material, GalleryMaterial.micaAlt);
    settings.fail = false;
    await prefs.retryUnsavedPreferences();
    expect(prefs.hasUnsavedPreferences, isFalse);
    expect((await reopen()).appearance.material, GalleryMaterial.micaAlt);

    settings.block = Completer<void>();
    settings.started = Completer<void>();
    unawaited(prefs.appearance.setMaterial(GalleryMaterial.acrylic));
    await settings.started!.future;
    final finished = prefs.finishPreferenceWrites();
    unawaited(prefs.appearance.setTransparency(100));
    unawaited(prefs.appearance.setMaterial(GalleryMaterial.mica));
    unawaited(prefs.appearance.setTransparency(0));
    settings.block!.complete();
    await finished;
    final last = (await reopen()).appearance;
    expect(last.material, GalleryMaterial.mica);
    expect(last.transparency, 0);
  });

  test('本机副本与设置文本分离，重启能读，移除不影响相册原图及材质', () async {
    final root = pickedImageCache().parent;
    final original = File('assets/icon/app_icon.png');
    final image = await GalleryBackground.decode(await original.readAsBytes());
    final prefs = await reopen();
    await prefs.appearance.setBackground(image);
    await prefs.appearance.setMaterial(GalleryMaterial.acrylic);
    await prefs.appearance.setTransparency(78);
    expect(
      settings.values[SettingsKeys.galleryAppearance]!.length,
      lessThan(200),
    );
    expect(
      settings.values[SettingsKeys.galleryAppearance],
      isNot(contains(original.path)),
    );
    final saved = await reopen();
    expect(saved.appearance.background!.bytes, image.bytes);
    expect(saved.appearance.transparency, 78);
    await saved.appearance.setBackground(null);
    final removed = (await reopen()).appearance;
    expect(removed.background, isNull);
    expect(removed.material, GalleryMaterial.acrylic);
    expect(original.existsSync(), isTrue);
    expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('交接时提交仍在预览的透明度，不重复写入背景图', () async {
    final root = pickedImageCache().parent;
    final prefs = await reopen();
    final image = await GalleryBackground.decode(
      await File('assets/icon/app_icon.png').readAsBytes(),
    );
    await prefs.appearance.setBackground(image);
    final file = root.listSync(recursive: true).whereType<File>().single;
    final baseline = await file.readAsBytes();
    // A slider gesture must not require a writable image staging path.
    await Directory('${file.path}.tmp').create();
    prefs.appearance.previewTransparency(21);
    prefs.appearance.previewTransparency(53);
    prefs.appearance.previewTransparency(89);
    await prefs.finishPreferenceWrites();
    expect(prefs.hasUnsavedPreferences, isFalse);
    expect((await reopen()).appearance.transparency, 89);
    expect(await file.readAsBytes(), baseline);
  });

  test('换图写入受阻时保留原图，重试后才提交新图', () async {
    final root = pickedImageCache().parent;
    final prefs = await reopen();
    final first = await photo();
    final next = await photo(alternate: true);
    await prefs.appearance.setBackground(first);
    final file = root.listSync(recursive: true).whereType<File>().single;
    final blocker = await Directory('${file.path}.tmp').create();
    await prefs.appearance.setBackground(next);
    expect(prefs.hasUnsavedPreferences, isTrue);
    expect(prefs.appearance.background, same(next));
    expect((await reopen()).appearance.background!.bytes, first.bytes);
    await blocker.delete();
    await prefs.retryUnsavedPreferences();
    expect(prefs.hasUnsavedPreferences, isFalse);
    expect((await reopen()).appearance.background!.bytes, next.bytes);
  });

  for (final remove in [false, true]) {
    test('${remove ? "移除" : "更换"}背景时等待偏好确认，失败后保留旧图和原设置，重试提交新选择', () async {
      final root = pickedImageCache().parent;
      final prefs = await reopen();
      final first = await photo();
      final next = remove ? null : await photo(alternate: true);
      final style = prefs.appearance;
      await style.setBackground(first);
      await style.setMaterial(GalleryMaterial.mica);
      await style.setTransparency(78);
      final original = settings.values[SettingsKeys.galleryAppearance];
      final file = root.listSync().whereType<File>().single;
      settings.block = Completer<void>();
      settings.started = Completer<void>();
      settings.fail = true;
      style.previewTransparency(24);
      final saving = style.setBackground(next);
      await settings.started!.future;
      final during = (await reopen()).appearance;
      settings.block!.complete();
      await saving;

      expect(style.background, same(next));
      expect(style.transparency, 24);
      expect(prefs.hasUnsavedPreferences, isTrue);
      expect(during.background?.bytes, first.bytes);
      expect(during.transparency, 78);
      expect(settings.values[SettingsKeys.galleryAppearance], original);
      final saved = (await reopen()).appearance;
      expect(saved.error, isNull);
      expect(saved.background?.bytes, first.bytes);
      expect(saved.material, GalleryMaterial.mica);
      expect(saved.transparency, 78);
      expect(root.listSync().whereType<File>().single.path, file.path);

      settings.fail = false;
      await prefs.retryUnsavedPreferences();
      expect(prefs.hasUnsavedPreferences, isFalse);
      final retried = (await reopen()).appearance;
      expect(retried.background?.bytes, next?.bytes);
      expect(retried.hasImage, !remove);
      expect(retried.transparency, 24);
      expect(retried.error, isNull);
      expect(file.existsSync(), !remove);
    });
  }

  test('首次选图时偏好写失败不留下孤立图片，重试后重复选择不重写文件', () async {
    final root = pickedImageCache().parent;
    final prefs = await reopen();
    final image = await photo();
    settings.fail = true;
    await prefs.appearance.setBackground(image);
    expect(prefs.hasUnsavedPreferences, isTrue);
    expect(root.listSync().whereType<File>(), isEmpty);
    settings.fail = false;
    await prefs.retryUnsavedPreferences();
    final file = root.listSync().whereType<File>().single;
    await Directory('${file.path}.tmp').create();
    await prefs.appearance.setBackground(image);
    await prefs.appearance.setMaterial(GalleryMaterial.micaAlt);
    expect(prefs.hasUnsavedPreferences, isFalse);
    expect((await reopen()).appearance.background?.bytes, image.bytes);
  });

  test('换图等待写入期间移除再改回旧图，最后的透明度和图片一起生效', () async {
    pickedImageCache();
    final prefs = await reopen();
    final first = await photo();
    final next = await photo(alternate: true);
    await prefs.appearance.setBackground(first);
    settings.block = Completer<void>();
    settings.started = Completer<void>();
    unawaited(prefs.appearance.setBackground(next));
    await settings.started!.future;
    final during = (await reopen()).appearance;
    final finished = prefs.finishPreferenceWrites();
    unawaited(prefs.appearance.setBackground(null));
    unawaited(prefs.appearance.setBackground(first));
    unawaited(prefs.appearance.setTransparency(31));
    settings.block!.complete();
    await finished;
    expect(during.background?.bytes, first.bytes);
    final saved = (await reopen()).appearance;
    expect(saved.background?.bytes, first.bytes);
    expect(saved.transparency, 31);
    expect(prefs.hasUnsavedPreferences, isFalse);
  });

  for (final rollbackFails in [false, true]) {
    test('偏好确认后暂存图丢失，原图可用并可重试，回滚失败=$rollbackFails', () async {
      final root = pickedImageCache().parent;
      final prefs = await reopen();
      final first = await photo();
      final next = await photo(alternate: true);
      await prefs.appearance.setBackground(first);
      final file = root.listSync().whereType<File>().single;
      final original = settings.values[SettingsKeys.galleryAppearance];
      settings.afterWrite = () {
        settings.afterWrite = null;
        final staging = File('${file.path}.tmp');
        if (staging.existsSync()) staging.deleteSync();
        settings.fail = rollbackFails;
      };
      prefs.appearance.previewTransparency(99);
      await prefs.appearance.setBackground(next);
      expect(prefs.hasUnsavedPreferences, isTrue);
      expect(prefs.appearance.background, same(next));
      expect(await file.readAsBytes(), first.bytes);
      if (rollbackFails) {
        expect(prefs.appearance.error, contains('未完全保存'));
      } else {
        expect(settings.values[SettingsKeys.galleryAppearance], original);
      }
      settings.fail = false;
      await prefs.retryUnsavedPreferences();
      expect(prefs.hasUnsavedPreferences, isFalse);
      final saved = (await reopen()).appearance;
      expect(saved.background?.bytes, next.bytes);
      expect(saved.transparency, 99);
      expect(saved.error, isNull);
    });
  }

  test('损坏的背景能重新选择和清除，其他外观设置仍可用', () async {
    final root = pickedImageCache().parent;
    final prefs = await reopen();
    await prefs.appearance.setBackground(
      await GalleryBackground.decode(
        await File('assets/icon/app_icon.png').readAsBytes(),
      ),
    );
    await prefs.appearance.setMaterial(GalleryMaterial.mica);
    final file = root.listSync(recursive: true).whereType<File>().single;
    await file.writeAsString('broken');
    final saved = (await reopen()).appearance;
    expect(saved.material, GalleryMaterial.mica);
    expect(saved.background, isNull);
    expect(saved.error, isNotNull);
    await saved.setBackground(null);
    expect(file.existsSync(), isFalse);
    expect((await reopen()).appearance.error, isNull);
  });
}
