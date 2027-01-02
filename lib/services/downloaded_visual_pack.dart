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
typedef CachedVisualPackRevision = ({
  int revision,
  String? sha256,
  bool available,
});
typedef _VisualSource = ({Directory directory, VisualPackIdentity identity});

const _files = PackFiles.visual;

final _cache = DownloadedVisualPackCache(getApplicationSupportDirectory);

ValueListenable<int> get downloadedVisualChanges => _cache.changes;

/// Watching a verified snapshot does not start a disk read.
ValueListenable<DownloadedVisualPack?> get downloadedVisualSnapshot =>
    _cache.snapshot;
Future<DownloadedVisualPack?> loadDownloadedVisualPack() => _cache.load();

/// Only V2's identity can serve as the high-water mark for online updates.
Future<VisualPackIdentity> activeDownloadedVisualIdentity() =>
    _cache.updateIdentity();
Future<CachedVisualPackRevision> cachedDownloadedVisualUpdateRevision() =>
    _cache.cachedUpdateRevision();

/// Availability for presentation can come from either installed version.
Future<CachedVisualPackRevision> cachedDownloadedVisualRevision({
  bool verifyFile = true,
}) => _cache.cachedRevision(verifyFile: verifyFile);

/// Call only after authenticating the manifest and checking the download.
Future<void> installDownloadedVisualPack({
  int schemaVersion = 1,
  required int revision,
  required String sha256,
  required Uint8List sqliteBytes,
}) => _cache.install(
  schemaVersion: schemaVersion,
  revision: revision,
  sha256: sha256,
  sqliteBytes: sqliteBytes,
);

/// Keep each wire generation's cache and rollback floor independent. A new
/// client reads its predecessor's cache, but never fetches V1 over the network.
class DownloadedVisualPackCache {
  DownloadedVisualPackCache(this._directory) {
    DownloadedVisualPackStore store(int version) => DownloadedVisualPackStore(
      () async => Directory.fromUri(
        (await _directory()).uri.resolve('visual-packs-v$version/'),
      ),
      schemaVersion: version,
    ).._loaded.addListener(_publish);
    _v1 = store(1);
    _v2 = store(2);
  }

  late final DownloadedVisualPackStore _v1;
  late final DownloadedVisualPackStore _v2;
  final Future<Directory> Function() _directory;
  Future<DownloadedVisualPack?>? _loading;
  final _snapshot = ValueNotifier<DownloadedVisualPack?>(null);
  final _changes = _VisualChanges();

  ValueListenable<int> get changes => _changes;
  ValueListenable<DownloadedVisualPack?> get snapshot => _snapshot;

  void _publish() {
    final pack = _v2._loaded.value ?? _v1._loaded.value;
    if (identical(pack, _snapshot.value)) return;
    _snapshot.value = pack;
    _changes.publish(pack?.revision ?? 0);
  }

  Future<DownloadedVisualPack?> load() async {
    if (_snapshot.value case final pack?) return pack;
    final loading = _loading;
    if (loading != null) return loading;
    return _loading = _load().whenComplete(() {
      _loading = null;
    });
  }

  Future<DownloadedVisualPack?> _load() async {
    // The legacy and current streams share a storage root. Resolve it once
    // per cold load, but keep retry and installation lookups independent.
    Future<Directory>? root;
    Future<Directory> subdirectory(int version) async => Directory.fromUri(
      (await (root ??= Future.sync(
        _directory,
      ))).uri.resolve('visual-packs-v$version/'),
    );
    if (await _v2._load(() => subdirectory(2)) == null) {
      await _v1._load(() => subdirectory(1));
    }
    return _snapshot.value;
  }

  Future<VisualPackIdentity> updateIdentity() => _v2.identity();
  Future<CachedVisualPackRevision> cachedUpdateRevision() =>
      _v2.cachedRevision();

  Future<CachedVisualPackRevision> cachedRevision({
    bool verifyFile = true,
  }) async {
    // A loaded in-memory snapshot survives transient disk errors or damaged
    // download files. The report reflects what the app can actually display.
    final pack = _snapshot.value;
    if (!verifyFile && pack != null) {
      return (revision: pack.revision, sha256: pack._sha256, available: true);
    }
    final v2 = await _v2
        .cachedRevision(verifyFile: verifyFile)
        .onError<Exception>(
          (_, _) => (revision: 0, sha256: null, available: false),
        );
    if (v2.available) return v2;
    final v1 = await _v1.cachedRevision(verifyFile: verifyFile);
    return v1.available || v2.revision == 0 ? v1 : v2;
  }

