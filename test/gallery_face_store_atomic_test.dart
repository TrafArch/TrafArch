import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// The platform interface lets this test exercise real files in a private temporary directory.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.directory);
  final Directory directory;

  @override
  Future<String?> getApplicationDocumentsPath() async => directory.path;
}

GalleryFaceSnapshot _snapshot(int value) => GalleryFaceSnapshot(
  image: Uint8List.fromList([value]),
  width: value.toDouble(),
  height: 1,
  detail: GalleryFaceCrop(scale: value.toDouble()),
  list: const GalleryFaceCrop(),
);

void main() {
  late Directory root;
  late String base;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('trafarch_face_');
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(root);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await root.delete(recursive: true);
    });
    final dir = await Directory('${root.path}/gallery_faces').create();
    base = '${dir.path}/Y2FyZA';
  });

  test('旧卡面仅提取原图和两套裁切，再次保存时丢弃附加贴图', () async {
    final original = await File('assets/icon/app_icon.png').readAsBytes();
    final crop = {'scale': 1, 'x': -1, 'y': 0, 'rotation': 0};
    final header = jsonEncode({
      'width': 512,
      'height': 512,
      'detail': crop,
      'list': {...crop, 'x': 1},
      'sourceLength': original.length,
      'renderVersion': 1,
      'textures': [
        for (var i = 0; i < 2; i++) [0, 0, 0, original.length, 0],
      ],
    });
    final file = File('$base.face');
    await file.writeAsBytes(
      (BytesBuilder()
            ..add(utf8.encode('$header\n'))
            ..add(original)
            ..add(original)
            ..add(original))
          .takeBytes(),
    );
    final store = FileGalleryFaceStore();
    final restored = (await store.read('card'))!;
    expect(restored.image, original);
    expect(restored.image!.buffer.lengthInBytes, original.length);
    expect(restored.detail.offsetX, -1);
    expect(restored.list.offsetX, 1);
    await store.write('card', restored);
    final saved = await file.readAsBytes();
    final end = saved.indexOf(0x0a);
    final metadata = jsonDecode(utf8.decode(saved.sublist(0, end))) as Map;
    expect(metadata.containsKey('textures'), isFalse);
    expect(saved.sublist(end + 1), original);
    final reopened = (await store.read('card'))!;
    expect(reopened.detail.offsetX, -1);
    expect(reopened.list.offsetX, 1);
  });

  test('启动只枚举已提交的卡面与旧版元数据，忽略暂存和无效文件名', () async {
    final store = FileGalleryFaceStore();
    await store.write('卡片/二', _snapshot(1));
    await File('$base.json').writeAsString('{}');
    await File('$base.img').writeAsBytes([3]);
    await File('${root.path}/gallery_faces/Ig.face.tmp').writeAsBytes([0]);
    await File('${root.path}/gallery_faces/!invalid.face').writeAsBytes([1]);
    expect(await store.savedFaceIds(), {'卡片/二', 'card'});
    await store.delete('card');
    expect(await store.savedFaceIds(), {'卡片/二'});
  });

  test('damaged modern face can be deleted and undone byte for byte', () async {
    final prefs = GalleryPreferences(faceStore: FileGalleryFaceStore());
    addTearDown(prefs.dispose);
    final file = File('$base.face');
    for (final bytes in [
      [255, 1, 2],
      utf8.encode('{invalid}\nimage'),
    ]) {
      await file.writeAsBytes(bytes);
      final backup = await prefs.snapshotForUndo('card');
      expect(await prefs.clearFaceImage('card'), isTrue);
      expect(await file.exists(), isFalse);
      expect(await prefs.restoreFaceBackup('card', backup!), isTrue);
      expect(await file.readAsBytes(), bytes);
      expect(await prefs.restoreFaceBackup('card', backup), isTrue);
      await prefs.persistFaceSnapshot('card', _snapshot(4));
      expect(await prefs.restoreFaceBackup('card', backup), isFalse);
      expect((await FileGalleryFaceStore().read('card'))?.image, [4]);
    }
  });

  test('预设写入失败后，撤回删除恢复已保存的照片和裁切', () async {
    final prefs = GalleryPreferences(faceStore: FileGalleryFaceStore());
    addTearDown(prefs.dispose);
    await prefs.persistFaceSnapshot('card', _snapshot(7));
    final blocked = await Directory('$base.face.tmp').create();
    expect(
      await prefs.persistFaceSnapshot(
        'card',
        const GalleryFaceSnapshot.preset('amber'),
      ),
      isFalse,
    );
    await blocked.delete();

    final backup = await prefs.snapshotForUndo('card');
    expect(await prefs.clearFaceImage('card'), isTrue);
    expect(await prefs.restoreFaceBackup('card', backup!), isTrue);
    final restored = await FileGalleryFaceStore().read('card');
    expect(restored?.image, [7]);
    expect(restored?.detail.scale, 7);
  });

  test('预设原子替换图片，删除与撤回后重开仍可恢复预设', () async {
    final prefs = GalleryPreferences(faceStore: FileGalleryFaceStore());
    addTearDown(prefs.dispose);
    await prefs.persistFaceSnapshot('card', _snapshot(7));
    const preset = GalleryFaceSnapshot.preset('amber');
    final blocked = await Directory('$base.face.tmp').create();
    expect(await prefs.persistFaceSnapshot('card', preset), isFalse);
    expect((await FileGalleryFaceStore().read('card'))!.image, [7]);
    await blocked.delete();
    expect(await prefs.persistFaceSnapshot('card', preset), isTrue);

    final reopened = GalleryPreferences(faceStore: FileGalleryFaceStore());
    addTearDown(reopened.dispose);
    final backup = await reopened.snapshotForUndo('card');
    expect(await reopened.clearFaceImage('card'), isTrue);
    expect(await FileGalleryFaceStore().read('card'), isNull);
    expect(await reopened.restoreFaceBackup('card', backup!), isTrue);
    expect((await FileGalleryFaceStore().read('card'))?.preset, 'amber');
  });

  test('旧卡面残件可随卡删除，撤回逐字节恢复唯一的原文件', () async {
    final prefs = GalleryPreferences(faceStore: FileGalleryFaceStore());
    addTearDown(prefs.dispose);
    expect(await prefs.snapshotForUndo('card'), isNull);
    for (final extension in ['img', 'json']) {
      final file = File('$base.$extension');
      final other = File('$base.${extension == 'img' ? 'json' : 'img'}');
      const bytes = [0, 255, 42];
      await file.writeAsBytes(bytes);
      final backup = await prefs.snapshotForUndo('card');
      expect(await file.readAsBytes(), bytes);
      expect(await prefs.clearFaceImage('card'), isTrue);
      expect(await file.exists(), isFalse);
      expect(await prefs.restoreFaceBackup('card', backup!), isTrue);
      expect(await file.readAsBytes(), bytes);
      expect(await other.exists(), isFalse);
      expect(await File('$base.face').exists(), isFalse);
      expect(await prefs.persistFaceSnapshot('card', _snapshot(3)), isTrue);
      expect(await prefs.restoreFaceBackup('card', backup), isFalse);
      expect((await FileGalleryFaceStore().read('card'))!.image, [3]);
      await prefs.clearFaceImage('card');
    }
  });

  for (final (kind, header) in [
    ('无效 UTF-8', [255, 0, 42]),
    ('截断 JSON', utf8.encode('{"width":')),
    ('缺少裁切参数', utf8.encode('{"width":1,"height":1}')),
  ]) {
    test('旧版卡面$kind 可随卡删除，撤回时逐字节恢复两个文件', () async {
      final prefs = GalleryPreferences(faceStore: FileGalleryFaceStore());
      addTearDown(prefs.dispose);
      final metadata = File('$base.json');
      final image = File('$base.img');
      const bytes = [1, 2, 255, 3];
      await metadata.writeAsBytes(header);
      await image.writeAsBytes(bytes);
      final backup = (await prefs.snapshotForUndo('card'))!;
      expect(await prefs.clearFaceImage('card'), isTrue);
      expect(await metadata.exists(), isFalse);
      expect(await image.exists(), isFalse);
      expect(await prefs.restoreFaceBackup('card', backup), isTrue);
      expect(await prefs.restoreFaceBackup('card', backup), isTrue);
      expect(await metadata.readAsBytes(), header);
      expect(await image.readAsBytes(), bytes);
      expect(await File('$base.face').exists(), isFalse);

      await image.delete();
      await metadata.writeAsString('newer');
      expect(await prefs.restoreFaceBackup('card', backup), isFalse);
      expect(await image.exists(), isFalse);
      expect(await metadata.readAsString(), 'newer');
      expect(await prefs.persistFaceSnapshot('card', _snapshot(3)), isTrue);
      expect(await prefs.restoreFaceBackup('card', backup), isFalse);
      expect((await FileGalleryFaceStore().read('card'))!.image, [3]);
    });
  }

  test('撤回补回旧卡面缺失一半的文件并保留未知字段', () async {
    final store = FileGalleryFaceStore();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    final crop = {'scale': 2, 'x': 0, 'y': 0, 'rotation': 0};
    final header = jsonEncode({
      'width': 1,
      'height': 1,
      'detail': crop,
      'list': crop,
      'extra': '原始值',
    });
    final image = File('$base.img');
    final metadata = File('$base.json');
    await image.writeAsBytes([3, 4]);
    await metadata.writeAsString(header);
    final backup = (await prefs.snapshotForUndo('card'))!;
    await metadata.delete();
    expect(await prefs.restoreFaceBackup('card', backup), isTrue);
    expect(await metadata.readAsString(), header);
    expect((await store.read('card'))!.detail.scale, 2);
    expect(await image.readAsBytes(), [3, 4]);
    await prefs.clearFaceImage('card');
    final blocked = await Directory('$base.img.tmp').create();
    expect(await prefs.restoreFaceBackup('card', backup), isFalse);
    expect(await image.exists(), isFalse);
    expect(await metadata.exists(), isFalse);
    await blocked.delete();
    expect(await prefs.restoreFaceBackup('card', backup), isTrue);
    expect((await store.read('card'))!.image, [3, 4]);
  });

  test('failed replacement leaves a readable, complete legacy face', () async {
    final crop = {'scale': 1, 'x': 0, 'y': 0, 'rotation': 0};
    await File('$base.img').writeAsBytes([1]);
    await File('$base.json').writeAsString(
      jsonEncode({'width': 1, 'height': 1, 'detail': crop, 'list': crop}),
    );
    final store = FileGalleryFaceStore();
    expect((await store.read('card'))!.image!.single, 1);
    // A staging write must fail before changing either published value.
    final blocked = await Directory('$base.face.tmp').create();
    await expectLater(
      store.write('card', _snapshot(2)),
      throwsA(isA<FileSystemException>()),
    );
    final old = (await FileGalleryFaceStore().read('card'))!;
    expect((old.image!.single, old.width, old.detail.scale), (1, 1.0, 1.0));
    await blocked.delete();
    await store.write('card', _snapshot(2));
    final saved = (await store.read('card'))!;
    expect(
      (saved.image!.single, saved.width, saved.detail.scale),
      (2, 2.0, 2.0),
    );
    // A process can stop before the atomic publication. Reopening ignores its partial output.
    await File('$base.face.tmp').writeAsBytes([0]);
    expect((await FileGalleryFaceStore().read('card'))!.width, 2);
    await store.delete('card');
    expect(await FileGalleryFaceStore().read('card'), isNull);
  });

  test(
    'concurrent card face reads and replacements keep image and crop together',
    () async {
      await FileGalleryFaceStore().write('card', _snapshot(1));
      final requests = <Future<void>>[];
      for (var i = 2; i <= 8; i++) {
        requests.add(FileGalleryFaceStore().write('card', _snapshot(i)));
        requests.add(
          FileGalleryFaceStore().read('card').then((face) {
            expect(face, isNotNull);
            expect(face!.width, face.image!.single.toDouble());
            expect(face.detail.scale, face.width);
          }),
        );
      }
      await Future.wait(requests);
      expect((await FileGalleryFaceStore().read('card'))!.image!.single, 8);
    },
  );
}
