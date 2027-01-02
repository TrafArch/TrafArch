import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import '../../platform/attestation/reference_gateway_client.dart';

export '../../platform/attestation/reference_gateway_client.dart'
    show
        ReferenceGatewayException,
        ReferenceGatewayIssue,
        ReferenceGatewayVersion,
        ReferenceRequestScope,
        ReferenceUpdateStream;

/// Public Ed25519 SPKI used by Seminar for production reference manifests.
const productionReferenceSigningSpkiBase64 =
    'MCowBQYDK2VwAyEAeewNy+7p1qkgXEOdez3L/k81qLq/XlaUUdQOWYcMaGs=';

typedef ReadVisualRevision =
    Future<({int revision, String? sha256})> Function();
typedef CachedReferenceRevision = ({
  int revision,
  String? sha256,
  bool available,
});
typedef ReadCachedReferenceRevision =
    Future<CachedReferenceRevision> Function();
typedef ActivateVisualRevision = Future<void> Function({
  required int revision,
  required String sha256,
  required Uint8List sqliteBytes,
});

enum VisualUpdateResult { updated, upToDate }

class ReferenceReleaseNotes {
  ReferenceReleaseNotes({required this.summary, required List<String> items})
    : items = List.unmodifiable(items);

  final String summary;
  final List<String> items;

  static ReferenceReleaseNotes? _parse(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final summary = value['summary'];
    final items = value['items'];
    if (summary is! String ||
        summary.length > 160 ||
        items is! List ||
        items.length > 12) {
      return null;
    }
    final lines = <String>[];
    for (final item in items) {
      if (item is! String || item.length > 240 || item.trim().isEmpty) {
        return null;
      }
      lines.add(item.trim());
    }
    final trimmed = summary.trim();
    if (trimmed.isEmpty && lines.isEmpty) return null;
    return ReferenceReleaseNotes(summary: trimmed, items: lines);
  }
}

typedef ReferenceStreamResult = ({
  VisualUpdateResult result,
  int? revision,
  ReferenceReleaseNotes? releaseNotes,
});

enum VisualUpdateFailure {
  unconfigured,
  gateway,
  invalidManifest,
  rollback,
  invalidDownload,
  activation,
}

enum ReferenceRequestStage { manifest, blob, cache }

class VisualUpdateException implements Exception {
  const VisualUpdateException(
    this.failure, {
    this.stage,
    this.gateway,
    this.resumeDownload,
  });

  final VisualUpdateFailure failure;
  final ReferenceRequestStage? stage;
  final ReferenceGatewayException? gateway;

  /// Only retained in the current round. Never store this in reports or logs.
  final Future<ReferenceStreamResult> Function()? resumeDownload;

  @override
  String toString() => 'Reference update failed: ${failure.name}';
}

/// Fetches a reference package anonymously and verifies its signature.
/// Storage must validate the database itself, atomically activate it and
/// persist a high-water mark, rejecting obsolete revisions even on races.
class VisualUpdateService {
  VisualUpdateService({
    required this._gateway,
    required Iterable<String> trustedSpkiBase64,
    required this._readActiveRevision,
    required this._activate,
    this.readCachedRevision,
  }) : _trustedKeys = _loadTrustedKeys(trustedSpkiBase64);

  factory VisualUpdateService.production({
    ReferenceUpdateStream stream = ReferenceUpdateStream.visuals,
    ReferenceRequestScope? scope,
    required ReadVisualRevision readActiveRevision,
    required ActivateVisualRevision activate,
    ReadCachedReferenceRevision? readCachedRevision,
  }) => VisualUpdateService(
    gateway: ReferenceGatewayClient(
      origin: Uri.https('api.trafarch.top'),
      stream: stream,
      version: stream == ReferenceUpdateStream.visuals
          ? ReferenceGatewayVersion.v2
          : ReferenceGatewayVersion.v1,
      scope: scope,
    ),
    trustedSpkiBase64: const String.fromEnvironment(
      'TRAFARCH_VISUAL_SIGNING_SPKI_BASE64',
      defaultValue: productionReferenceSigningSpkiBase64,
    ).split(','),
    readActiveRevision: readActiveRevision,
    readCachedRevision: readCachedRevision,
    activate: activate,
  );

  final ReferenceGatewayClient _gateway;
  final Map<String, SimplePublicKey> _trustedKeys;
  final ReadVisualRevision _readActiveRevision;
  final ReadCachedReferenceRevision? readCachedRevision;
  final ActivateVisualRevision _activate;
  Future<VisualUpdateResult>? _legacyPending;
  Future<ReferenceStreamResult>? _pending;

  Future<VisualUpdateResult> update() => _legacyPending ??= updateWithDetails()
      .then((result) => result.result)
      .whenComplete(() => _legacyPending = null);

