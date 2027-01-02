import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../platform/storage/settings_store.dart'
    show SettingsKeys, SettingsStore;
import 'gallery_appearance.dart';
import 'gallery_data.dart';

/// App-private persistence for a card's image and both crop regions.
abstract interface class GalleryFaceStore {
  Future<GalleryFaceSnapshot?> read(String cardId);
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot);
  Future<void> delete(String cardId);
}

sealed class GalleryFaceBackup {
  const GalleryFaceBackup();
}

class _FaceFileBackup extends GalleryFaceBackup {
  const _FaceFileBackup(this.files);
  final Map<String, Uint8List> files;
}

@immutable
class GalleryFaceSnapshot extends GalleryFaceBackup {
  const GalleryFaceSnapshot({
    required Uint8List this.image,
    required this.width,
    required this.height,
    required this.detail,
    required this.list,
    this.preset,
  });

  const GalleryFaceSnapshot.preset(String this.preset)
    : image = null,
      width = 0,
      height = 0,
      detail = const GalleryFaceCrop(),
      list = const GalleryFaceCrop();

  final String? preset;
  final Uint8List? image;
  final double width;
  final double height;
  Size? get imageSize => image == null ? null : Size(width, height);
  final GalleryFaceCrop detail;
  final GalleryFaceCrop list;
}

/// Files live in the application documents directory and are associated with
/// a stable card id. Filenames never contain raw card identifiers.
class FileGalleryFaceStore implements GalleryFaceStore {
  // Share the application path for this store, including concurrent lookups.
  // A transient platform failure must not poison later reads or saves.
  Future<Directory>? _location;

  Future<Directory> _directory() => _location ??= _resolveDirectory();

  Future<Directory> _resolveDirectory() async {
    try {
      final root = await getApplicationDocumentsDirectory();
      return Directory('${root.path}${Platform.pathSeparator}gallery_faces');
    } catch (_) {
      _location = null;
      rethrow;
    }
  }

  Future<Directory> _writableDirectory() async {
    final dir = await _directory();
    return dir.create(recursive: true);
  }

  String _key(String id) =>
      base64Url.encode(utf8.encode(id)).replaceAll('=', '');
  String _path(Directory dir, String id, String extension) =>
      '${dir.path}${Platform.pathSeparator}${_key(id)}.$extension';