  Future<void> install({
    required int schemaVersion,
    required int revision,
    required String sha256,
    required Uint8List sqliteBytes,
  }) => switch (schemaVersion) {
    1 => _v1.install(
      revision: revision,
      sha256: sha256,
      sqliteBytes: sqliteBytes,
    ),
    2 => _v2.install(
      revision: revision,
      sha256: sha256,
      sqliteBytes: sqliteBytes,
    ),
    _ => Future.error(const FormatException('Unsupported visual schema')),
  };
}

// A V1 and V2 revision may have the same number but represent different packs.
class _VisualChanges extends ChangeNotifier implements ValueListenable<int> {
  @override
  int get value => _value;
  int _value = 0;

  void publish(int revision) {
    _value = revision;
    notifyListeners();
  }
}

class DownloadedVisualPackStore {
  DownloadedVisualPackStore(this._directory, {this.schemaVersion = 1});

  final Future<Directory> Function() _directory;
  final int schemaVersion;
  final _changes = ValueNotifier<int>(0);
  final _loaded = ValueNotifier<DownloadedVisualPack?>(null);
  Future<DownloadedVisualPack?>? _snapshot;
  Future<_VisualSource>? _loadingSource;
  Future<CachedVisualPackRevision>? _verification;
  bool _notifyOnRecovery = false;
  Future<void> _pending = Future.value();

  ValueListenable<int> get changes => _changes;

  Future<VisualPackIdentity> identity() async =>
      _files.readIdentity(await _directory());

  Future<CachedVisualPackRevision> cachedRevision({bool verifyFile = true}) {
    if (!verifyFile) return _cachedRevision(verifyFile: false);
    final checking = _verification;
    if (checking != null) return checking;
    late final Future<CachedVisualPackRevision> pending;
    pending = _cachedRevision(verifyFile: true).whenComplete(() {
      if (identical(_verification, pending)) _verification = null;
    });
    return _verification = pending;
  }

