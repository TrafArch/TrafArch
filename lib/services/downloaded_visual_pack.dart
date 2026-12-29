import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'downloaded_pack_files.dart';

part 'visual_pack_schema.dart';

typedef VisualPackIdentity = ({int revision, String? sha256});
typedef _CachedRevision = ({int revision, String? sha256, bool available});
typedef _VisualSource = ({Directory directory, VisualPackIdentity identity});

const _files = PackFiles.visual;

final _store = DownloadedVisualPackStore(() async {
  final root = await getApplicationSupportDirectory();
  return Directory.fromUri(root.uri.resolve('visual-packs-v1/'));
});

ValueListenable<int> get downloadedVisualChanges => _store.changes;

/// Watching a verified snapshot does not start a disk read.
ValueListenable<DownloadedVisualPack?> get downloadedVisualSnapshot =>
    _store._loaded;
Future<DownloadedVisualPack?> loadDownloadedVisualPack() => _store.load();
Future<VisualPackIdentity> activeDownloadedVisualIdentity() =>
    _store.identity();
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
  final _loaded = ValueNotifier<DownloadedVisualPack?>(null);
  Future<DownloadedVisualPack?>? _snapshot;
  Future<_VisualSource>? _loadingSource;
  Future<_CachedRevision>? _verification;
  bool _retryAfterIo = false;
  Future<void> _pending = Future.value();

  ValueListenable<int> get changes => _changes;

  Future<VisualPackIdentity> identity() async =>
      _files.readIdentity(await _directory());

  Future<({int revision, String? sha256, bool available})> cachedRevision({
    bool verifyFile = true,
  }) {
    if (!verifyFile) return _cachedRevision(verifyFile: false);
    final checking = _verification;
    if (checking != null) return checking;
    late final Future<_CachedRevision> pending;
    pending = _cachedRevision(verifyFile: true).whenComplete(() {
      if (identical(_verification, pending)) _verification = null;
    });
    return _verification = pending;
  }

  Future<_CachedRevision> _cachedRevision({required bool verifyFile}) async {
    // A cold read already verifies the active file. Share it with badges
    // regardless of which request arrived first, including a missing pack.
    if (_snapshot == null || _loadingSource != null) {
      final request = load();
      final source = _loadingSource!;
      final VisualPackIdentity identity;
      try {
        identity = (await source).identity;
      } catch (_) {
        // Rendering can fall back, but an update must fail closed on a bad
        // pointer and must be able to check a repaired pointer next time.
        await request;
        if (identical(_snapshot, request)) _snapshot = null;
        rethrow;
      }
      return (
        revision: identity.revision,
        sha256: identity.sha256,
        available: await request != null,
      );
    }
    // The immutable snapshot needs no file access to render its icons.
    final pack = _loaded.value;
    if (!verifyFile && pack != null) {
      return (revision: pack.revision, sha256: pack._sha256, available: true);
    }
    final (:directory, :identity) = await _source();
    final digest = identity.sha256;
    // A usable in-memory copy does not guarantee the next launch can load it.
    // Keep the accepted identity even when the file needs same-revision repair.
    final available =
        digest != null &&
        pack?.revision == identity.revision &&
        pack?._sha256 == digest &&
        await _verifyCachedFile(directory, digest);
    return (revision: identity.revision, sha256: digest, available: available);
  }

  Future<_VisualSource> _source() async {
    final directory = await _directory();
    return (
      directory: directory,
      identity: await _files.readIdentity(directory),
    );
  }

  Future<DownloadedVisualPack?> load() {
    final cached = _snapshot;
    if (cached != null) return cached;
    final source = _loadingSource = _source();
    late final Future<DownloadedVisualPack?> pending;
    pending = _read(source).then<DownloadedVisualPack?>(
      (pack) {
        if (!identical(_snapshot, pending)) return pack;
        _loadingSource = null;
        _loaded.value = pack;
        if (_retryAfterIo) {
          _retryAfterIo = false;
          if (pack != null) _changes.value = pack.revision;
        }
        return pack;
      },
      onError: (Object error) {
        if (identical(_snapshot, pending)) _loadingSource = null;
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

  Future<DownloadedVisualPack?> _read(Future<_VisualSource> source) async {
    final (:directory, :identity) = await source;
    if (identity.sha256 == null) return null;
    return _readInIsolate(directory.path, identity);
  }

  Future<void> install({
    required int revision,
    required String sha256,
    required Uint8List sqliteBytes,
  }) {
    if (!_files.validIdentity(revision, sha256) ||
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
      _verification = null;
      _loadingSource = null;
      _snapshot = Future.value(snapshot);
      _loaded.value = snapshot;
      _changes.value = revision;
    });
    _pending = update.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return update;
  }
}

Future<DownloadedVisualPack?> _readInIsolate(
  String path,
  VisualPackIdentity identity,
) => Isolate.run(() => _readActive(path, identity));

Future<DownloadedVisualPack> _installInIsolate(
  String path,
  int revision,
  String digest,
  Uint8List bytes,
) => Isolate.run(
  () => _files.install<DownloadedVisualPack>(
    path,
    revision,
    digest,
    bytes,
    validate: (file) => _readPack(file, revision, digest),
    matches: (target) =>
        target.lengthSync() == bytes.length &&
        packHash(target.readAsBytesSync()) == digest,
  ),
);

const _maxSqliteBytes = 32 * 1024 * 1024;

bool _matchesDigest(File file, String digest) =>
    file.lengthSync() <= _maxSqliteBytes &&
    packHash(file.readAsBytesSync()) == digest;

Future<bool> _verifyCachedFile(Directory dir, String digest) => Isolate.run(() {
  try {
    return _matchesDigest(_files.payload(dir, digest), digest);
  } on FileSystemException {
    return false;
  }
});

DownloadedVisualPack? _readActive(String path, VisualPackIdentity identity) {
  final dir = Directory(path);
  final digest = identity.sha256;
  if (digest == null) return null;
  final file = _files.payload(dir, digest);
  if (!_matchesDigest(file, digest)) {
    throw const FormatException('Active visual pack digest mismatch');
  }
  return _readPack(file, identity.revision, digest);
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
