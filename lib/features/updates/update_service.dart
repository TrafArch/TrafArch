import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cnb_release.dart';
import 'cnb_transport.dart';

Uri secureUpdateUri(String value) {
  final uri = Uri.parse(value);
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    throw const FormatException('Update URL must be HTTPS without credentials');
  }
  return uri;
}

typedef UpdateFetch = Future<Uint8List> Function(Uri uri, int maxBytes);

/// No cookies, user data, or redirects. The deadline covers the entire body.
Future<Uint8List> fetchUpdate(Uri uri, int maxBytes) async {
  secureUpdateUri(uri.toString());
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    return await (() async {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      final response = await request.close();
      if (response.statusCode != 200 || response.contentLength > maxBytes) {
        throw const HttpException('Invalid update response');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const HttpException('Update exceeds size limit');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    })().timeout(const Duration(seconds: 30));
  } finally {
    client.close(force: true);
  }
}

class ReferenceUpdate {
  ReferenceUpdate.fromJson(Map<String, dynamic> json)
    : url = secureUpdateUri(json['url'] as String),
      spec = Map<String, dynamic>.unmodifiable(json['package'] as Map) {
    if (spec['bytes'] is! int ||
        (spec['bytes'] as int) <= 0 ||
        (spec['bytes'] as int) > maxPackageBytes ||
        spec['content_version'] is! String ||
        spec['tables'] is! Map ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch('${spec['sha256']}') ||
        !RegExp(r'^[A-Za-z0-9_.-]+\.sqlite$').hasMatch('${spec['file']}')) {
      throw const FormatException('Invalid reference update');
    }
  }
  static const maxPackageBytes = 128 * 1024 * 1024;
  final Uri url;
  final Map<String, dynamic> spec;
}

class UpdateManifest {
  UpdateManifest.fromJson(
    Map<String, dynamic> json, {
    bool requireCnb = false,
  }) {
    if (json['format_version'] is! int || json['format_version'] != 1) {
      throw const FormatException('Unsupported update manifest');
    }
    final app = json['app'];
    if (app is! Map ||
        app['build'] is! int ||
        app['version'] is! String ||
        app['notes'] is! String ||
        app['download_url'] is! String) {
      throw const FormatException('Invalid app metadata');
    }
    release = requireCnb ? CnbRelease.fromJson(app) : null;
    build = app['build'] as int;
    version = app['version'] as String;
    notes = app['notes'] as String;
    downloadUrl = secureUpdateUri(app['download_url'] as String);
    if (build < 1 || version.isEmpty) {
      throw const FormatException('Invalid app version');
    }
    final refs = json['references'] as Map? ?? const {};
    references = Map.unmodifiable({
      for (final protocol in ['TU', 'CU'])
        if (refs[protocol] != null)
          protocol: ReferenceUpdate.fromJson(
            Map<String, dynamic>.from(refs[protocol] as Map),
          ),
    });
  }
  late final int build;
  late final String version;
  late final String notes;
  late final Uri downloadUrl;
  late final CnbRelease? release;
  late final Map<String, ReferenceUpdate> references;
  bool isNewerThan(int currentBuild) => build > currentBuild;
}

class UpdateService {
  UpdateService({
    required this.currentBuild,
    this.manifestUrl = const String.fromEnvironment('UPDATE_MANIFEST_URL'),
    UpdateFetch? fetch,
  }) {
    this.fetch =
        fetch ?? (manifestUrl == CnbRelease.latest ? _fetchCnb : fetchUpdate);
  }
  final int currentBuild;
  final String manifestUrl;
  late final UpdateFetch fetch;
  CnbTransport? _activeTransport;
  Future<UpdateManifest?>? _checking;
  Future<UpdateManifest?>? _inFlight;
  UpdateManifest? _lastChecked;

  /// A later successful manual check supersedes a deferred startup prompt.
  /// Failed requests leave the last confirmed result intact.
  bool isLatestResult(UpdateManifest manifest) =>
      identical(manifest, _lastChecked);

  bool get isConfigured => manifestUrl.trim().isNotEmpty;

  Future<Uint8List> _fetchCnb(Uri uri, int limit) async {
    final transport = _activeTransport = CnbTransport();
    try {
      return await transport.manifest(uri, limit);
    } finally {
      _activeTransport = null;
    }
  }

  void cancelCheck() => _activeTransport?.cancel();

  Future<UpdateManifest?> checkOnce() => _checking ??= _checkSilently();
  Future<UpdateManifest?> _checkSilently() async {
    try {
      return await checkNow();
    } catch (_) {
      // Optional background checks must not interrupt offline use.
      return null;
    }
  }

  /// Manual checks reuse only an active request, never a completed result.
  Future<UpdateManifest?> checkNow() =>
      _inFlight ??= _fetchManifest().whenComplete(() => _inFlight = null);

  Future<UpdateManifest?> _fetchManifest() async {
    if (!isConfigured) return null;
    const limit = 256 * 1024;
    final bytes = await fetch(secureUpdateUri(manifestUrl), limit);
    if (bytes.length > limit) {
      throw const FormatException('Manifest too large');
    }
    return _lastChecked = UpdateManifest.fromJson(
      jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      requireCnb: manifestUrl == CnbRelease.latest,
    );
  }
}
