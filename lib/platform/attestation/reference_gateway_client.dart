import 'dart:async';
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

enum ReferenceGatewayVersion {
  v1(1),
  v2(2);

  const ReferenceGatewayVersion(this.schemaVersion);

  final int schemaVersion;
}

/// A single owner can stop all pending GETs when a round ends. A retried
/// manifest may lead to a blob, so count actual requests at the transport.
class ReferenceRequestScope {
  final _active = <Completer<void>>{};
  bool _cancelled = false;
  bool Function()? _expired;
  void Function(bool active)? _onActivity;
  int? _remaining;

  bool get cancelled => _cancelled;
  bool get stopped => cancelled || _expired?.call() == true;
  bool get canRequest => !stopped && _remaining != 0;

  void limitTo(
    int requests, {
    bool Function()? expired,
    void Function(bool active)? onActivity,
  }) {
    if (requests < 0) throw ArgumentError.value(requests, 'requests');
    _remaining = requests;
    _expired = expired;
    _onActivity = onActivity;
  }

  void cancel() {
    _cancelled = true;
    expireRequests();
  }

  /// The network deadline stops GETs but does not cancel local verification
  /// or activation of bytes already accepted before the deadline.
  void expireRequests() {
    _expired = () => true;
    for (final signal in _active) {
      signal.complete();
    }
    if (_active.isNotEmpty) _onActivity?.call(false);
    _active.clear();
    _onActivity = null;
  }

  Completer<void> _take() {
    if (!canRequest) {
      throw const ReferenceGatewayException(
        'Request budget exhausted.',
        kind: ReferenceGatewayIssue.exhausted,
      );
    }
    if (_remaining case final count?) _remaining = count - 1;
    final signal = Completer<void>();
    _active.add(signal);
    if (_active.length == 1) _onActivity?.call(true);
    return signal;
  }

  void _release(Completer<void>? signal) {
    if (_active.remove(signal) && _active.isEmpty) _onActivity?.call(false);
  }
}

/// Fetches reference updates anonymously from one configured HTTPS origin.
/// [clientFactory], when supplied, must create a fresh client.
class ReferenceGatewayClient {
  ReferenceGatewayClient({
    required Uri origin,
    HttpClient Function()? clientFactory,
    this.scope,
    this.timeout = const Duration(seconds: 30),
    this.stream = ReferenceUpdateStream.visuals,
    this.version = ReferenceGatewayVersion.v1,
  }) : _origin = _validateOrigin(origin),
       _clientFactory = clientFactory ?? HttpClient.new {
    if (version == ReferenceGatewayVersion.v2 &&
        stream != ReferenceUpdateStream.visuals) {
      throw ArgumentError('Reference V2 is only available for visuals.');
    }
  }

  final Uri _origin;
  final HttpClient Function() _clientFactory;
  final Duration timeout;
  final ReferenceRequestScope? scope;
  final ReferenceUpdateStream stream;
  final ReferenceGatewayVersion version;

  String get _streamPath =>
      '/reference/v${version.schemaVersion}/${stream.wireName}';

  /// The signed manifest must name exactly this same-origin path.
  String blobPath(String sha256) => '$_streamPath/blobs/$sha256.sqlite.gz';

  Future<Map<String, dynamic>> fetchManifest() => _get(
    '$_streamPath/manifest.json',
    maxBytes: 64 * 1024,
    accept: 'application/json',
    decode: (bytes) {
      final result = jsonDecode(utf8.decode(bytes));
      if (result is Map<String, dynamic>) return result;
      throw const FormatException('Invalid gateway JSON.');
    },
  );

  /// Returns the raw .sqlite.gz bytes. The caller verifies the digest before use.
  Future<Uint8List> fetchBlob(String sha256) {
    _validateDigest(sha256);
    return _get(
      blobPath(sha256),
      maxBytes: stream.maxGzipBytes,
      accept: 'application/gzip, application/octet-stream',
      decode: (bytes) => bytes,
    );
  }