  Future<ReferenceStreamResult> updateWithDetails() =>
      _pending ??= _update().whenComplete(() => _pending = null);

  Future<ReferenceStreamResult> _update() async {
    if (_trustedKeys.isEmpty) {
      throw const VisualUpdateException(VisualUpdateFailure.unconfigured);
    }
    final envelope = await _stage(
      VisualUpdateFailure.gateway,
      _gateway.fetchManifest,
      stage: ReferenceRequestStage.manifest,
    );
    final manifest = await _stage(
      VisualUpdateFailure.invalidManifest,
      () => _verifyManifest(envelope, _trustedKeys, _gateway),
    );
    return _applyVerified(manifest);
  }

  // A peer stream can restore a missing local copy during backoff. Reuse
  // the signed manifest, but never reuse an earlier cache verdict.
  Future<ReferenceStreamResult> _applyVerified(_Manifest manifest) async {
    final active = await _stage(
      VisualUpdateFailure.activation,
      readCachedRevision ??
          () async {
            final record = await _readActiveRevision();
            return (
              revision: record.revision,
              sha256: record.sha256,
              available: true,
            );
          },
      stage: ReferenceRequestStage.cache,
    );
    if (manifest.sequence < active.revision ||
        (manifest.sequence == active.revision &&
            manifest.sqliteDigest != active.sha256)) {
      throw const VisualUpdateException(VisualUpdateFailure.rollback);
    }
    if (manifest.sequence == active.revision && active.available) {
      return (
        result: VisualUpdateResult.upToDate,
        revision: manifest.sequence,
        releaseNotes: null,
      );
    }

    return _download(manifest);
  }

  Future<ReferenceStreamResult> _download(_Manifest manifest) async {
    final gzipBytes = await _stage(
      VisualUpdateFailure.gateway,
      () => _gateway.fetchBlob(manifest.gzipDigest),
      stage: ReferenceRequestStage.blob,
      resumeDownload: () => _applyVerified(manifest),
    );
    final sqliteBytes = await _stage(
      VisualUpdateFailure.invalidDownload,
      () => _verifyDownloadInWorker(gzipBytes, manifest),
    );
    // The owner can be disposed while the worker verifies the package.
    if (_gateway.scope?.cancelled == true) {
      throw const VisualUpdateException(VisualUpdateFailure.activation);
    }
    await _stage(
      VisualUpdateFailure.activation,
      () => _activate(
        revision: manifest.sequence,
        sha256: manifest.sqliteDigest,
        sqliteBytes: sqliteBytes,
      ),
    );
    return (
      result: VisualUpdateResult.updated,
      revision: manifest.sequence,
      releaseNotes: manifest.releaseNotes,
    );
  }
}

Future<T> _stage<T>(
  VisualUpdateFailure failure,
  Future<T> Function() run, {
  ReferenceRequestStage? stage,
  Future<ReferenceStreamResult> Function()? resumeDownload,
}) async {
  try {
    return await run();
  } catch (error) {
    // Do not expose server responses or local storage paths.
    throw VisualUpdateException(
      failure,
      stage: stage,
      gateway:
          failure == VisualUpdateFailure.gateway &&
              error is ReferenceGatewayException
          ? error
          : null,
      resumeDownload: resumeDownload,
    );
  }
}

// RFC 8410 Ed25519 SubjectPublicKeyInfo: fixed DER prefix + 32 key bytes.
const _spkiPrefix = <int>[48, 42, 48, 5, 6, 3, 43, 101, 112, 3, 33, 0];

Map<String, SimplePublicKey> _loadTrustedKeys(Iterable<String> pins) {
  final result = <String, SimplePublicKey>{};
  for (final pin in pins) {
    if (pin.isEmpty) continue;
    try {
      final spki = base64Decode(pin);
      if (base64Encode(spki) != pin || spki.length != _spkiPrefix.length + 32) {
        return const {};
      }
      for (var i = 0; i < _spkiPrefix.length; i++) {
        if (spki[i] != _spkiPrefix[i]) return const {};
      }
      result[crypto.sha256.convert(spki).toString()] = SimplePublicKey(
        spki.sublist(_spkiPrefix.length),
        type: KeyPairType.ed25519,
      );
    } on FormatException {
      return const {};
    }
  }
  return result;
}

typedef _Manifest = ({
  int sequence,
  int gzipLength,
  String gzipDigest,
  int sqliteLength,
  String sqliteDigest,
  ReferenceReleaseNotes? releaseNotes,
});

final _digestPattern = RegExp(r'^[a-f0-9]{64}$');
final _encodedPattern = RegExp(r'^[A-Za-z0-9_-]+$');

