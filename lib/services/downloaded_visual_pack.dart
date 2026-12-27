import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

part 'visual_pack_schema.dart';

typedef VisualPackIdentity = ({int revision, String? sha256});

final _store = DownloadedVisualPackStore(() async {
  final root = await getApplicationSupportDirectory();
  return Directory.fromUri(root.uri.resolve('visual-packs-v1/'));
});

ValueListenable<int> get downloadedVisualChanges => _store.changes;
Future<DownloadedVisualPack?> loadDownloadedVisualPack() => _store.load();
Future<VisualPackIdentity> activeDownloadedVisualIdentity() =>
    _store.identity();
Future<int> activeDownloadedVisualRevision() async =>
    (await activeDownloadedVisualIdentity()).revision;
Future<({int revision, String? sha256, bool available})>
cachedDownloadedVisualRevision({bool verifyFile = true}) =>
    _store.cachedRevision(verifyFile: verifyFile);

/// Call only after authenticating the manifest and checking the download.
Future<void> installDownloadedVisualPack({
  required int revision,
  required String sha256,
  required Uint8List sqliteBytes,
}) => _store.install(
  revision: revision,
  sha256: sha256,
  sqliteBytes: sqliteBytes,
);

class DownloadedVisualPackStore {
  DownloadedVisualPackStore(this._directory);

  final Future<Directory> Function() _directory;
  final _changes = ValueNotifier<int>(0);
  Future<DownloadedVisualPack?>? _snapshot;
  bool _retryAfterIo = false;
  Future<void> _pending = Future.value();

  ValueListenable<int> get changes => _changes;

  Future<VisualPackIdentity> identity() async => _identity(await _directory());

  Future<({int revision, String? sha256, bool available})> cachedRevision({
    bool verifyFile = true,
  }) async {
    // The immutable snapshot needs no file access to render its icons.
    if (!verifyFile) {
      final loaded = await _snapshot;
      if (loaded != null) {
        return (
          revision: loaded.revision,
          sha256: loaded._sha256,
          available: true,
        );
      }
    }
    final directory = await _directory();
    final identity = _identity(directory);
    final digest = identity.sha256;
    // A usable in-memory copy does not guarantee the next launch can load it.
    // Keep the accepted identity even when the file needs same-revision repair.
    final available =
        digest != null &&
        (await load())?.revision == identity.revision &&
        (!verifyFile || await _verifyCachedFile(directory, digest));
    return (revision: identity.revision, sha256: digest, available: available);
  }

  Future<DownloadedVisualPack?> load() {
    final cached = _snapshot;
    if (cached != null) return cached;
    late final Future<DownloadedVisualPack?> pending;
    pending = _read().then<DownloadedVisualPack?>(
      (pack) {
        if (_retryAfterIo && identical(_snapshot, pending)) {
          _retryAfterIo = false;
          if (pack != null) _changes.value = pack.revision;
        }
        return pack;
      },
      onError: (Object error) {
        // A temporary I/O failure must not pin the fallback for this session.
        // Never evict an intervening install or keep reopening malformed data.
        if (identical(_snapshot, pending) &&
            (error is PlatformException ||
                error is MissingPlatformDirectoryException ||
                error is FileSystemException &&
                    error is! PathNotFoundException)) {
          _snapshot = null;
          _retryAfterIo = true;
        }
        if (error is! MissingPluginException) {
          debugPrint('Unable to load downloaded visuals: $error');
        }
        return null;
      },
    );
    return _snapshot = pending;
  }

  Future<DownloadedVisualPack?> _read() async =>
      _readInIsolate((await _directory()).path);

  Future<void> install({
    required int revision,
    required String sha256,
    required Uint8List sqliteBytes,
  }) {
    if (revision <= 0 ||
        revision > 0x7fffffff ||
        !_digest.hasMatch(sha256) ||
        sqliteBytes.isEmpty ||
        sqliteBytes.length > _maxSqliteBytes) {
      return Future.error(
        const FormatException('Invalid visual pack identity or size'),
      );
    }
    final bytes = Uint8List.fromList(sqliteBytes);
    final update = _pending.then((_) async {
      final path = (await _directory()).path;
      final snapshot = await _installInIsolate(path, revision, sha256, bytes);
      _retryAfterIo = false;
      _snapshot = Future.value(snapshot);
      _changes.value = revision;
    });
    _pending = update.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return update;
  }
}

Future<DownloadedVisualPack?> _readInIsolate(String path) =>
    Isolate.run(() => _readActive(path));

Future<DownloadedVisualPack> _installInIsolate(
  String path,
  int revision,
  String digest,
  Uint8List bytes,
) => Isolate.run(() => _install(path, revision, digest, bytes));

const _maxSqliteBytes = 32 * 1024 * 1024;
final _digest = RegExp(r'^[a-f0-9]{64}$');

File _file(Directory dir, String name) => File.fromUri(dir.uri.resolve(name));
File _pointer(Directory dir) => _file(dir, 'active.json');
File _packFile(Directory dir, String digest) => _file(dir, '$digest.sqlite');

