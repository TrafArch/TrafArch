import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../platform/storage/settings_store.dart';

enum GalleryMaterial {
  none('无'),
  mica('Mica'),
  micaAlt('Mica Alt'),
  acrylic('Acrylic');

  const GalleryMaterial(this.label);
  final String label;
}

@immutable
class GalleryBackground {
  const GalleryBackground._(this.bytes, this.tint);

  static const longestEdge = 1920;
  static const maxBytes = 20 * 1024 * 1024;
  final Uint8List bytes;
  final ui.Color tint;

  /// A single tiny sample colors Mica surfaces without blurring a list of
  /// moving cards. Only the normalized, metadata-free PNG reaches this cache.
  static Future<GalleryBackground> decode(Uint8List png) async {
    if (png.isEmpty || png.length > maxBytes) {
      throw const FormatException('Invalid background size');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(png);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        if (descriptor.width > longestEdge || descriptor.height > longestEdge) {
          throw const FormatException('Invalid background dimensions');
        }
        final codec = await descriptor.instantiateCodec(
          targetWidth: 1,
          targetHeight: 1,
        );
        try {
          final frame = await codec.getNextFrame();
          try {
            final pixel = await frame.image.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba,
            );
            if (pixel == null) {
              throw const FormatException('Invalid background');
            }
            final tint = ui.Color.fromARGB(
              pixel.getUint8(3),
              pixel.getUint8(0),
              pixel.getUint8(1),
              pixel.getUint8(2),
            );
            return GalleryBackground._(png, tint);
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }
}

class _AppearanceRollbackFailed implements Exception {
  const _AppearanceRollbackFailed();
}

/// Keep the image out of app_settings.txt, card snapshots and archive exports.
/// Stage the new bytes without moving or copying the last confirmed image.
abstract final class _BackgroundFile {
  static Future<File> _file() async {
    final root = await getApplicationSupportDirectory();
    return File.fromUri(root.uri.resolve('gallery_background.png'));
  }

  static Future<GalleryBackground> read() async {
    final file = await _file();
    if (await file.length() > GalleryBackground.maxBytes) {
      throw const FormatException('Invalid background size');
    }
    return GalleryBackground.decode(await file.readAsBytes());
  }

  static Future<void> _remove(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // Removing an already missing image repairs its saved flag.
    }
  }

  static Future<void> replace(
    GalleryBackground? background, {
    required SettingsStore store,
    required String settings,
    required String? previous,
  }) async {
    const key = SettingsKeys.galleryAppearance;
    final file = await _file();
    final staging = File('${file.path}.tmp');
    var settingsWritten = false;
    try {
      if (background != null) {
        await staging.writeAsBytes(background.bytes, flush: true);
      } else if (await staging.exists()) {
        await staging.delete();
      }
      await store.write(key, settings);
      settingsWritten = true;
      if (background == null) {
        await _remove(file);
      } else {
        await staging.rename(file.path);
      }
    } catch (_) {
      if (background != null) {
        try {
          await _remove(staging);
        } on FileSystemException {
          // An uncommitted staging file is never used for display or recovery.
        }
      }
      // The old image is intact. Restore only the short preference record.
      // An absent record and an empty map both use the default appearance.
      if (settingsWritten && previous != settings) {
        try {
          await store.write(key, previous ?? '{}');
        } catch (_) {
          throw const _AppearanceRollbackFailed();
        }
      }
      rethrow;
    }
  }
}

/// Independent from card-face notifications and from the Monet color source.
class GalleryAppearancePreferences extends ChangeNotifier {
  GalleryAppearancePreferences(this._store);

  final SettingsStore? _store;
  GalleryMaterial _material = GalleryMaterial.none;
  GalleryMaterial get material => _material;
  int _transparency = 65;
  int get transparency => _transparency;
  double get opacity => 1 - _transparency / 100;
  GalleryBackground? _background;
  GalleryBackground? get background => _background;
  bool _hasImage = false;
  bool get hasImage => _hasImage;
  bool _materialChanged = false;
  bool _transparencyChanged = false;
  bool _imageChanged = false;
  bool _preview = false;
  bool _disposed = false;
  bool loading = false;
  bool writeFailed = false;
  String? _readError;
  String? _savedSettings;
  bool _rollbackFailed = false;
  String? get error {
    if (!writeFailed) return _readError;
    return _rollbackFailed
        ? '外观设置未完全保存，重启后可能与当前选择不一致，请重试保存。'
        : '外观设置未保存，当前选择仅在本次会话生效。';
  }

  int _revision = 0;
  bool _settingsRead = false;
  Future<void>? _restoring;
  Future<void> _writes = Future.value();

