import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../updates/update_service.dart';
import 'reference_package.dart';

/// Only published reference files live here; never user overrides or archives.
class ReferenceUpdates {
  ReferenceUpdates(this.assets);
  final AssetBundle assets;
  final Map<String, Map<String, dynamic>> active = {};
  final _activeRevisions = <String, int>{};
  final _verifiedFiles = <String, (String, int, DateTime, DateTime)>{};
  static final _commits = <String, Future<void>>{};

  static void checkProtocol(String protocol) {
    if (protocol != 'TU' && protocol != 'CU') {
      throw ArgumentError.value(protocol, 'protocol');
    }
  }

  Future<Directory> _directory() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/trafarch_reference_updates')
        .create(recursive: true);
  }

  Future<StationPackageBundle> bundleFor(
    Map<String, Map<String, dynamic>> updates, {
    String? installing,
    Map<String, String> loadedHashes = const {},
  }) async {
    final directory = await _directory();
    final packages = <String, StationPackageData>{};
    for (final entry in updates.entries) {
      final spec = entry.value;
      final digest = spec['sha256'] as String;
      // A retry can recover one package after the other lost its download.
      // Only reuse an active peer, never a cold-start or candidate copy.
      // The loader still validates the installed bytes against the full spec.
      final useInstalled =
          ((installing != null && installing != entry.key) ||
              loadedHashes[entry.key] == digest) &&
          active[entry.key]?['sha256'] == digest &&
          !await _payloadAvailable(directory, entry.key, digest, spec['bytes']);
      final file = useInstalled
          ? await ReferencePackage.installedFile(entry.key, digest)
          : File('${directory.path}/$digest.sqlite');
      if (await file.length() > ReferenceUpdate.maxPackageBytes) {
        throw const FormatException('Stored package too large');
      }
      packages[entry.key] = (spec: spec, bytes: await file.readAsBytes());
    }
    return StationPackageBundle(assets, packages);
  }

  static bool isTemporaryStorageError(Object error) =>
      error is PlatformException ||
      error is MissingPlatformDirectoryException ||
      error is FileSystemException && error is! PathNotFoundException;

  /// An unverified activation prevents pruning. Only temporary storage errors
  /// merit retrying local recovery before the next check.
  Future<({bool complete, bool retryStorage})> restore({
    RestoredStationBundle? forLoad,
  }) async {
    final directory = await _directory();
    var complete = true;
    var retryStorage = false;
    for (final protocol in ['TU', 'CU']) {
      try {
        final record = await _readRecord(directory, protocol);
        if (record == null) continue;
        final digest = record.spec['sha256'] as String;
        final payload = File('${directory.path}/$digest.sqlite');
        final stat = await payload.stat();
        if (stat.size > ReferenceUpdate.maxPackageBytes) {
          throw const FormatException('Stored package too large');
        }
        final package =
            forLoad != null &&
                stat.size >= ReferencePackage.backgroundVerificationBytes
            ? await ReferencePackage.openDownloaded(
                protocol,
                record.spec,
                payload,
                stat.size,
              )
            : await ReferencePackage.open(
                protocol,
                bundle: await bundleFor({protocol: record.spec}),
              );
        if (forLoad == null) {
          package.close();
        } else {
          forLoad.retain(package);
        }
        active[protocol] = record.spec;
        _activeRevisions[protocol] = record.revision;
        _verifiedFiles[protocol] = (
          digest,
          stat.size,
          stat.modified,
          stat.changed,
        );
      } catch (error) {
        complete = false;
        if (isTemporaryStorageError(error)) retryStorage = true;
      }
    }
    return (complete: complete, retryStorage: retryStorage);
  }

  Future<AssetBundle> stage(
    String protocol,
    ReferenceUpdate update,
    Uint8List bytes,
  ) => _stage(protocol, update.spec, bytes);

  /// Make a package spec for authenticated raw SQLite, then run the same
  /// package and runtime validation as the other install path.
  Future<({AssetBundle bundle, Map<String, dynamic> spec})> stageProtected(
    String protocol,
    String sha256,
    Uint8List bytes, {
    RestoredStationBundle? forLoad,
  }) async {
    checkProtocol(protocol);
    final large = bytes.length >= ReferencePackage.backgroundVerificationBytes;
    if (bytes.isEmpty ||
        bytes.length > ReferenceUpdate.maxPackageBytes ||
        !_digest.hasMatch(sha256) ||
        (!large && crypto.sha256.convert(bytes).toString() != sha256)) {
      throw const FormatException(
        'Protected reference size or digest mismatch',
      );
    }
    final directory = await _directory();
    final scratch = await directory.createTemp('inspect-');
    late Map<String, dynamic> spec;
    try {
      final handoff = large ? forLoad : null;
      final file = await File('${scratch.path}/candidate.sqlite')
          .writeAsBytes(bytes, flush: handoff != null);
      final stamp = handoff == null ? null : await file.stat();
      spec = large
          ? await _inspectLarge(protocol, sha256, bytes.length, file.path)
          : _inspect(protocol, sha256, bytes.length, file.path);
      if (handoff != null) {
        // Keep the fully checked connection reserved until KnowledgeBase
        // claims it. A bare stageProtected call must never own a live handle.
        handoff.retain(await _openCandidate(protocol, spec, bytes));
        final peers = Map.of(active)..remove(protocol);
        if (peers.isNotEmpty) {
          handoff.includePeers(await bundleFor(peers, installing: protocol));
        }
        // Publish the flushed inspection file instead of writing it again.
        // A same-revision repair must still verify the actual final path.
        final payload = File('${directory.path}/$sha256.sqlite');
        if (!await ReferencePackage.verifyPayload(
          payload,
          sha256,
          bytes.length,
        )) {
          ReferencePackage.requireUnchanged(file, stamp!);
          await file.rename(payload.path);
          if (!await ReferencePackage.verifyPayload(
            payload,
            sha256,
            bytes.length,
          )) {
            throw const FormatException('Protected reference digest mismatch');
          }
        }
        return (bundle: handoff, spec: spec);
      }
    } finally {
      await scratch.delete(recursive: true);
    }
    return (bundle: await _stage(protocol, spec, bytes), spec: spec);
  }

  // Only send the path and signed identity to the worker. Verify the exact
  // private scratch file before SQLite sees it, and return just its metadata.
  static Future<Map<String, dynamic>> _inspectLarge(
    String protocol,
    String hash,
    int length,
    String path,
  ) => Isolate.run(() async {
    final file = File(path);
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file ||
        before.size != length ||
        (await crypto.sha256.bind(file.openRead(0, length)).first).toString() !=
            hash) {
      throw const FormatException(
        'Protected reference size or digest mismatch',
      );
    }
    ReferencePackage.requireUnchanged(file, before);
    return _inspect(protocol, hash, length, path);
  });

  static Map<String, dynamic> _inspect(
    String protocol,
    String sha256,
    int length,
    String path,
  ) {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA trusted_schema = OFF');
      final metadata = {
        for (final row in db.select('SELECT key, value FROM reference_package'))
          row['key']: row['value'],
      };
      final version = metadata['content_version'];
      if (metadata['protocol'] != protocol ||
          metadata['format_version'] != '1' ||
          version is! String ||
          version.isEmpty) {
        throw FormatException('$protocol package metadata mismatch');
      }
      final counts = <String, int>{};
      for (final row in db.select('PRAGMA main.table_list')) {
        final name = row['name'] as String;
        if (row['type'] != 'table' || name.startsWith('sqlite_')) continue;
        final quoted = name.replaceAll('"', '""');
        counts[name] =
            db.select('SELECT COUNT(*) AS n FROM "$quoted"').single['n'] as int;
      }
      return {
        'file': '$protocol-$sha256.sqlite',
        'sha256': sha256,
        'bytes': length,
        'content_version': version,
        'tables': counts,
      };
    } on SqliteException catch (error) {
      throw FormatException('Invalid $protocol reference SQLite', error);
    } finally {
      db.close();
    }
  }

  Future<ReferencePackage> _openCandidate(
    String protocol,
    Map<String, dynamic> spec,
    Uint8List bytes,
  ) => ReferencePackage.open(
    protocol,
    bundle: StationPackageBundle(assets, {
      protocol: (spec: spec, bytes: bytes),
    }),
  );

  Future<AssetBundle> _stage(
    String protocol,
    Map<String, dynamic> spec,
    Uint8List bytes,
  ) async {
    checkProtocol(protocol);
    if (bytes.length != spec['bytes']) {
      throw const FormatException('Reference download size mismatch');
    }
    // Validate before persisting any candidate bytes using the same package path.
    final package = await _openCandidate(protocol, spec, bytes);
    package.close();
    final directory = await _directory();
    final file = File('${directory.path}/${spec['sha256']}.sqlite');
    if (!await file.exists() ||
        await file.length() != bytes.length ||
        (await crypto.sha256.bind(file.openRead()).first).toString() !=
            spec['sha256']) {
      final scratch = await directory.createTemp('stage-');
      try {
        final pending = File('${scratch.path}/package.sqlite');
        await pending.writeAsBytes(bytes, flush: true);
        await pending.rename(file.path);
      } finally {
        await scratch.delete(recursive: true);
      }
    }
    return bundleFor({...active, protocol: spec}, installing: protocol);
  }

  Future<void> activate(String protocol, ReferenceUpdate update) =>
      _activate(protocol, update.spec, url: update.url.toString());

  Future<void> activateProtected(
    String protocol,
    Map<String, dynamic> spec,
    int revision, {
    bool repair = false,
  }) {
    if (revision <= 0) {
      throw const FormatException('Invalid reference revision');
    }
    return _activate(protocol, spec, revision: revision, repair: repair);
  }

  /// Keep the persisted high-water mark even when a corrupt package could
  /// not be restored. A later repair must still respect that revision.
  Future<({int revision, String? sha256})> protectedState(
    String protocol,
    String? loadedHash,
  ) async {
    final state = await cachedStationState(protocol, loadedHash);
    return (
      revision: state.revision,
      sha256: state.available ? state.sha256 : null,
    );
  }

  /// The revision of the exact package still held by the live knowledge base.
  /// This lookup never touches the support directory or triggers recovery.
  int? loadedStationRevision(String protocol, String? loadedHash) {
    checkProtocol(protocol);
    if (loadedHash == null || active[protocol]?['sha256'] != loadedHash) {
      return null;
    }
    return _activeRevisions[protocol];
  }

  /// Returns the recorded protected digest even if the payload cannot load.
  /// A repair must match the existing accepted identity exactly.
  Future<({int revision, String? sha256, bool available})> cachedStationState(
    String protocol,
    String? loadedHash, {
    bool verifyFile = true,
  }) async {
    checkProtocol(protocol);
    // Failure messages describe the live knowledge base. Its verified
    // activation may outlive access to the support-directory provider.
    final loadedRevision = verifyFile
        ? null
        : loadedStationRevision(protocol, loadedHash);
    if (loadedRevision != null) {
      return (revision: loadedRevision, sha256: loadedHash, available: true);
    }
    final directory = await _directory();
    final record = await _readRecord(directory, protocol);
    final revision = record?.revision ?? 0;
    if (revision == 0) {
      return (revision: 0, sha256: loadedHash, available: loadedHash != null);
    }
    final expected = record!.spec['sha256'] as String;
    return (
      revision: revision,
      sha256: expected,
      available:
          loadedHash == expected &&
          active[protocol]?['sha256'] == expected &&
          (!verifyFile ||
              await _payloadAvailable(
                directory,
                protocol,
                expected,
                record.spec['bytes'],
              )),
    );
  }

  // An open SQLite handle can still work after the downloaded copy has gone
  // missing. Reuse the restore check while the file is unchanged. If it has
  // changed, check its contents off the UI isolate before reporting it current.
  Future<bool> _payloadAvailable(
    Directory directory,
    String protocol,
    String digest,
    Object? length,
  ) async {
    final path = '${directory.path}/$digest.sqlite';
    try {
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.file ||
          stat.size != length ||
          stat.size > ReferenceUpdate.maxPackageBytes) {
        _verifiedFiles.remove(protocol);
        return false;
      }
      final stamp = (digest, stat.size, stat.modified, stat.changed);
      if (_verifiedFiles[protocol] == stamp) return true;
      final actual = await Isolate.run(
        () async =>
            (await crypto.sha256.bind(File(path).openRead()).first).toString(),
      );
      if (actual != digest) return false;
      ReferencePackage.requireUnchanged(File(path), stat);
      _verifiedFiles[protocol] = stamp;
      return true;
    } on FileSystemException {
      _verifiedFiles.remove(protocol);
      return false;
    }
  }

  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  Future<({int revision, Map<String, dynamic> spec})?> _readRecord(
    Directory directory,
    String protocol,
  ) async {
    final file = File('${directory.path}/$protocol.json');
    if (!await file.exists()) return null;
    if (await file.length() > 256 * 1024) {
      throw const FormatException('Stored reference record too large');
    }
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    if (!json.containsKey('revision')) {
      return (revision: 0, spec: ReferenceUpdate.fromJson(json).spec);
    }
    final revision = json['revision'];
    final spec = json['package'];
    if (revision is! int ||
        revision <= 0 ||
        spec is! Map<String, dynamic> ||
        spec['sha256'] is! String ||
        !_digest.hasMatch(spec['sha256'] as String)) {
      throw const FormatException('Invalid stored protected reference record');
    }
    return (revision: revision, spec: spec);
  }

  Future<void> _activate(
    String protocol,
    Map<String, dynamic> spec, {
    int revision = 0,
    String? url,
    bool repair = false,
  }) async {
    checkProtocol(protocol);
    final directory = await _directory();
    final target = '${directory.path}/$protocol.json';
    final previous = _commits[target];
    final completion = Completer<void>();
    _commits[target] = completion.future;
    try {
      await previous;
      final lock = await File('$target.lock').open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        final current = await _readRecord(directory, protocol);
        final previousRevision = current?.revision ?? 0;
        if ((revision == 0 && previousRevision > 0) ||
            (revision > 0 && revision < previousRevision) ||
            (revision > 0 &&
                revision == previousRevision &&
                (!repair || current?.spec['sha256'] != spec['sha256']))) {
          throw const FormatException(
            'Protected reference revision is not newer',
          );
        }
        final record = jsonEncode({
          if (revision > 0) 'revision': revision else 'url': url,
          'package': spec,
        });
        if (utf8.encode(record).length > 256 * 1024) {
          throw const FormatException('Reference record too large');
        }
        final digest = spec['sha256'];
        if (digest is! String || !_digest.hasMatch(digest)) {
          throw const FormatException('Invalid reference digest');
        }
        final temporary = File('${directory.path}/$protocol.pending');
        try {
          await temporary.writeAsString(record, flush: true);
          // The live candidate owns a separate SQLite copy. Its download can
          // disappear while loading peers or waiting for this commit lock.
          // Only switch the cold-start pointer to a usable original.
          if (!await _payloadAvailable(
            directory,
            protocol,
            digest,
            spec['bytes'],
          )) {
            throw const FormatException('Reference payload unavailable');
          }
          await temporary.rename(target);
        } catch (_) {
          try {
            await temporary.delete();
          } on FileSystemException {
            // The old record stays active. A later attempt rewrites pending.
          }
          rethrow;
        }
        active[protocol] = spec;
        _activeRevisions[protocol] = revision;
      } finally {
        await lock.close();
      }
    } finally {
      completion.complete();
      if (identical(_commits[target], completion.future)) {
        _commits.remove(target);
      }
    }
  }
}