  /// List committed files once. No per-card file probes for a large wallet.
  Future<Set<String>> savedFaceIds() async {
    final dir = await _directory();
    final ids = <String>{};
    if (!await dir.exists()) return ids;
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      if (!name.endsWith('.face') && !name.endsWith('.json')) continue;
      final key = name.substring(0, name.lastIndexOf('.'));
      try {
        final id = utf8.decode(base64Url.decode(base64Url.normalize(key)));
        if (id.isNotEmpty && _key(id) == key) ids.add(id);
      } on FormatException {
        // A stray file must not prevent other faces from warming.
      }
    }
    return ids;
  }

  // The live projection can read while an edit or deletion is being saved.
  // Stores in this isolate share the staging path for a given card.
  static final _pending = <String, Future<void>>{};

  Future<T> _withCard<T>(String id, Future<T> Function() action) async {
    final previous = _pending[id];
    final done = Completer<void>();
    _pending[id] = done.future;
    try {
      await previous;
      return await action();
    } finally {
      if (identical(_pending[id], done.future)) _pending.remove(id);
      done.complete();
    }
  }

  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async =>
      await _read(cardId, forUndo: false) as GalleryFaceSnapshot?;

  // Rows mounted in the same frame can share a directory listing. Detach
  // the batch before I/O, so a later read never reuses a negative result.
  Future<Set<String>?>? _listing;
  int _readers = 0;

  Future<bool> _mayHaveFace(Directory dir, String id) async {
    _readers++;
    final names = await (_listing ??= _listForReaders(dir));
    if (names == null) return true;
    final key = _key(id);
    return names.contains('$key.face') ||
        names.contains('$key.json') ||
        names.contains('$key.img');
  }

  Future<Set<String>?> _listForReaders(Directory dir) async {
    await Future<void>.value();
    final readers = _readers;
    _listing = null;
    _readers = 0;
    if (readers == 1) return null;
    try {
      if (!await dir.exists()) return const {};
      final names = <String>{};
      // A full scan of a dense wallet can cost more than the three possible
      // file probes per card. A partial listing cannot rule out a saved face.
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is! File || names.length >= 3 * readers) return null;
        names.add(entry.uri.pathSegments.last);
      }
      return names;
    } on FileSystemException {
      // A known file may still be readable when listing the directory fails.
      return null;
    }
  }

  Future<Uint8List?> _readCommitted(File file) async {
    try {
      return await file.readAsBytes();
    } on PathNotFoundException {
      return null;
    }
  }

  Future<GalleryFaceBackup?> _read(String cardId, {required bool forUndo}) =>
      _withCard(cardId, () async {
        final dir = await _directory();
        if (!forUndo && !await _mayHaveFace(dir, cardId)) return null;
        final file = File(_path(dir, cardId, 'face'));
        late final String header;
        late final Uint8List bytes;
        final contents = await _readCommitted(file);
        if (contents != null) {
          if (forUndo) return _FaceFileBackup({'face': contents});
          final end = contents.indexOf(0x0a);
          if (end < 0) throw const FormatException('Invalid card face header');
          header = utf8.decode(Uint8List.sublistView(contents, 0, end));
          bytes = Uint8List.sublistView(contents, end + 1);
        } else {
          final metadata = File(_path(dir, cardId, 'json'));
          final image = File(_path(dir, cardId, 'img'));
          final [hasMetadata, hasImage] = await Future.wait([
            metadata.exists(),
            image.exists(),
          ]);
          if (forUndo && (hasMetadata || hasImage)) {
            // Undo depends on being able to copy the files, not on being able
            // to decode the metadata or render the selected picture.
            return _FaceFileBackup({
              if (hasImage) 'img': await image.readAsBytes(),
              if (hasMetadata) 'json': await metadata.readAsBytes(),
            });
          }
          if (hasMetadata != hasImage) {
            throw const FormatException('Incomplete legacy card face');
          }
          if (!hasImage) return null;
          header = await metadata.readAsString();
          bytes = await image.readAsBytes();
        }
        final data = jsonDecode(header) as Map<String, dynamic>;
        if (data['kind'] == 'preset') {
          return GalleryFaceSnapshot.preset(data['preset'] as String);
        }
        GalleryFaceCrop crop(String key) {
          final values = data[key] as Map<String, dynamic>;
          return GalleryFaceCrop(
            scale: (values['scale'] as num).toDouble(),
            offsetX: (values['x'] as num).toDouble(),
            offsetY: (values['y'] as num).toDouble(),
            rotation: (values['rotation'] as num).toDouble(),
          );
        }

        // Older .face files can append rendered PNGs after the source. Detach
        // the original so the image cache never retains those extra buffers.
        final rawLength = data['sourceLength'] as int? ?? bytes.length;
        if (rawLength <= 0 || rawLength > bytes.length) {
          throw const FormatException('Invalid card face source length');
        }
        return GalleryFaceSnapshot(
          image: rawLength == bytes.length
              ? bytes
              : bytes.sublist(0, rawLength),
          preset: data['preset'] as String?,
          width: (data['width'] as num).toDouble(),
          height: (data['height'] as num).toDouble(),
          detail: crop('detail'),
          list: crop('list'),
        );
      });

  @override
  Future<void> write(
    String cardId,
    GalleryFaceSnapshot snapshot,
  ) => _withCard(cardId, () async {
    final dir = await _writableDirectory();
    Map<String, double> encodedCrop(GalleryFaceCrop crop) => {
      'scale': crop.scale,
      'x': crop.offsetX,
      'y': crop.offsetY,
      'rotation': crop.rotation,
    };
    final bytes = snapshot.image;
    final header = jsonEncode(
      bytes == null
          ? {'kind': 'preset', 'preset': snapshot.preset}
          : {
              'preset': ?snapshot.preset,
              'width': snapshot.width,
              'height': snapshot.height,
              'detail': encodedCrop(snapshot.detail),
              'list': encodedCrop(snapshot.list),
            },
    );
    // A single rename publishes the UTF-8 metadata line and raw image together.
    // A partial staging file is ignored on restart and truncated by the next save.
    final file = File(_path(dir, cardId, 'face'));
    final staging = File('${file.path}.tmp');
    final output = await staging.open(mode: FileMode.write);
    try {
      await output.writeString('$header\n');
      if (bytes != null) await output.writeFrom(bytes);
      await output.flush();
    } finally {
      await output.close();
    }
    await staging.rename(file.path);
    try {
      await _remove(dir, cardId, const ['json', 'img', 'img.tmp']);
    } on FileSystemException {
      // The new snapshot is already committed. Deletion retries legacy cleanup.
    }
  });

  Future<bool> _restoreFiles(String id, _FaceFileBackup backup) => _withCard(
    id,
    () async {
      final dir = await _writableDirectory();
      final missing = Map.of(backup.files);
      // Check all siblings before publishing either half of a legacy face.
      for (final extension in ['face', 'img', 'json']) {
        final file = File(_path(dir, id, extension));
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type == FileSystemEntityType.notFound) continue;
        final expected = missing.remove(extension);
        if (type != FileSystemEntityType.file ||
            expected == null ||
            !listEquals(await file.readAsBytes(), expected)) {
          return false;
        }
      }
      if (missing.isEmpty) return true;
      final staging = File(_path(dir, id, 'img.tmp'));
      final restored = <File>[];
      try {
        for (final entry in missing.entries) {
          await staging.writeAsBytes(entry.value, flush: true);
          restored.add(await staging.rename(_path(dir, id, entry.key)));
        }
        return true;
      } on FileSystemException {
        for (final file in [staging, ...restored]) {
          try {
            if (await file.exists()) await file.delete();
          } on FileSystemException {
            // The failure is reported to the caller even if cleanup fails.
          }
        }
        rethrow;
      }
    },
  );

  Future<void> _remove(
    Directory dir,
    String id,
    List<String> extensions,
  ) async {
    for (final extension in extensions) {
      final file = File(_path(dir, id, extension));
      if (await file.exists()) await file.delete();
    }
  }

  @override
  Future<void> delete(String cardId) => _withCard(cardId, () async {
    final dir = await _directory();
    if (!await dir.exists()) return;
    // Remove legacy data first so clearing the committed face cannot revive it.
    await _remove(dir, cardId, const [
      'json',
      'img',
      'img.tmp',
      'face.tmp',
      'face',
    ]);
  });
}