  Future<CachedVisualPackRevision> _cachedRevision({
    required bool verifyFile,
  }) async {
    final pack = _loaded.value;
    if (pack == null) {
      // A miss is cached for rendering, never for the next update or offline
      // check. Re-read a restored payload once and share it with badges.
      if (_loadingSource == null) _snapshot = null;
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
    if (!verifyFile) {
      return (revision: pack.revision, sha256: pack._sha256, available: true);
    }
    final (:directory, :identity) = await _source();
    final digest = identity.sha256;
    // A usable in-memory copy does not guarantee the next launch can load it.
    // Keep the accepted identity even when the file needs same-revision repair.
    final available =
        digest != null &&
        pack.revision == identity.revision &&
        pack._sha256 == digest &&
        await _verifyCachedFile(directory, digest);
    return (revision: identity.revision, sha256: digest, available: available);
  }

  Future<_VisualSource> _source([Future<Directory> Function()? resolve]) async {
    final directory = await (resolve ?? _directory)();
    return (
      directory: directory,
      identity: await _files.readIdentity(directory),
    );
  }

  Future<DownloadedVisualPack?> load() => _load();

  Future<DownloadedVisualPack?> _load([Future<Directory> Function()? resolve]) {
    final cached = _snapshot;
    if (cached != null) return cached;
    final source = _loadingSource = _source(resolve);
    late final Future<DownloadedVisualPack?> pending;
    pending = _read(source).then<DownloadedVisualPack?>(
      (pack) {
        if (!identical(_snapshot, pending)) return pack;
        _loadingSource = null;
        _loaded.value = pack;
        if (pack != null && _notifyOnRecovery) _changes.value = pack.revision;
        _notifyOnRecovery = pack == null;
        return pack;
      },
      onError: (Object error) {
        if (identical(_snapshot, pending)) {
          _loadingSource = null;
          _notifyOnRecovery = true;
          // Badges can retry a transient I/O error without waiting for an
          // update check. Keep a stable miss cached between renders.
          if (error is PlatformException ||
              error is MissingPlatformDirectoryException ||
              error is FileSystemException && error is! PathNotFoundException) {
            _snapshot = null;
          }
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
    return _readInIsolate(directory.path, identity, schemaVersion);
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
      final snapshot = await _installInIsolate(
        path,
        revision,
        sha256,
        bytes,
        schemaVersion,
      );
      _notifyOnRecovery = false;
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
  int schemaVersion,
) => Isolate.run(() => _readActive(path, identity, schemaVersion));

Future<DownloadedVisualPack> _installInIsolate(
  String path,
  int revision,
  String digest,
  Uint8List bytes,
  int schemaVersion,
) => Isolate.run(
  () => _files.install<DownloadedVisualPack>(
    path,
    revision,
    digest,
    bytes,
    validate: (file) => _readPack(file, revision, digest, schemaVersion),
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

DownloadedVisualPack? _readActive(
  String path,
  VisualPackIdentity identity,
  int schemaVersion,
) {
  final dir = Directory(path);
  final digest = identity.sha256;
  if (digest == null) return null;
  final file = _files.payload(dir, digest);
  if (!_matchesDigest(file, digest)) {
    throw const FormatException('Active visual pack digest mismatch');
  }
  return _readPack(file, identity.revision, digest, schemaVersion);
}

/// A single immutable revision: no SQLite connection survives activation or load.
class DownloadedVisualPack {
  DownloadedVisualPack._(
    this.revision,
    this.schemaVersion,
    this._sha256,
    this._metadata,
    this._lineSvgs,
    this._systemSvgs,
    this._palette,
    this._operatorCities,
    this._operatorLines,
    this._operatorAliases,
  );

  final int revision;
  final int schemaVersion;
  final String _sha256;
  final Map<String, dynamic> _metadata;
  final Map<String, Uint8List> _lineSvgs;
  final Map<String, Uint8List> _systemSvgs;
  final Map<(String, String), VisualPaletteOverride> _palette;
  final Map<String, VisualOperatorIcon> _operatorCities;
  final Map<(String, String), VisualOperatorIcon> _operatorLines;
  final Map<(String, String, String), VisualOperatorIcon> _operatorAliases;

  Map<String, dynamic> get lineCities =>
      _metadata['cities'] as Map<String, dynamic>;
  Map<String, dynamic> get fallbackPalette =>
      _metadata['palette'] as Map<String, dynamic>;
  Uint8List? lineSvg(String path) => _lineSvgs[path];
  Uint8List? systemSvg(String city) => _systemSvgs[city];

  /// Edits are not a full identity catalog. Use only independently resolved IDs.
  VisualPaletteOverride? paletteOverride(String cityId, String lineId) =>
      _palette[(cityId, lineId)];

  /// Translate a confirmed protocol city code without guessing by city name.
  String? operatorVisualCityCode(String cityCode, String protocol) {
    if (!_cityCode.hasMatch(cityCode)) return null;
    final code = switch (protocol.toUpperCase()) {
      'TU' => cityCode,
      'CU' => (fallbackPalette['cuToTu'] as Map<String, dynamic>)[cityCode],
      _ => null,
    };
    return code is String && _cityCode.hasMatch(code) ? code : null;
  }

  /// Resolve a confirmed source line in its own protocol, without a fallback.
  VisualOperatorIcon? operatorLineIcon(
    String cityCode,
    String lineCode,
    String protocol,
  ) => _operatorAliases[(cityCode, protocol.toUpperCase(), lineCode)];

  /// Only use confirmed endpoint codes. With a protocol, resolve the exact
  /// source line using its declared alias; without one, [lineCode] must be an
  /// independently known canonical line key. An unknown line uses the city.
  VisualOperatorIcon? operatorIcon(
    String cityCode, [
    String? lineCode,
    String? protocol,
  ]) {
    final icon = lineCode == null
        ? null
        : protocol == null
        ? _operatorLines[(cityCode, lineCode)]
        : operatorLineIcon(cityCode, lineCode, protocol);
    return icon ?? _operatorCities[cityCode];
  }
}

class VisualOperatorIcon {
  const VisualOperatorIcon._(this.operatorId, this.operatorName, this.svg);

  final String operatorId;
  final String operatorName;
  final Uint8List svg;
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