  Future<void> load() {
    final store = _store;
    if (_disposed || store == null) return Future.value();
    if (_restoring case final pending?) return pending;
    // Join the startup settings batch immediately. Later reloads must read
    // after accepted writes, even if the store returns its old snapshot late.
    if (_revision == 0) return _restore(store);
    return _writes = _writes.then((_) => _restore(store));
  }

  Future<void> _restore(SettingsStore store) {
    loading = true;
    final restoring = _restoring = _read(store).whenComplete(() {
      _restoring = null;
      loading = false;
      if (!_disposed) notifyListeners();
    });
    if (!_disposed) notifyListeners();
    return restoring;
  }

  // These fields share a single settings record but are edited independently.
  // Only an explicit change to the same field supersedes its startup value.
  Future<void> _read(SettingsStore store) async {
    _settingsRead = false;
    try {
      final saved = await store.read(SettingsKeys.galleryAppearance);
      _settingsRead = true;
      _savedSettings = saved;
      _readError = null;
      if (saved == null) return;
      final data = jsonDecode(saved) as Map<String, dynamic>;
      if (!_transparencyChanged) {
        final level = data['transparency'];
        _transparency = level is int ? level.clamp(0, 100) : 65;
      }
      if (!_materialChanged) {
        _material =
            GalleryMaterial.values.asNameMap()[data['material']] ??
            GalleryMaterial.none;
      }
      if (_imageChanged) return;
      _hasImage = data['image'] == true;
      if (!_hasImage) {
        _background = null;
      } else if (!_disposed) {
        try {
          final image = await _BackgroundFile.read();
          if (!_disposed && !_imageChanged) _background = image;
        } catch (_) {
          if (!_disposed && !_imageChanged) {
            _readError = '无法恢复背景图，请重新选择或移除。';
          }
        }
      }
    } catch (_) {
      _readError = '无法读取外观设置，当前使用默认外观。';
    }
  }

  Future<void> setMaterial(GalleryMaterial material) {
    if (_disposed || (_material == material && !loading)) return _writes;
    _materialChanged = true;
    _material = material;
    return save();
  }

  Future<void> setBackground(GalleryBackground? image) {
    if (_disposed) return _writes;
    if (!loading &&
        _hasImage == (image != null) &&
        identical(_background, image)) {
      return writeFailed || _preview ? save() : _writes;
    }
    _background = image;
    _hasImage = image != null;
    _imageChanged = true;
    _readError = null;
    return save();
  }

  // Drag frames are visual only. Releasing the thumb or flushing settings
  // commits the latest percentage without re-encoding the image.
  void previewTransparency(int value) {
    if (_disposed) return;
    _transparencyChanged = true;
    _transparency = value.clamp(0, 100);
    _preview = true;
    notifyListeners();
  }

  Future<void> setTransparency(int value) {
    if (_disposed) return _writes;
    _transparencyChanged = true;
    _transparency = value.clamp(0, 100);
    return save();
  }

  Future<void> finishWrites() => _preview ? save() : _writes;

  Future<void> save() {
    if (_disposed) return _writes;
    _preview = false;
    writeFailed = false;
    if (!_hasImage) _readError = null;
    final revision = ++_revision;
    _writes = _writes.then((_) async {
      if (_store == null || revision != _revision) return;
      if (_restoring case final pending?) await pending;
      if (revision != _revision) return;
      // Retry a failed settings read before saving. Writing fallback values
      // without knowing the old record could silently disable a saved photo.
      if (!_settingsRead) {
        await _restore(_store);
        if (revision != _revision) return;
        if (!_settingsRead) {
          if (!_disposed) {
            writeFailed = true;
            notifyListeners();
          }
          return;
        }
      }
      final image = _background;
      final settings = jsonEncode({
        'material': _material.name,
        'transparency': _transparency,
        'image': _hasImage,
      });
      try {
        if (_imageChanged) {
          await _BackgroundFile.replace(
            image,
            store: _store,
            settings: settings,
            previous: _savedSettings,
          );
          if (identical(image, _background)) _imageChanged = false;
        } else {
          await _store.write(SettingsKeys.galleryAppearance, settings);
        }
        _savedSettings = settings;
        _rollbackFailed = false;
        if (revision == _revision) {
          _materialChanged = false;
          if (!_preview) _transparencyChanged = false;
        }
      } catch (error) {
        if (error is _AppearanceRollbackFailed) _rollbackFailed = true;
        if (!_disposed && revision == _revision) {
          writeFailed = true;
          notifyListeners();
        }
      }
    });
    notifyListeners();
    return _writes;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