Future<_Manifest> _verifyManifest(
  Map<String, dynamic> envelope,
  Map<String, SimplePublicKey> keys,
  ReferenceGatewayClient gateway,
) async {
  final key = keys[envelope['keyId']];
  if (envelope['algorithm'] != 'Ed25519' || key == null) {
    throw const FormatException('Untrusted manifest signing key.');
  }
  final payload = _base64UrlBytes(envelope['payload'], 60 * 1024);
  final signature = _base64UrlBytes(envelope['signature'], 86);
  if (signature.length != 64 ||
      !await Ed25519().verify(
        payload,
        signature: Signature(signature, publicKey: key),
      )) {
    throw const FormatException('Invalid manifest signature.');
  }
  final json = jsonDecode(utf8.decode(payload));
  final stream = gateway.stream;
  if (json is! Map<String, dynamic> ||
      json['kind'] != 'trafarch.${stream.wireName}' ||
      json['version'] is! int ||
      json['version'] != 1 ||
      json['schemaVersion'] is! int ||
      json['schemaVersion'] != gateway.version.schemaVersion) {
    throw const FormatException('Unsupported reference manifest.');
  }
  final publishedAt = json['publishedAt'];
  if (publishedAt is! String ||
      !publishedAt.endsWith('Z') ||
      DateTime.tryParse(publishedAt) == null) {
    throw const FormatException('Invalid publication timestamp.');
  }
  final sequence = _positiveInt(json['sequence'], 2147483647);
  final gzip = json['gzip'];
  final sqlite = json['sqlite'];
  if (gzip is! Map<String, dynamic> || sqlite is! Map<String, dynamic>) {
    throw const FormatException('Missing reference blob metadata.');
  }
  final gzipDigest = _digest(gzip['sha256']);
  final sqliteDigest = _digest(sqlite['sha256']);
  if (gzip['path'] != gateway.blobPath(gzipDigest) ||
      json['contentVersion'] != sqliteDigest) {
    throw const FormatException('Invalid reference blob metadata.');
  }
  return (
    sequence: sequence,
    gzipLength: _positiveInt(gzip['bytes'], stream.maxGzipBytes),
    gzipDigest: gzipDigest,
    sqliteLength: _positiveInt(sqlite['bytes'], stream.maxSqliteBytes),
    sqliteDigest: sqliteDigest,
    releaseNotes: ReferenceReleaseNotes._parse(json['releaseNotes']),
  );
}

Uint8List _base64UrlBytes(Object? encoded, int maxChars) {
  if (encoded is! String ||
      encoded.length > maxChars ||
      !_encodedPattern.hasMatch(encoded)) {
    throw const FormatException('Invalid manifest base64url.');
  }
  final bytes = base64Url.decode(base64Url.normalize(encoded));
  if (base64Url.encode(bytes).replaceAll('=', '') != encoded) {
    throw const FormatException('Noncanonical manifest base64url.');
  }
  return bytes;
}

String _digest(Object? value) {
  if (value is! String ||
      value.length != 64 ||
      !_digestPattern.hasMatch(value)) {
    throw const FormatException('Invalid manifest digest.');
  }
  return value;
}

int _positiveInt(Object? value, int max) {
  if (value is! int || value <= 0 || value > max) {
    throw const FormatException('Invalid manifest integer.');
  }
  return value;
}

Future<Uint8List> _verifyDownloadInWorker(
  Uint8List bytes,
  _Manifest manifest,
) => Isolate.run(() => _verifyDownload(bytes, manifest));

Uint8List _verifyDownload(Uint8List bytes, _Manifest manifest) {
  if (bytes.length != manifest.gzipLength ||
      crypto.sha256.convert(bytes).toString() != manifest.gzipDigest) {
    throw const FormatException('Invalid gzip length or digest.');
  }
  final output = _BoundedBytes(manifest.sqliteLength);
  final decoder = gzip.decoder.startChunkedConversion(output);
  // Feed small pieces so native decompression cannot allocate the entire
  // expanded payload before the sink can enforce the signed output bound.
  const chunkSize = 1024;
  for (var offset = 0; offset < bytes.length; offset += chunkSize) {
    final end = offset + chunkSize < bytes.length
        ? offset + chunkSize
        : bytes.length;
    decoder.add(Uint8List.sublistView(bytes, offset, end));
  }
  decoder.close();
  final sqlite = output.bytes.takeBytes();
  if (sqlite.length != manifest.sqliteLength ||
      crypto.sha256.convert(sqlite).toString() != manifest.sqliteDigest) {
    throw const FormatException('Invalid SQLite length or digest.');
  }
  return sqlite;
}

class _BoundedBytes implements Sink<List<int>> {
  _BoundedBytes(this.limit);

  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (data.length > limit - bytes.length) {
      throw const FormatException('Uncompressed SQLite exceeds declared size.');
    }
    bytes.add(data);
  }

  @override
  void close() {}
}