enum GalleryGlanceType {
  cardCount,
  todaySpending,
  todayTrips,
  monthSpending,
  knowledge,
  recentCard,
}

@immutable
class GalleryGlanceConfig {
  GalleryGlanceConfig({
    required Iterable<GalleryGlanceType> types,
    required this.hideAmounts,
  }) : types = List.unmodifiable(types.toSet().take(limit));

  const GalleryGlanceConfig.defaults()
    : types = const [
        GalleryGlanceType.cardCount,
        GalleryGlanceType.todayTrips,
        GalleryGlanceType.todaySpending,
        GalleryGlanceType.recentCard,
      ],
      hideAmounts = true;

  static const limit = 4;
  final List<GalleryGlanceType> types;
  final bool hideAmounts;

  factory GalleryGlanceConfig.decode(String? text) {
    if (text == null) return const GalleryGlanceConfig.defaults();
    final data = jsonDecode(text);
    if (data is! Map || data['types'] is! List) {
      throw const FormatException('Invalid sidebar glance configuration');
    }
    final names = data['types'] as List;
    final byName = GalleryGlanceType.values.asNameMap();
    final types = [for (final name in names) ?byName[name]];
    return GalleryGlanceConfig(
      types: types.isEmpty && names.isNotEmpty
          ? const GalleryGlanceConfig.defaults().types
          : types,
      hideAmounts: data['hideAmounts'] != false,
    );
  }

  String encode() => jsonEncode({
    'types': types.map((type) => type.name).toList(),
    'hideAmounts': hideAmounts,
  });
}

class _FaceRead {
  _FaceRead(this.future);

  final Future<GalleryFaceSnapshot?> future;
  int waiters = 0;
}

/// The host supplies preference persistence; card-face persistence defaults to
/// app-private storage and can be replaced by an in-memory test store.
class GalleryPreferences extends ChangeNotifier {
  GalleryPreferences({
    this.readEnabled,
    this.writeEnabled,
    this.readGlance,
    this.writeGlance,
    SettingsStore? appearanceStore,
    GalleryFaceStore? faceStore,
  }) : appearance = GalleryAppearancePreferences(appearanceStore),
       faceStore = faceStore ?? FileGalleryFaceStore();

  factory GalleryPreferences.fromStore(SettingsStore store) =>
      GalleryPreferences(
        appearanceStore: store,
        readEnabled: () async =>
            await store.read(SettingsKeys.galleryPredictiveBackEnabled) !=
            'false',
        writeEnabled: (value) =>
            store.write(SettingsKeys.galleryPredictiveBackEnabled, '$value'),
        readGlance: () => store.read(SettingsKeys.gallerySidebarGlance),
        writeGlance: (value) =>
            store.write(SettingsKeys.gallerySidebarGlance, value),
      );

