import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../platform/attestation/reference_gateway_client.dart';
import 'downloaded_pack_files.dart';

part 'bus_tu_pack_schema.dart';

typedef BusTuPackIdentity = ({int revision, String? sha256});
typedef OpenedBusTuPack = ({Database database, int revision, String sha256});
typedef _BusPackState = ({BusTuPackIdentity identity, String? file});

const _files = PackFiles.bus;

final _store = DownloadedBusTuStore(() async {
  final root = await getApplicationSupportDirectory();
  return Directory.fromUri(root.uri.resolve('bus-tu-packs-v1/'));
});

Future<BusTuPackIdentity> activeDownloadedBusTuIdentity() => _store.identity();
Future<({int revision, String? sha256, bool available})>
cachedDownloadedBusTuRevision() => _store.cachedRevision();

/// Opens the pack and returns the identity of the exact file being read.
/// The caller owns the returned database and must close it.
Future<OpenedBusTuPack?> openDownloadedBusTuWithIdentity() =>
    _store.openWithIdentity();

/// Call only after authenticating the manifest and checking the download.
Future<void> installDownloadedBusTu({
  required int revision,
  required String sha256,
  required Uint8List sqliteBytes,
}) => _store.install(
  revision: revision,
  sha256: sha256,
  sqliteBytes: sqliteBytes,
);

class DownloadedBusTuStore {
  DownloadedBusTuStore(this._directory);

  final Future<Directory> Function() _directory;
  final _changes = _PackChanges();
  // File locks are process-scoped on some OSes. Also serialize installs across
  // stores in the app isolate so two commits cannot observe the same pointer.
  static Future<void> _pending = Future.value();
  static int _activation = 0;
  ({int activation, Future<_BusPackState> read})? _checking;

  ValueListenable<int> get changes => _changes;

  Future<BusTuPackIdentity> identity() async =>
      _files.identity(await _directory());

  Future<({int revision, String? sha256, bool available})>
  cachedRevision() async {
    final (:identity, :file) = await _checkActive();
    return (
      revision: identity.revision,
      sha256: identity.sha256,
      available: file != null,
    );
  }

  // A scan and an update can overlap. Share only their in-flight validation,
  // never a SQLite handle or a completed verdict about the file on disk.
  Future<_BusPackState> _checkActive() {
    final checking = _checking;
    if (checking != null && checking.activation == _activation) {
      return checking.read;
    }
    late final Future<_BusPackState> read;
    read = _readActive().whenComplete(() {
      if (identical(_checking?.read, read)) _checking = null;
    });
    _checking = (activation: _activation, read: read);
    return read;
  }

  Future<_BusPackState> _readActive() async {
    final path = (await _directory()).path;
    return Isolate.run(() => _resolveActiveFile(path));
  }

  Future<Database?> open() async => (await openWithIdentity())?.database;

  Future<OpenedBusTuPack?> openWithIdentity() async {
    try {
      final (:identity, :file) = await _checkActive();
      if (file == null) return null;
      return (
        database: openPackDatabase(File(file)),
        revision: identity.revision,
        sha256: identity.sha256!,
      );
    } on Exception {
      // Unavailable data must not interrupt recognition or change the stored
      // high-water mark used by the authenticated update path.
      return null;
    }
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
        const FormatException('Invalid bus pack identity or size'),
      );
    }
    final bytes = Uint8List.fromList(sqliteBytes);
    final update = _pending.then((_) async {
      final path = (await _directory()).path;
      await _installInWorker(path, revision, sha256, bytes);
      // A different store may still be checking the pre-repair payload.
      _activation++;
      _changes.publish(revision);
    });
    _pending = update.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return update;
  }
}

Future<void> _installInWorker(
  String path,
  int revision,
  String digest,
  Uint8List bytes,
) => Isolate.run(
  () => _files.install<void>(
    path,
    revision,
    digest,
    bytes,
    validate: _validateBusPack,
    matches: (target) => _matchesDigest(target, digest),
  ),
);

class _PackChanges extends ChangeNotifier implements ValueListenable<int> {
  @override
  int get value => _revision;
  int _revision = 0;

  void publish(int revision) {
    _revision = revision;
    // A same-identity repair can make an unavailable pack usable again.
    notifyListeners();
  }
}

int get _maxSqliteBytes => ReferenceUpdateStream.busTu.maxSqliteBytes;

Future<bool> _matchesDigest(File file, String digest) async {
  final length = file.lengthSync();
  if (length <= 0 || length > _maxSqliteBytes) return false;
  final actual = await crypto.sha256.bind(file.openRead(0, length)).first;
  return actual.toString() == digest && file.lengthSync() == length;
}

Future<_BusPackState> _resolveActiveFile(String path) async {
  final dir = Directory(path);
  // A malformed pointer is not treated as a first install. Only an invalid
  // payload can be repaired with the matching signed revision and digest.
  final identity = _files.identity(dir);
  final digest = identity.sha256;
  if (digest != null) {
    try {
      final file = _files.payload(dir, digest);
      if (await _matchesDigest(file, digest)) {
        _validateBusPack(file);
        return (identity: identity, file: file.path);
      }
    } on Exception {
      // Keep the identity even when its payload is missing or corrupt.
    }
  }
  return (identity: identity, file: null);
}
