import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:sqlite3/sqlite3.dart';

typedef PackIdentity = ({int revision, String? sha256});

String packHash(List<int> bytes) => crypto.sha256.convert(bytes).toString();

Database openPackDatabase(File file) {
  final db = sqlite3.open(
    '${file.uri}?immutable=1',
    uri: true,
    mode: OpenMode.readOnly,
  );
  try {
    db.execute('PRAGMA trusted_schema=OFF');
    db.execute('PRAGMA query_only=ON');
    return db;
  } catch (_) {
    db.close();
    rethrow;
  }
}

bool packIntegrityOk(Database db) {
  final integrity = db.select('PRAGMA integrity_check');
  return integrity.length == 1 &&
      integrity.single.values.single == 'ok' &&
      db.select('PRAGMA foreign_key_check').isEmpty;
}

/// Bus and visual files have separate roots and schema validators. Their
/// activation protocol is identical: an active.json pointer and an immutable
/// payload named by its verified digest.
enum PackFiles {
  bus,
  visual;

  static final _digest = RegExp(r'^[a-f0-9]{64}$');

  bool validIdentity(int revision, String digest) =>
      revision > 0 &&
      revision <= 0x7fffffff &&
      (this != bus || digest.length == 64) &&
      _digest.hasMatch(digest);

  File _file(Directory dir, String name) => File.fromUri(dir.uri.resolve(name));
  File _pointer(Directory dir) => _file(dir, 'active.json');
  File payload(Directory dir, String digest) => _file(dir, '$digest.sqlite');

  // A malformed pointer must never reset the high-water mark.
  PackIdentity _parse(String text) {
    if (jsonDecode(text)
        case {'revision': final int revision, 'sha256': final String digest}
        when validIdentity(revision, digest)) {
      return (revision: revision, sha256: digest);
    }
    throw FormatException('Invalid active $name pack record');
  }

  PackIdentity identity(Directory dir) {
    final pointer = _pointer(dir);
    if (!pointer.existsSync()) return (revision: 0, sha256: null);
    if (this == bus && pointer.lengthSync() > 1024) {
      throw const FormatException('Invalid active bus pack record');
    }
    return _parse(pointer.readAsStringSync());
  }

  Future<PackIdentity> readIdentity(Directory dir) async {
    final pointer = _pointer(dir);
    if (!await pointer.exists()) return (revision: 0, sha256: null);
    if (this == bus && await pointer.length() > 1024) {
      throw const FormatException('Invalid active bus pack record');
    }
    return _parse(await pointer.readAsString());
  }

  /// Runs in the worker isolate. Keep validation and the final file check
  /// under the same lock. Only the bus check streams the existing payload.
  Future<T> install<T>(
    String path,
    int revision,
    String digest,
    Uint8List bytes, {
    required T Function(File) validate,
    required FutureOr<bool> Function(File) matches,
  }) async {
    if (packHash(bytes) != digest) {
      throw FormatException('Downloaded $name pack digest mismatch');
    }
    final dir = Directory(path)..createSync(recursive: true);
    final lock = _file(dir, 'install.lock').openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.blockingExclusive);
      final previous = identity(dir);
      if (revision < previous.revision ||
          (revision == previous.revision && digest != previous.sha256)) {
        throw StateError('Stale or conflicting $name pack revision');
      }
      final stage = dir.createTempSync('pending-');
      try {
        final candidate = _file(stage, '$name.sqlite');
        candidate.writeAsBytesSync(bytes, flush: true);
        final result = validate(candidate);
        final pointer = _pointer(stage);
        pointer.writeAsStringSync(
          jsonEncode({'revision': revision, 'sha256': digest}),
          flush: true,
        );
        // Avoid replacing a valid payload in use by a reader. Publish the
        // flushed payload before committing the pointer by atomic rename.
        final target = payload(dir, digest);
        final same = target.existsSync() ? matches(target) : false;
        if (!(same is Future<bool> ? await same : same)) {
          candidate.renameSync(target.path);
        }
        pointer.renameSync(_pointer(dir).path);
        _prune(dir, target, digest, previous.sha256);
        return result;
      } finally {
        try {
          stage.deleteSync(recursive: true);
        } on FileSystemException {
          // Best effort; abandoned staging is never active.
        }
      }
    } finally {
      lock.closeSync();
    }
  }

  // Keep one predecessor for readers which sampled the old pointer. Retain
  // each store's existing link and filename rules when collecting older files.
  void _prune(Directory dir, File target, String digest, String? previous) {
    try {
      for (final file
          in dir.listSync(followLinks: this == visual).whereType<File>()) {
        final filename = file.uri.pathSegments.last;
        if (!filename.endsWith('.sqlite')) continue;
        if (this == bus) {
          final prefix = filename.substring(
            0,
            filename.length - '.sqlite'.length,
          );
          if (prefix == digest ||
              prefix == previous ||
              prefix.length != 64 ||
              !_digest.hasMatch(prefix)) {
            continue;
          }
        } else if (file.path == target.path ||
            file.path == payload(dir, '$previous').path ||
            !_digest.hasMatch(filename.split('.').first)) {
          continue;
        }
        file.deleteSync();
      }
    } on FileSystemException {
      // In use; a later install may clean up.
    }
  }
}