  final Future<bool> Function()? readEnabled;
  final Future<void> Function(bool)? writeEnabled;
  final Future<String?> Function()? readGlance;
  final Future<void> Function(String)? writeGlance;
  final GalleryAppearancePreferences appearance;
  GalleryGlanceConfig _glance = const GalleryGlanceConfig.defaults();
  GalleryGlanceConfig get glance => _glance;
  bool glanceLoading = false;
  String? glanceError;
  bool _glanceWriteFailed = false;
  int _glanceRevision = 0;
  Future<void> _glanceWrites = Future.value();
  final GalleryFaceStore faceStore;
  String? faceError;
  final _faceReads = <String, _FaceRead>{};
  // Mounted cards hold their own image. Keep recently used persisted images
  // within both bounds, independent of how far the user scrolls.
  static const _faceCacheBytes = 16 * 1024 * 1024;
  static const _faceCacheEntries = 64;
  final _cachedFaces = <String, GalleryFaceSnapshot?>{};
  int _cachedBytes = 0;
  final _faceRevisions = <String, int>{};
  int faceRevision(String id) => _faceRevisions[id] ?? 0;

  // One storage read per id, one application per projection. A caller joining
  // an in-flight restore needs the application future, not just the revision.
  final _faceRestores =
      Expando<({String id, int revision, Future<void> done})>();
  final _unpersisted = <String>{};
  final _faceWrites = <String, Future<bool>>{};
  bool enabled = true;
  bool loading = false;
  String? error;
  bool _readFailed = false;
  bool _disposed = false;
  int _revision = 0;
  Future<void>? _writes;

  bool get _backWriteFailed => error != null && !_readFailed;
  bool get hasUnsavedPreferences =>
      _backWriteFailed || _glanceWriteFailed || appearance.writeFailed;

  Future<void> retryUnsavedPreferences() => Future.wait([
    if (_backWriteFailed) setEnabled(enabled),
    if (_glanceWriteFailed) setGlance(_glance),
    if (appearance.writeFailed) appearance.save(),
  ]);

  Future<void> load() async {
    await Future.wait([_loadEnabled(), _loadGlance(), appearance.load()]);
  }

  /// Preferences can change again while an earlier write is in flight.
  Future<void> finishPreferenceWrites() async {
    while (true) {
      final back = _writes;
      final glance = _glanceWrites;
      final style = appearance.finishWrites();
      await Future.wait<void>([?back, glance, style]);
      if (identical(back, _writes) &&
          identical(glance, _glanceWrites) &&
          identical(style, appearance.finishWrites())) {
        return;
      }
    }
  }

