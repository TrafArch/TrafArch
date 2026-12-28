import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'reference_cache.dart';

/// Station data is addressed by protocol, independently of Flutter asset names.
typedef StationPackageData = ({Map<String, dynamic> spec, Uint8List bytes});

/// The asset delegate serves unrelated resources (Suica and card providers).
/// Station bytes never go through load(), even when a package is missing.
class StationPackageBundle extends CachingAssetBundle {
  StationPackageBundle(this._assets, Map<String, StationPackageData> packages)
    : packages = Map.unmodifiable(packages);

  final AssetBundle _assets;
  final Map<String, StationPackageData> packages;

  @override
  Future<ByteData> load(String key) => _assets.load(key);
}

/// A single handoff. Each verified read-only handle keeps its
/// cache reservation until claimed by a repository or closed by the loader.
final class RestoredStationBundle extends StationPackageBundle {
  RestoredStationBundle(AssetBundle assets) : super(assets, const {});

  final _pending = <String, ReferencePackage>{};
  StationPackageBundle? _peers;

  // An update replaces one protocol. Open the unchanged peer from its own
  // bytes through the usual validation path, with an independent connection.
  void includePeers(StationPackageBundle peers) => _peers = peers;

  void retain(ReferencePackage package) {
    _pending[package.protocol]?.close();
    _pending[package.protocol] = package;
  }

  void closeUnclaimed() {
    _peers = null;
    for (final package in _pending.values) {
      package.close();
    }
    _pending.clear();
  }
}

/// The absence of an optional, not yet installed station package is normal.
class ReferencePackageMissing implements Exception {
  const ReferencePackageMissing(this.protocol);

  final String protocol;

  @override
  String toString() => '$protocol reference package is not installed';
}

/// A published, validated package. The owning controller closes this handle.
class ReferencePackage {
  ReferencePackage._(
    this.db,
    this.path,
    this.protocol,
    this.version,
    this.hash,
    this.counts,
    this._verifiedStamp,
  );

  final Database db;
  final String path;
  final String protocol;
  final String version;
  final String hash;
  final Map<String, int> counts;
  final FileStat? _verifiedStamp;
  bool _closed = false;
  static const backgroundVerificationBytes = 1024 * 1024;
  static final _opening = <Uri, Future<void>>{};

  Object? document(String name) {
    final rows = db.select(
      'SELECT json FROM reference_documents WHERE name = ?',
      [name],
    );
    if (rows.isEmpty) {
      throw FormatException('Missing $protocol document: $name');
    }
    return jsonDecode(rows.single['json'] as String);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    db.close();
    ReferenceCache.release(path);
  }

  /// Check availability before opening auxiliary storage. Do not claim a
  /// pending handle or skip verification of a supplied package.
  static bool hasSource(String protocol, {AssetBundle? bundle}) {
    if (bundle is RestoredStationBundle) {
      if (bundle._pending.containsKey(protocol)) return true;
      bundle = bundle._peers;
    }
    return bundle is StationPackageBundle &&
        bundle.packages.containsKey(protocol);
  }

  static Future<ReferencePackage> open(
    String protocol, {
    AssetBundle? bundle,
  }) async {
    if (bundle is RestoredStationBundle) {
      final verified = bundle._pending[protocol];
      if (verified != null) {
        if (verified._verifiedStamp case final stamp?) {
          requireUnchanged(File(verified.path), stamp);
        }
        bundle._pending.remove(protocol);
        return verified;
      }
      bundle = bundle._peers;
    }
    final data = bundle is StationPackageBundle
        ? bundle.packages[protocol]
        : null;
    if (data == null) throw ReferencePackageMissing(protocol);
    final (:spec, :bytes) = data;
    final hash = _expectedHash(protocol, spec);
    if (bytes.length != spec['bytes']) {
      throw FormatException('$protocol package digest mismatch');
    }
    final actual = bytes.length < backgroundVerificationBytes
        ? sha256.convert(bytes)
        : await sha256.bind(_digestChunks(bytes)).first;
    if (actual.toString() != hash) {
      throw FormatException('$protocol package digest mismatch');
    }
    final installed = await installedFile(protocol, hash);
    return _openCopy(installed, () async {
      final before = bytes.length >= backgroundVerificationBytes
          ? await installed.stat()
          : null;
      final ready =
          await installed.exists() &&
          await _matchesCopy(installed, hash, bytes.length);
      return _install(
        protocol,
        spec,
        hash,
        ready ? null : bytes,
        installed,
        before,
      );
    });
  }

