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

/// Keep the image out of app_settings.txt, card snapshots and archive exports.
/// Publish the replacement only after a complete, flushed write.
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

  static Future<void> replace(GalleryBackground? background) async {
    final file = await _file();
    final staging = File('${file.path}.tmp');
    if (background == null) {
      if (await staging.exists()) await staging.delete();
      if (await file.exists()) await file.delete();
      return;
    }
    try {
      await staging.writeAsBytes(background.bytes, flush: true);
      await staging.rename(file.path);
    } on FileSystemException {
      if (await staging.exists()) await staging.delete();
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
  bool _imageChanged = false;
  bool _preview = false;
  bool _disposed = false;
  bool loading = false;
  bool writeFailed = false;
  String? _readError;
  String? get error => writeFailed ? '外观设置未保存，当前选择仅在本次会话生效。' : _readError;
  int _revision = 0;
  Future<void> _writes = Future.value();

  Future<void> load() async {
    if (_disposed || loading || _store == null) return;
    final revision = _revision;
    loading = true;
    notifyListeners();
    bool active() => !_disposed && revision == _revision;
    try {
      final saved = await _store.read(SettingsKeys.galleryAppearance);
      if (!active() || saved == null) return;
      final data = jsonDecode(saved) as Map<String, dynamic>;
      final level = data['transparency'];
      _transparency = level is int ? level.clamp(0, 100) : 65;
      _material =
          GalleryMaterial.values.asNameMap()[data['material']] ??
          GalleryMaterial.none;
      _hasImage = data['image'] == true;
      _readError = null;
      if (_hasImage) {
        try {
          final image = await _BackgroundFile.read();
          if (active()) _background = image;
        } catch (_) {
          if (active()) _readError = '无法恢复背景图，请重新选择或移除。';
        }
      }
    } catch (_) {
      if (active()) _readError = '无法读取外观设置，当前使用默认外观。';
    } finally {
      if (!_disposed) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> setMaterial(GalleryMaterial material) {
    if (_disposed || _material == material) return _writes;
    _material = material;
    return save();
  }

  Future<void> setBackground(GalleryBackground? image) {
    if (_disposed) return _writes;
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
    _transparency = value.clamp(0, 100);
    _preview = true;
    notifyListeners();
  }

  Future<void> setTransparency(int value) {
    if (_disposed) return _writes;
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
      final image = _background;
      final settings = jsonEncode({
        'material': _material.name,
        'transparency': _transparency,
        'image': _hasImage,
      });
      try {
        if (_imageChanged) {
          await _BackgroundFile.replace(image);
          if (identical(image, _background)) _imageChanged = false;
        }
        await _store.write(SettingsKeys.galleryAppearance, settings);
      } catch (_) {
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