  Future<void> _loadGlance() async {
    final read = readGlance;
    if (_disposed || glanceLoading || read == null) return;
    glanceLoading = true;
    final revision = _glanceRevision;
    notifyListeners();
    try {
      final saved = GalleryGlanceConfig.decode(await read());
      if (!_disposed && revision == _glanceRevision) {
        _glance = saved;
        glanceError = null;
      }
    } catch (_) {
      if (!_disposed && revision == _glanceRevision) {
        glanceError = '无法读取速览设置。';
      }
    } finally {
      if (!_disposed) {
        glanceLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> setGlance(GalleryGlanceConfig value) {
    if (_disposed) return Future.value();
    final revision = ++_glanceRevision;
    _glance = value;
    glanceError = null;
    _glanceWriteFailed = false;
    notifyListeners();
    return _glanceWrites = _glanceWrites.then((_) async {
      try {
        await writeGlance?.call(value.encode());
      } catch (_) {
        if (!_disposed && revision == _glanceRevision) {
          _glanceWriteFailed = true;
          glanceError = '速览设置未保存，当前选择仅在本次会话生效。';
          notifyListeners();
        }
      }
    });
  }

  Future<void> _loadEnabled() async {
    if (_disposed || loading || readEnabled == null) return;
    loading = true;
    final revision = _revision;
    notifyListeners();
    try {
      final value = await readEnabled!();
      if (!_disposed && revision == _revision) {
        enabled = value;
        error = null;
        _readFailed = false;
      }
    } catch (_) {
      if (!_disposed && revision == _revision) {
        error = '无法读取返回手势偏好，当前使用默认设置。';
        _readFailed = true;
      }
    } finally {
      if (!_disposed) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> setEnabled(bool value) {
    if (_disposed) return Future.value();
    enabled = value;
    final revision = ++_revision;
    _readFailed = false;
    error = null;
    notifyListeners();
    return _writes = (_writes ?? Future<void>.value()).then((_) async {
      try {
        await writeEnabled?.call(value);
        if (!_disposed && revision == _revision) error = null;
      } catch (_) {
        if (!_disposed && revision == _revision) {
          error = '返回手势偏好未保存，当前选择仅在本次会话生效。';
        }
      }
      if (!_disposed) notifyListeners();
    });
  }

  Future<void> restoreFaceImages(Iterable<GalleryCard> cards) async {
    for (final card in cards) {
      await restoreFaceImage(card);
    }
  }

  void _forgetCachedFace(String id) {
    _cachedBytes -= _cachedFaces.remove(id)?.image?.lengthInBytes ?? 0;
  }

  void _cacheFace(String id, GalleryFaceSnapshot? saved) {
    _forgetCachedFace(id);
    _cachedFaces[id] = saved;
    _cachedBytes += saved?.image?.lengthInBytes ?? 0;
    while (_cachedBytes > _faceCacheBytes ||
        _cachedFaces.length > _faceCacheEntries) {
      final oldest = _cachedFaces.keys.first;
      _forgetCachedFace(oldest);
      _faceReads.remove(oldest);
    }
  }

  /// A stopped warm-up must not retain a late image. A visible row can still
  /// join the same read, or retry a failed read without a startup error banner.
  Future<void> preloadFaceImage(
    GalleryCard card, {
    bool Function()? isCurrent,
  }) => _applyFaceImage(
    card,
    card.id,
    _faceRevisions[card.id] ?? 0,
    preload: true,
    isCurrent: isCurrent,
  );

  // A visible page shares attempts across rebuilds for the duration of one
  // visit. Explicit restores can retry immediately after a storage failure.
  Future<void> restoreFaceImage(
    GalleryCard card, {
    Expando<int>? attempts,
    String? sourceId,
  }) {
    if (_disposed) return Future.value();
    final id = sourceId ?? card.id;
    final revision = _faceRevisions[id] ?? 0;
    final restore = _faceRestores[card];
    if (restore != null && restore.id == id && restore.revision == revision) {
      return restore.done;
    }
    final replacingSource = restore != null && restore.id != id;
    if (attempts?[card] == revision ||
        revision == 0 && card.image != null && !replacingSource) {
      return Future.value();
    }
    attempts?[card] = revision;
    // A visible row is being built now. Apply cached bytes and both crops in
    // this frame, without dispatching a notification in the middle of build.
    if (attempts != null && _cachedFaces.containsKey(id)) {
      final saved = _cachedFaces[id];
      _cacheFace(id, saved);
      if (saved != null || card.image != null) _applySnapshot(card, saved);
      final done = Future<void>.value();
      _faceRestores[card] = (id: id, revision: revision, done: done);
      return done;
    }
    final done = _applyFaceImage(
      card,
      id,
      revision,
      replacingSource: replacingSource,
    );
    _faceRestores[card] = (id: id, revision: revision, done: done);
    return done;
  }

  void _applySnapshot(GalleryCard card, GalleryFaceSnapshot? saved) {
    card.image = saved?.image;
    card.imageSize = saved?.imageSize;
    if (saved?.preset case final preset?) card.face = preset;
    card.detailCrop = saved?.detail ?? const GalleryFaceCrop();
    card.listCrop = saved?.list ?? const GalleryFaceCrop();
  }

  Future<void> _applyFaceImage(
    GalleryCard card,
    String id,
    int revision, {
    bool replacingSource = false,
    bool preload = false,
    bool Function()? isCurrent,
  }) async {
    if (_disposed || isCurrent?.call() == false) return;
    final read = _faceReads[id] ??= _FaceRead(
      Future.sync(() => faceStore.read(id)),
    );
    read.waiters++;
    try {
      final saved = await read.future;
      if (_disposed ||
          revision != (_faceRevisions[id] ?? 0) ||
          isCurrent?.call() == false) {
        return;
      }
      if (identical(_faceReads[id], read) && !_unpersisted.contains(id)) {
        // Preload in display order. A large image further down the wallet
        // must not evict a row that will be visible above it.
        if (preload &&
            !_cachedFaces.containsKey(id) &&
            (_cachedBytes + (saved?.image?.lengthInBytes ?? 0) >
                    _faceCacheBytes ||
                _cachedFaces.length >= _faceCacheEntries)) {
          return;
        }
        _cacheFace(id, saved);
      }
      if (saved == null && card.image == null ||
          card.image != null && revision == 0 && !replacingSource) {
        return;
      }
      _applySnapshot(card, saved);
      if (preload) return;
      faceError = null;
    } catch (_) {
      if (_disposed || revision != (_faceRevisions[id] ?? 0)) return;
      if (identical(_faceReads[id], read)) _faceReads.remove(id);
      if (preload) return;
      _faceRestores[card] = null;
      // A later rebuild may retry. Repeated failures must not trigger another rebuild.
      if (faceError == '无法恢复已保存的卡面图片。') return;
      faceError = '无法恢复已保存的卡面图片。';
    } finally {
      // A cancelled or over-budget preload may share its read with a row.
      // Release only unclaimed results, never a cached face or a local edit.
      read.waiters--;
      if (preload &&
          read.waiters == 0 &&
          identical(_faceReads[id], read) &&
          !_cachedFaces.containsKey(id) &&
          !_unpersisted.contains(id)) {
        _faceReads.remove(id);
      }
    }
    notifyListeners();
  }

  Future<bool> saveFaceImage(GalleryCard card) {
    final bytes = card.image;
    final size = card.imageSize;
    final snapshot = bytes == null || size == null
        ? null
        : GalleryFaceSnapshot(
            image: bytes,
            preset: card.face,
            width: size.width,
            height: size.height,
            detail: card.detailCrop,
            list: card.listCrop,
          );
    final write = persistFaceSnapshot(card.id, snapshot);
    _faceRestores[card] = (
      id: card.id,
      revision: _faceRevisions[card.id]!,
      done: Future<void>.value(),
    );
    return write;
  }

  Future<GalleryFaceBackup?> snapshotForUndo(String cardId) async {
    // The live preview can retain an edit that failed to reach disk.
    await _faceWrites[cardId];
    final store = faceStore;
    return store is FileGalleryFaceStore
        ? store._read(cardId, forUndo: true)
        : store.read(cardId);
  }

  Future<bool> restoreFaceBackup(String id, GalleryFaceBackup backup) async {
    if (backup is GalleryFaceSnapshot) return persistFaceSnapshot(id, backup);
    final store = faceStore;
    if (store is! FileGalleryFaceStore || backup is! _FaceFileBackup) {
      return false;
    }
    await _faceWrites[id];
    try {
      final restored = await store._restoreFiles(id, backup);
      if (restored && !_disposed) {
        _faceRevisions[id] = (_faceRevisions[id] ?? 0) + 1;
        _faceReads.remove(id);
        _forgetCachedFace(id);
        notifyListeners();
      }
      return restored;
    } on FileSystemException {
      return false;
    }
  }

  Future<bool> clearFaceImage(String cardId) =>
      persistFaceSnapshot(cardId, null);

  Future<bool> persistFaceSnapshot(String id, GalleryFaceSnapshot? snapshot) {
    final revision = (_faceRevisions[id] ?? 0) + 1;
    _faceRevisions[id] = revision;
    _forgetCachedFace(id);
    _unpersisted.add(id);
    _faceReads[id] = _FaceRead(Future.value(snapshot));
    // Serialize writes for one card so a late replacement cannot undo a clear.
    return _faceWrites[id] = (_faceWrites[id] ?? Future.value(true)).then((
      _,
    ) async {
      try {
        if (snapshot == null) {
          await faceStore.delete(id);
        } else {
          await faceStore.write(id, snapshot);
        }
        if (!_disposed && _faceRevisions[id] == revision) {
          _unpersisted.remove(id);
          _cacheFace(id, snapshot);
          faceError = null;
        }
        return true;
      } catch (_) {
        // Keep the chosen bytes (or the clear) for this session on failure.
        if (!_disposed && _faceRevisions[id] == revision) {
          faceError = switch (snapshot) {
            null => '已更换卡面，但旧图片未能从本机清除。',
            GalleryFaceSnapshot(image: null) => '卡面样式未能保存到本机。',
            _ => '卡面图片未能保存到本机。',
          };
        }
        return false;
      } finally {
        if (_faceRevisions[id] == revision) {
          _faceWrites.remove(id);
          if (!_disposed) notifyListeners();
        }
      }
    });
  }

  Future<void> retry() => _readFailed ? _loadEnabled() : setEnabled(enabled);

  @override
  void dispose() {
    _disposed = true;
    appearance.dispose();
    _faceReads.clear();
    _cachedFaces.clear();
    super.dispose();
  }
}