  // Downloads already resident in memory stay in this isolate. Feed bounded
  // views to one digest, allowing input and frame events between chunks.
  static Stream<Uint8List> _digestChunks(Uint8List bytes) async* {
    const size = 64 * 1024;
    for (var start = 0; start < bytes.length; start += size) {
      if (start != 0) await Future<void>.delayed(Duration.zero);
      final end = start + size;
      yield Uint8List.sublistView(
        bytes,
        start,
        end < bytes.length ? end : null,
      );
    }
  }

  static String _expectedHash(String protocol, Map<String, dynamic> spec) {
    // Restored packages are located by digest. Display filenames are
    // optional and never used to resolve a path on the device.
    final hash = spec['sha256'];
    if ((protocol != 'TU' && protocol != 'CU') ||
        hash is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const FormatException('Invalid reference protocol or digest');
    }
    return hash;
  }

  /// Verify a large cold-start download and its installed copy by path. The
  /// owner keeps the cache reservation, all writes and the SQLite connection.
  static Future<ReferencePackage> openDownloaded(
    String protocol,
    Map<String, dynamic> spec,
    File payload,
    int length,
  ) async {
    final hash = _expectedHash(protocol, spec);
    if (length != spec['bytes']) {
      throw FormatException('$protocol package digest mismatch');
    }
    final installed = await installedFile(protocol, hash);
    return _openCopy(installed, () async {
      final before = await installed.stat();
      final bytes = await _verifiedReplacement(
        protocol,
        payload.path,
        installed.path,
        hash,
        length,
      );
      return _install(protocol, spec, hash, bytes, installed, before);
    });
  }

  // A second initializer must not remove a copy repaired since its digest
  // check. Reserve the path while queued, then verify each caller's source
  // and open its own handle. A failed predecessor cannot poison the queue.
  static Future<ReferencePackage> _openCopy(
    File installed,
    Future<ReferencePackage> Function() open,
  ) => ReferenceCache.open(installed, () async {
    final key = installed.absolute.uri;
    final previous = _opening[key];
    final done = Completer<void>();
    _opening[key] = done.future;
    try {
      if (previous != null) await previous;
      return await open();
    } finally {
      done.complete();
      if (identical(_opening[key], done.future)) _opening.remove(key);
    }
  });

  // Keep the worker closure free of SQLite handles and large input buffers.
  // Only a missing or corrupt copy needs the verified bytes transferred back.
  static Future<Uint8List?> _verifiedReplacement(
    String protocol,
    String payloadPath,
    String installedPath,
    String hash,
    int length,
  ) => Isolate.run(() async {
    final payload = File(payloadPath);
    final installed = File(installedPath);
    if (await installed.exists() && await installed.length() == length) {
      // Check the download first, leaving the runtime copy's digest as
      // close as possible to opening it in the owning isolate.
      if (!await _matchesStream(payload, hash, length)) {
        throw FormatException('$protocol package digest mismatch');
      }
      if (await _matchesStream(installed, hash, length)) return null;
    }
    // The source may have changed since the streaming check. Hash the exact
    // bytes to be installed before handing them back for repair.
    if (await payload.length() == length) {
      final bytes = await payload.readAsBytes();
      if (bytes.length == length && sha256.convert(bytes).toString() == hash) {
        return bytes;
      }
    }
    throw FormatException('$protocol package digest mismatch');
  });

  static Future<bool> _matchesStream(File file, String hash, int length) async {
    if (await file.length() != length) return false;
    final actual = await sha256.bind(file.openRead(0, length)).first;
    return actual.toString() == hash && await file.length() == length;
  }

  static Future<bool> _matchesCopy(File file, String hash, int length) async {
    if (length < backgroundVerificationBytes) {
      return sha256.convert(await file.readAsBytes()).toString() == hash;
    }
    final path = file.path;
    return Isolate.run(() => _matchesStream(File(path), hash, length));
  }

