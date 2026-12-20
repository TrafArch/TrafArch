import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Disposable read-only copies installed from validated reference packages.
abstract final class ReferenceCache {
  static const packagesDirectory = 'trafarch_reference';
  static const suicaDirectory = 'trafarch_suica_reference';
  static final _packageName = RegExp(r'^(tu|cu)-[0-9a-f]{64}\.sqlite$');
  static final _suicaName = RegExp(r'^[0-9a-f]{64}\.db$');
  static final _readers = <Uri, int>{};

  static void _retain(String path) {
    final key = File(path).absolute.uri;
    _readers.update(key, (count) => count + 1, ifAbsent: () => 1);
  }

  /// Reserve the path before the first installation I/O. On success its
  /// SQLite owner releases it on close, including retired knowledge bases.
  static Future<T> open<T>(File file, Future<T> Function() open) async {
    _retain(file.path);
    try {
      return await open();
    } catch (_) {
      release(file.path);
      rethrow;
    }
  }

  /// Hold paths in the owning isolate while a background index opens them.
  static Future<T> withReaders<T>(
    Iterable<String> paths,
    Future<T> Function() read,
  ) async {
    final borrowed = paths.toSet();
    for (final path in borrowed) {
      _retain(path);
    }
    try {
      return await read();
    } finally {
      for (final path in borrowed) {
        release(path);
      }
    }
  }

  static void release(String path) {
    final key = File(path).absolute.uri;
    final count = _readers[key]!;
    if (count == 1) {
      _readers.remove(key);
    } else {
      _readers[key] = count - 1;
    }
  }

  /// An active download can have a different hash from its bundled fallback.
  static Future<void> prune(
    Map<String, String> currentHashes, {
    AssetBundle? bundledFallback,
  }) async {
    final keep = <String>{
      for (final protocol in ['TU', 'CU'])
        if (currentHashes[protocol] case final hash?)
          '${protocol.toLowerCase()}-$hash.sqlite',
    };
    if (bundledFallback != null) {
      try {
        final manifest = jsonDecode(
          await bundledFallback.loadString(
            'assets/data/reference_manifest.json',
          ),
        ) as Map;
        for (final protocol in ['TU', 'CU']) {
          final hash = manifest['packages'][protocol]?['sha256'];
          if (hash == null) continue;
          final name = '${protocol.toLowerCase()}-$hash.sqlite';
          if (!_packageName.hasMatch(name)) return;
          keep.add(name);
        }
      } on FlutterError {
        // Online-only installations have no bundled station manifest.
      }
    }
    final root = await getApplicationSupportDirectory();
    await _pruneDirectory(
      Directory('${root.path}/$packagesDirectory'),
      _packageName,
      keep,
    );
    await _pruneDirectory(
      Directory('${root.path}/$suicaDirectory'),
      _suicaName,
      {if (currentHashes['SUICA'] case final hash?) '$hash.db'},
    );
  }

  static Future<void> _pruneDirectory(
    Directory directory,
    RegExp ownedName,
    Set<String> keep,
  ) async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      if (!ownedName.hasMatch(name) ||
          keep.contains(name) ||
          _readers.containsKey(entry.absolute.uri)) {
        continue;
      }
      try {
        // Keep the last reader check and unlink in the same isolate turn.
        entry.deleteSync();
      } on FileSystemException {
        // A busy file can be retried at the next cold start.
      }
    }
  }
}