VisualPackIdentity _identity(Directory dir) {
  final pointer = _pointer(dir);
  if (!pointer.existsSync()) return (revision: 0, sha256: null);
  final value = jsonDecode(pointer.readAsStringSync());
  if (value case {'revision': final int revision, 'sha256': final String sha}
      when revision > 0 && revision <= 0x7fffffff && _digest.hasMatch(sha)) {
    return (revision: revision, sha256: sha);
  }
  // A malformed pointer is not equivalent to a first install.
  throw const FormatException('Invalid active visual pack record');
}

String _hash(Uint8List bytes) => crypto.sha256.convert(bytes).toString();

bool _matchesDigest(File file, String digest) =>
    file.lengthSync() <= _maxSqliteBytes &&
    _hash(file.readAsBytesSync()) == digest;

Future<bool> _verifyCachedFile(Directory dir, String digest) => Isolate.run(() {
  try {
    return _matchesDigest(_packFile(dir, digest), digest);
  } on FileSystemException {
    return false;
  }
});

DownloadedVisualPack? _readActive(String path) {
  final dir = Directory(path);
  final identity = _identity(dir);
  final digest = identity.sha256;
  if (digest == null) return null;
  final file = _packFile(dir, digest);
  if (!_matchesDigest(file, digest)) {
    throw const FormatException('Active visual pack digest mismatch');
  }
  return _readPack(file, identity.revision, digest);
}

DownloadedVisualPack _install(
  String path,
  int revision,
  String digest,
  Uint8List bytes,
) {
  if (_hash(bytes) != digest) {
    throw const FormatException('Downloaded visual pack digest mismatch');
  }
  final dir = Directory(path)..createSync(recursive: true);
  final lock = _file(dir, 'install.lock').openSync(mode: FileMode.append);
  try {
    lock.lockSync(FileLock.blockingExclusive);
    final previous = _identity(dir);
    if (revision < previous.revision ||
        (revision == previous.revision && digest != previous.sha256)) {
      throw StateError('Stale or conflicting visual pack revision');
    }
    final stage = dir.createTempSync('pending-');
    try {
      final pending = _file(stage, 'visual.sqlite');
      pending.writeAsBytesSync(bytes, flush: true);
      final snapshot = _readPack(pending, revision, digest);
      final pointer = _file(stage, 'active.json');
      pointer.writeAsStringSync(
        jsonEncode({'revision': revision, 'sha256': digest}),
        flush: true,
      );
      // The payload is durable before the commit point. Same-filesystem rename
      // replaces the pointer atomically; an interrupted staging is never active.
      final target = _packFile(dir, digest);
      // If the content is already present, avoid replacing a file in use by a reader.
      if (!target.existsSync() ||
          target.lengthSync() != bytes.length ||
          _hash(target.readAsBytesSync()) != digest) {
        pending.renameSync(target.path);
      }
      pointer.renameSync(_pointer(dir).path);
      // Keep one predecessor for readers which sampled the old pointer just
      // before it changed. Cleanup is best-effort, never part of activation.
      try {
        for (final entity in dir.listSync()) {
          if (entity is! File ||
              entity.path == target.path ||
              entity.path == _packFile(dir, '${previous.sha256}').path) {
            continue;
          }
          final name = entity.uri.pathSegments.last;
          if (name.endsWith('.sqlite') &&
              _digest.hasMatch(name.split('.').first)) {
            entity.deleteSync();
          }
        }
      } on FileSystemException {
        // In use; a later install may clean up.
      }
      return snapshot;
    } finally {
      try {
        stage.deleteSync(recursive: true);
      } on FileSystemException {
        /* best effort */
      }
    }
  } finally {
    lock.closeSync();
  }
}

/// A single immutable revision: no SQLite connection survives activation or load.
class DownloadedVisualPack {
  DownloadedVisualPack._(
    this.revision,
    this._sha256,
    this._metadata,
    this._lineSvgs,
    this._systemSvgs,
    this._palette,
  );

  final int revision;
  final String _sha256;
  final Map<String, dynamic> _metadata;
  final Map<String, Uint8List> _lineSvgs;
  final Map<String, Uint8List> _systemSvgs;
  final Map<(String, String), VisualPaletteOverride> _palette;

  Map<String, dynamic> get lineCities =>
      _metadata['cities'] as Map<String, dynamic>;
  Map<String, dynamic> get fallbackPalette =>
      _metadata['palette'] as Map<String, dynamic>;
  Iterable<String> get linePaths => _lineSvgs.keys;
  Uint8List? lineSvg(String path) => _lineSvgs[path];
  Uint8List? systemSvg(String city) => _systemSvgs[city];

  /// Edits are not a full identity catalog. Use only independently resolved IDs.
  VisualPaletteOverride? paletteOverride(String cityId, String lineId) =>
      _palette[(cityId, lineId)];
}

class VisualPaletteOverride {
  const VisualPaletteOverride._(this.mainColor, this.swatches);

  final String mainColor;
  final Map<
    ({String usage, String theme, String iconLabel, int ordinal}),
    String
  >
  swatches;
}