  /// Verify the published download independently of its open runtime copy.
  static Future<bool> verifyPayload(File file, String hash, int length) async {
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file || before.size != length) {
      return false;
    }
    if (!await _matchesCopy(file, hash, length)) return false;
    requireUnchanged(file, before);
    return true;
  }

  static Future<File> installedFile(String protocol, String hash) async {
    final support = await getApplicationSupportDirectory();
    return File(
      '${support.path}/${ReferenceCache.packagesDirectory}/'
      '${protocol.toLowerCase()}-$hash.sqlite',
    );
  }

  /// Check for replacement during a full digest pass. The caller opens the
  /// file synchronously in the same turn, after validating its contents.
  static void requireUnchanged(File file, FileStat before) {
    final after = file.statSync();
    if (after.type != FileSystemEntityType.file ||
        before.type != after.type ||
        before.size != after.size ||
        before.modified != after.modified ||
        before.changed != after.changed) {
      throw const FileSystemException(
        'Reference cache changed during verification',
      );
    }
  }

  static Future<ReferencePackage> _install(
    String protocol,
    Map spec,
    String hash,
    Uint8List? bytes,
    File installed,
    FileStat? before,
  ) async {
    if (bytes != null) {
      final directory = installed.parent;
      await directory.create(recursive: true);
      // Never replace the old mutable legacy database. A unique staging file
      // also keeps overlapping initializers from writing each other's bytes.
      final staging = await directory.createTemp('install-');
      final temporary = File('${staging.path}/package.sqlite');
      try {
        await temporary.writeAsBytes(bytes, flush: true);
        if (await installed.exists() &&
            !await _matchesCopy(installed, hash, bytes.length)) {
          await installed.delete();
        }
        try {
          if (!await installed.exists()) await temporary.rename(installed.path);
        } on FileSystemException {
          if (!await installed.exists() ||
              !await _matchesCopy(installed, hash, bytes.length)) {
            rethrow;
          }
        }
      } finally {
        if (await temporary.exists()) await temporary.delete();
        await staging.delete();
      }
      if (before != null) {
        // A repair replaced the old file or found a concurrent installation.
        // Verify the final file at the target path, not the old candidate.
        before = await installed.stat();
        if (!await _matchesCopy(installed, hash, bytes.length)) {
          throw const FileSystemException('Reference cache repair interrupted');
        }
      }
    }
    if (before != null) requireUnchanged(installed, before);
    final db = sqlite3.open(installed.path, mode: OpenMode.readOnly);
    try {
      // Keep the exact connection for its owner. Large packages can contain
      // hundreds of city tables. Yield between batches while the path stays
      // reserved and before this connection is published.
      var checked = 0;
      bool endOfBatch() => before != null && ++checked % 8 == 0;
      final metadata = {
        for (final row in db.select('SELECT key, value FROM reference_package'))
          row['key'] as String: row['value'] as String,
      };
      if (metadata['protocol'] != protocol ||
          metadata['format_version'] != '1' ||
          metadata['content_version'] != spec['content_version']) {
        throw FormatException('$protocol package metadata mismatch');
      }
      final declaredCounts = spec['tables'] as Map;
      for (final item in declaredCounts.entries) {
        final name = item.key as String;
        final expected = item.value as int;
        if (name.isEmpty ||
            expected < 0 ||
            db.select(
              "SELECT 1 FROM sqlite_master WHERE type IN ('table', 'view') AND name = ?",
              [name],
            ).isEmpty) {
          throw FormatException('$protocol invalid table count: $name');
        }
        final quoted = name.replaceAll('"', '""');
        final actual = db
            .select('SELECT COUNT(*) AS n FROM "$quoted"')
            .single['n'];
        if (actual != expected) {
          throw FormatException('$protocol table count mismatch: $name');
        }
        if (endOfBatch()) await Future<void>.delayed(Duration.zero);
      }
      final required = protocol == 'TU'
          ? <String, List<String>>{
              "regions": [
                "region_id",
                "region_code",
                "region_name",
                "province",
                "table_name",
                "code_source",
              ],
              "all_records": [
                "region_id",
                "region_code",
                "station_id",
                "transport_type",
                "line_name",
                "station_name",
                "system_name",
                "source_field",
                "source_key",
                "source_region_code",
                "source_region_name",
                "raw_value_json",
                "confidence",
                "native_namespace",
                "copy_role",
                "record_kind",
                "lookup_key_namespace",
              ],
              "card_prefixes": [
                "prefix",
                "issuer",
                "region_code",
                "card_name",
                "city_name",
                "province",
                "currency",
              ],
              "issuer_city_codes": [
                "region_code",
                "city_name",
                "issuer",
                "card_name",
                "prefix",
              ],
              "reference_package": ["key", "value"],
              "reference_documents": ["name", "json"],
            }
          : <String, List<String>>{
              "regions": [
                "region_id",
                "region_code",
                "postal_code",
                "region_name",
                "table_name",
                "record_count",
              ],
              "region_codes": ["region_code", "region_name"],
              "station_lookup": [
                "region_code",
                "match_key",
                "match_mode",
                "required_transaction_type",
                "priority",
                "station_id",
                "transport_type",
                "line_name",
                "station_name",
                "system_name",
                "source_field",
                "source_key",
                "source_region_code",
                "source_region_name",
                "raw_value_json",
                "line_key",
                "line_code",
                "line_number",
                "station_code",
                "line_prefix_name",
                "line_code_basis",
                "line_name_matches_prefix",
              ],
              "terminal_index": [
                "region_code",
                "match_key",
                "match_mode",
                "required_transaction_type",
                "station_id",
                "priority",
              ],
              "routes": [
                "region_code",
                "source_field",
                "source_entry_index",
                "line_key",
                "line_code",
                "line_number",
                "line_name",
                "lookup_namespace",
                "value_json",
              ],
              "bus_routes": [
                "region_code",
                "terminal_suffix",
                "route_number",
                "source_field",
                "source_entry_index",
                "required_transaction_type",
                "valid_before_unix_ms",
                "requires_station_missing",
                "requires_bus_lookup_enabled",
                "value_json",
              ],
              "cu_prefix_dictionary": [
                "region_code",
                "match_key",
                "record_kind",
                "system_name",
                "line_name",
                "station_name",
                "source_field",
                "source_entry_index",
                "value_json",
              ],
              "station_registry": ["region_code", "station_id"],
              "reference_package": ["key", "value"],
              "reference_documents": ["name", "json"],
            };
      for (final table in required.entries) {
        final columns = db
            .select('PRAGMA table_info("${table.key}")')
            .map((row) => row['name'] as String)
            .toSet();
        final missing = table.value
            .where((name) => !columns.contains(name))
            .toList();
        if (missing.isNotEmpty) {
          throw FormatException(
            '$protocol package missing ${table.key}: $missing',
          );
        }
        if (endOfBatch()) await Future<void>.delayed(Duration.zero);
      }
      if (protocol == 'TU') {
        for (final region in db.select('SELECT table_name FROM regions')) {
          final name = region['table_name'] as String;
          final escaped = name.replaceAll('"', '""');
          final columns = db
              .select('PRAGMA table_info("$escaped")')
              .map((row) => row['name'])
              .toSet();
          if (!columns.containsAll([
            'station_id',
            'source_key',
            'source_field',
            'line_name',
            'station_name',
            'raw_value_json',
            'transport_type',
          ])) {
            throw FormatException('TU invalid region schema: $name');
          }
          if (endOfBatch()) await Future<void>.delayed(Duration.zero);
        }
      }
      if (protocol == 'CU') {
        final rows = db.select(
          'SELECT json FROM reference_documents WHERE name = ?',
          ['card_catalog'],
        );
        final catalog = rows.isEmpty
            ? null
            : jsonDecode(rows.single['json'] as String);
        // These names are required by the runtime, even for otherwise valid
        // older packages. Overrides may legitimately be empty.
        if (catalog is! Map ||
            catalog['issuerNames'] is! List ||
            (catalog['issuerNames'] as List).isEmpty ||
            catalog['nameOverrides'] is! List) {
          throw const FormatException(
            'CU invalid card_catalog naming contract',
          );
        }
      }
      final counts = <String, int>{
        for (final item in declaredCounts.entries)
          item.key as String: item.value as int,
      };
      return ReferencePackage._(
        db,
        installed.path,
        protocol,
        spec['content_version'] as String,
        hash,
        Map.unmodifiable(counts),
        before,
      );
    } catch (_) {
      db.close();
      rethrow;
    }
  }
}