  Future<T> _get<T>(
    String path, {
    required int maxBytes,
    required String accept,
    required T Function(Uint8List) decode,
  }) async {
    final scope = this.scope;
    final cancellation = scope?._take();
    final watch = Stopwatch()..start();
    HttpClient? client;
    int? status;
    var received = 0;
    var finished = false;
    StreamIterator<List<int>>? reader;
    bool stopped() =>
        finished || watch.elapsed >= timeout || scope?.stopped == true;
    ReferenceGatewayException failure(
      ReferenceGatewayIssue kind, {
      Duration? retryAfter,
    }) => ReferenceGatewayException(
      'Gateway request failed.',
      kind: kind,
      statusCode: status,
      elapsed: watch.elapsed,
      receivedBytes: received,
      retryAfter: retryAfter,
    );
    try {
      if (stopped()) throw failure(ReferenceGatewayIssue.timeout);
      final transport = client = _clientFactory();
      transport.connectionTimeout = const Duration(seconds: 10);
      transport.autoUncompress = false;
      Future<Uint8List> read() async {
        final request = await transport.openUrl(
          'GET',
          _origin.replace(path: path),
        );
        // A pending open can finish even after the timeout closed its client.
        if (stopped()) {
          request.abort();
          throw failure(ReferenceGatewayIssue.timeout);
        }
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, accept);
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close();
        // A delivered 429/503 still governs the next attempt, even when
        // the deadline and response headers arrive together.
        status = response.statusCode;
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw failure(
            ReferenceGatewayIssue.http,
            retryAfter: status == 429 || status == 503
                ? _retryAfter(response.headers[HttpHeaders.retryAfterHeader])
                : null,
          );
        }
        if (stopped()) throw failure(ReferenceGatewayIssue.timeout);
        if (response.contentLength > maxBytes) {
          throw failure(ReferenceGatewayIssue.tooLarge);
        }
        final bytes = BytesBuilder(copy: false);
        final chunks = reader = StreamIterator(response);
        while (await chunks.moveNext()) {
          if (stopped()) throw failure(ReferenceGatewayIssue.timeout);
          final chunk = chunks.current;
          received += chunk.length;
          if (received > maxBytes) {
            throw failure(ReferenceGatewayIssue.tooLarge);
          }
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      }

      final body = await Future.any<Uint8List?>([
        read(),
        if (cancellation != null) cancellation.future.then((_) => null),
      ]).timeout(timeout);
      if (body == null || stopped()) {
        throw failure(ReferenceGatewayIssue.timeout);
      }
      try {
        return decode(body);
      } on FormatException {
        // JSON and UTF-8 errors can include response snippets.
        throw _InvalidGatewayJson(status, received, watch.elapsed);
      }
    } on ReferenceGatewayException {
      rethrow;
    } on TimeoutException {
      throw failure(ReferenceGatewayIssue.timeout);
    } on TlsException {
      throw failure(ReferenceGatewayIssue.tls);
    } on SocketException catch (error) {
      // dart:io also signals its connectionTimeout as a SocketException.
      if (error.message.startsWith('HTTP connection timed out') ||
          error.osError?.errorCode == 110) {
        throw failure(ReferenceGatewayIssue.timeout);
      }
      throw failure(
        status == null
            ? ReferenceGatewayIssue.connection
            : ReferenceGatewayIssue.interrupted,
      );
    } on HttpException catch (error) {
      // dart:io can wrap socket errors as HTTP errors before the headers.
      // Malformed chunk framing after a valid 200 is not a connection loss.
      final interrupted =
          error.message.startsWith('Connection closed') ||
          const {
            'Socket closed before request was sent',
            'Read failed',
            'Write failed',
          }.contains(error.message);
      throw failure(
        interrupted
            ? ReferenceGatewayIssue.interrupted
            : ReferenceGatewayIssue.response,
      );
    } on Exception {
      throw failure(ReferenceGatewayIssue.response);
    } finally {
      finished = true;
      // A round-wide Future.any listener would retain every completed blob.
      scope?._release(cancellation);
      client?.close(force: true);
      // Detach the listener immediately. Waiting for transport cleanup could
      // extend the deadline or replace the original sanitized failure.
      reader?.cancel().ignore();
    }
  }

  static Duration? _retryAfter(List<String>? values) {
    if (values == null || values.length != 1) return null;
    final value = values.single.trim();
    if (RegExp(r'^[0-9]+$').hasMatch(value)) {
      // A huge untrusted delta must not overflow into a short delay.
      const max = Duration(days: 36500);
      final seconds = int.tryParse(value);
      if (seconds == null || seconds > max.inSeconds) return max;
      return Duration(seconds: seconds);
    }
    final now = DateTime.now().toUtc();
    final date = _httpDate(value, now);
    if (date == null) return null;
    return date.isBefore(now) ? Duration.zero : date.difference(now);
  }

  static DateTime? _httpDate(String value, DateTime now) {
    // HttpDate.parse treats an RFC 850 year as AD 00xx. Use the sliding
    // century required for two-digit years (RFC 9110, section 5.6.7).
    final shortYear = RegExp(r'-(\d\d) ').firstMatch(value);
    // Do not lose the original syntax when normalizing obsolete dates.
    // asctime uses a fixed-width day, and RFC 850 uses exactly two year digits.
    if (!value.contains(',') && value.length != 24) return null;
    if (value.contains('-') &&
        (shortYear == null || !RegExp(r'^[A-Z][a-z]+, ').hasMatch(value))) {
      return null;
    }
    if (shortYear != null) {
      final latest = now.year + 50;
      final year = latest - (latest - int.parse(shortYear[1]!)) % 100;
      value = value.replaceRange(
        shortYear.start + 1,
        shortYear.end - 1,
        '$year',
      );
    }
    final leap = value.contains(' 23:59:60 ');
    if (leap) value = value.replaceFirst('23:59:60', '23:59:59');
    try {
      var date = HttpDate.parse(value);
      if (shortYear != null &&
          date.isAfter(now.copyWith(year: now.year + 50))) {
        value = value.replaceRange(
          shortYear.start + 1,
          shortYear.start + 5,
          '${date.year - 100}',
        );
        date = HttpDate.parse(value);
      }
      // HttpDate.parse ignores the weekday and normalizes invalid dates.
      // Check all three accepted formats against the canonical UTC value.
      final canonical = switch (value.split(RegExp(r'[, -]+'))) {
        [
          final weekday,
          final day,
          final month,
          final year,
          final time,
          final zone,
        ] =>
          '${weekday.substring(0, 3)}, $day $month $year $time $zone',
        [final weekday, final month, final day, final time, final year] =>
          '$weekday, ${day.padLeft(2, '0')} $month $year $time GMT',
        _ => '',
      };
      if (date.year < 1900 || canonical != HttpDate.format(date)) {
        return null;
      }
      return leap ? date.add(const Duration(seconds: 1)) : date;
    } catch (_) {
      return null;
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

enum ReferenceGatewayIssue {
  connection,
  tls,
  timeout,
  interrupted,
  http,
  response,
  invalidJson,
  tooLarge,
  exhausted,
}

class ReferenceGatewayException implements Exception {
  const ReferenceGatewayException(
    this.message, {
    this.statusCode,
    ReferenceGatewayIssue? kind,
    this.receivedBytes = 0,
    this.elapsed = Duration.zero,
    this.retryAfter,
  }) : kind =
           kind ??
           (statusCode == null
               ? ReferenceGatewayIssue.response
               : ReferenceGatewayIssue.http);

  final String message;
  final int? statusCode;
  final ReferenceGatewayIssue kind;
  final int receivedBytes;
  final Duration elapsed;
  final Duration? retryAfter;

  @override
  String toString() => statusCode == null ? message : '$message ($statusCode)';
}

// Preserve the existing FormatException contract for direct gateway callers.
class _InvalidGatewayJson extends ReferenceGatewayException
    implements FormatException {
  const _InvalidGatewayJson(int? statusCode, int bytes, Duration elapsed)
    : super(
        'Invalid gateway JSON.',
        kind: ReferenceGatewayIssue.invalidJson,
        statusCode: statusCode,
        receivedBytes: bytes,
        elapsed: elapsed,
      );

  @override
  Object? get source => null;
  @override
  int? get offset => null;
}
