import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

enum ReferenceUpdateStream {
  visuals('visuals'),
  tu('tu'),
  cu('cu'),
  busTu('bus-tu');

  const ReferenceUpdateStream(this.wireName);

  final String wireName;
}

/// Fetches reference updates anonymously from one configured HTTPS origin.
/// [clientFactory], when supplied, must create a fresh client.
class ReferenceGatewayClient {
  ReferenceGatewayClient({
    required Uri origin,
    HttpClient Function()? clientFactory,
    this.timeout = const Duration(seconds: 30),
    this.stream = ReferenceUpdateStream.visuals,
  }) : _origin = _validateOrigin(origin),
       _clientFactory = clientFactory ?? HttpClient.new;

  final Uri _origin;
  final HttpClient Function() _clientFactory;
  final Duration timeout;
  final ReferenceUpdateStream stream;

  Future<Map<String, dynamic>> fetchManifest() async {
    final bytes = await _get(
      '${stream.wireName}/manifest.json',
      maxBytes: 64 * 1024,
      accept: 'application/json',
    );
    try {
      final result = jsonDecode(utf8.decode(bytes));
      if (result is Map<String, dynamic>) return result;
    } on FormatException {
      // JSON parsing errors can include response snippets.
    }
    throw const FormatException('Invalid gateway JSON.');
  }

  /// Returns the raw .sqlite.gz bytes. The caller verifies the digest before use.
  Future<Uint8List> fetchBlob(String sha256) {
    _validateDigest(sha256);
    return _get(
      '${stream.wireName}/blobs/$sha256.sqlite.gz',
      maxBytes: stream.maxGzipBytes,
      accept: 'application/gzip, application/octet-stream',
    );
  }

  Future<Uint8List> _get(
    String path, {
    required int maxBytes,
    required String accept,
  }) async {
    final client = _clientFactory();
    try {
      client.connectionTimeout = const Duration(seconds: 10);
      client.autoUncompress = false;
      return await (() async {
        final request = await client.openUrl(
          'GET',
          _origin.replace(path: '/reference/v1/$path'),
        );
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, accept);
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close();
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw ReferenceGatewayException(
            'Unexpected HTTP response.',
            statusCode: response.statusCode,
          );
        }
        if (response.contentLength > maxBytes) {
          throw const ReferenceGatewayException(
            'Gateway response exceeds size limit.',
          );
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const ReferenceGatewayException(
              'Gateway response exceeds size limit.',
            );
          }
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      })().timeout(timeout);
    } on ReferenceGatewayException {
      rethrow;
    } on Exception {
      throw const ReferenceGatewayException('Gateway request failed.');
    } finally {
      client.close(force: true);
    }
  }

  static Uri _validateOrigin(Uri origin) {
    if (origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/')) {
      throw ArgumentError(
        'Gateway requires an HTTPS origin without credentials, path, query or fragment.',
      );
    }
    return origin;
  }

  static void _validateDigest(String value) {
    if (value.length != 64 || !RegExp(r'^[a-f0-9]+$').hasMatch(value)) {
      throw ArgumentError('Expected a lowercase SHA-256 digest.');
    }
  }
}

extension ReferenceUpdateStreamLimits on ReferenceUpdateStream {
  int get maxGzipBytes => 16 * 1024 * 1024;

  int get maxSqliteBytes => 32 * 1024 * 1024;
}

class ReferenceGatewayException implements Exception {
  const ReferenceGatewayException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null ? message : '$message ($statusCode)';
}
