import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'cnb_release.dart';

/// No redirects or session state are delegated to the HTTP client. A transfer
/// owns its socket so that cancellation cannot abort a concurrent check.
class CnbResponse {
  const CnbResponse(
    this.status,
    this.body, {
    this.location,
    this.length,
    this.mime,
    this.encoding,
  });
  final int status;
  final Stream<List<int>> body;
  final String? location, mime, encoding;
  final int? length;
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class CnbTransport {
  CnbTransport({this._request});
  final Future<CnbResponse> Function(Uri)? _request;
  HttpClient? _client;
  StreamIterator<List<int>>? _reader;
  final _stopped = Completer<void>();
  bool _timedOut = false;
  String? _manifestTag;
  static final _taggedManifest = RegExp(
    r'^/TrafArch/TrafArch/-/releases/download/(v[0-9A-Za-z.-]{1,128}-[1-9][0-9]{0,9})/latest\.json$',
  );
  static const _invalid = UpdateFailure('下载响应异常，请重新检查更新');
  static const _damaged = UpdateFailure('安装包不完整或校验失败，请重新下载');
  static const _redirects = {301, 302, 303, 307, 308};

  void cancel() {
    if (!_stopped.isCompleted) _stopped.complete();
    _client?.close(force: true);
    unawaited(_reader?.cancel());
  }

  void _check() {
    if (_timedOut) throw TimeoutException('下载超时');
    if (_stopped.isCompleted) throw const UpdateFailure('已取消下载');
  }

  Future<CnbResponse> _get(Uri uri) async {
    final client = _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false;
    final request = await client.getUrl(uri);
    _check();
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final res = await request.close();
    return CnbResponse(
      res.statusCode,
      res,
      location: res.headers.value(HttpHeaders.locationHeader),
      mime: res.headers.contentType?.mimeType,
      encoding: res.headers.value(HttpHeaders.contentEncodingHeader),
      length: res.contentLength < 0 ? null : res.contentLength,
    );
  }

  Uri _redirect(Uri origin, Uri current, String? value) {
    if (value == null ||
        value.isEmpty ||
        RegExp(r'[\s\\\x00-\x1F\x7F]').hasMatch(value)) {
      throw _invalid;
    }
    final authority = RegExp(
      r'^(?:https:)?//([^/?#]*)',
      caseSensitive: false,
    ).firstMatch(value)?.group(1);
    if (authority != null &&
        !RegExp(
          r'^(?:asset\.)?cnb\.cool(?::443)?$',
          caseSensitive: false,
        ).hasMatch(authority)) {
      throw _invalid;
    }
    final next = current.resolve(value);
    if (next.scheme != 'https' ||
        next.userInfo.isNotEmpty ||
        next.hasFragment ||
        next.port != 443) {
      throw _invalid;
    }
    if (next.host == 'asset.cnb.cool') return next;
    if (current.host == 'cnb.cool' && next.host == 'cnb.cool') {
      if (next.path == current.path) return next;
      if (origin.toString() == CnbRelease.latest && _manifestTag == null) {
        final tag = _taggedManifest.firstMatch(next.path)?.group(1);
        if (tag != null) {
          _manifestTag = tag;
          return next;
        }
      }
    }
    throw _invalid;
  }

  Future<CnbResponse> _open(Uri origin) async {
    var uri = origin;
    final seen = <Uri>{};
    while (seen.length <= 3 && seen.add(uri)) {
      _check();
      final response = await Future.any([
        (_request ?? _get)(uri),
        _stopped.future.then<CnbResponse>((_) {
          _check();
          throw _invalid;
        }),
      ]);
      _check();
      if (!_redirects.contains(response.status)) {
        if (response.status == 404 || response.status == 410) {
          throw const UpdateFailure('该版本已不可用，请重新检查更新');
        }
        if (response.status != 200 ||
            (response.encoding?.toLowerCase() ?? 'identity') != 'identity') {
          throw _invalid;
        }
        return response;
      }
      _client?.close(force: true);
      uri = _redirect(origin, uri, response.location);
    }
    throw _invalid;
  }

  Stream<List<int>> _read(Uri uri, int limit, {required bool apk}) async* {
    final timer = Timer(
      apk ? const Duration(minutes: 20) : const Duration(seconds: 30),
      () {
        _timedOut = true;
        cancel();
      },
    );
    try {
      final r = await _open(uri);
      final type = r.mime?.toLowerCase();
      final length = r.length;
      if (type != 'application/octet-stream' &&
          type !=
              (apk
                  ? 'application/vnd.android.package-archive'
                  : 'application/json')) {
        throw _invalid;
      }
      if (length != null && (length > limit || (apk && length != limit))) {
        throw apk ? _damaged : _invalid;
      }
      var count = 0;
      final reader = _reader = StreamIterator(
        r.body.timeout(const Duration(seconds: 30)),
      );
      while (await reader.moveNext()) {
        _check();
        final chunk = reader.current;
        count += chunk.length;
        if (count > limit) throw apk ? _damaged : _invalid;
        yield chunk;
      }
      _check();
      if (count == 0 ||
          (length != null && count != length) ||
          (apk && count != limit)) {
        throw apk ? _damaged : _invalid;
      }
    } finally {
      timer.cancel();
      _client?.close(force: true);
      await _reader?.cancel();
    }
  }

  Future<Uint8List> manifest(Uri uri, int limit) async {
    if (uri.toString() != CnbRelease.latest) throw _invalid;
    final bytes = BytesBuilder(copy: false);
    await for (final block in _read(uri, limit, apk: false)) {
      bytes.add(block);
    }
    final body = bytes.takeBytes();
    if (_manifestTag != null) {
      final parsed = jsonDecode(utf8.decode(body));
      if (parsed is! Map ||
          parsed['app'] is! Map ||
          parsed['app']['tag'] != _manifestTag) {
        throw _invalid;
      }
    }
    return body;
  }

  /// Only an exact match can be renamed from the private temporary file.
  Future<void> download(
    ApkTarget target,
    File destination,
    void Function(int) progress,
  ) async {
    final part = File('${destination.path}.part');
    await part.create(exclusive: true);
    try {
      final writer = await part.open(mode: FileMode.write);
      var count = 0;
      try {
        final chunks = _read(target.uri, target.bytes, apk: true).asyncMap((
          block,
        ) async {
          await writer.writeFrom(block);
          count += block.length;
          _check();
          progress(count);
          return block;
        });
        final actual = await sha256.bind(chunks).single;
        _check();
        if (actual.toString() != target.sha256 ||
            await writer.length() != target.bytes) {
          throw _damaged;
        }
        await writer.flush();
      } finally {
        await writer.close();
      }
      _check();
      await part.rename(destination.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
  }
}
