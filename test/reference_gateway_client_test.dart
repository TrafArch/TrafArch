import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/attestation/reference_gateway_client.dart';

void main() {
  final digest = 'ab' * 32;
  final origin = Uri.parse('https://gateway.example');

  for (final stream in ReferenceUpdateStream.values) {
    final path = stream == ReferenceUpdateStream.busTu ? 'bus-tu' : stream.name;
    test('uses only anonymous GETs for $path', () async {
      final requests = <_Transport>[];
      final replies = <Object>[
        {'version': 1},
        <int>[0x1f, 0x8b],
      ];
      final gateway = ReferenceGatewayClient(
        origin: origin,
        stream: stream,
        clientFactory: () {
          final reply = replies[requests.length];
          final client = _Transport(
            _Response(
              200,
              reply is List<int> ? reply : utf8.encode(jsonEncode(reply)),
            ),
          );
          requests.add(client);
          return client;
        },
      );
      expect(await gateway.fetchManifest(), {'version': 1});
      expect(await gateway.fetchBlob(digest), [0x1f, 0x8b]);

      expect(requests.map((request) => request.method), ['GET', 'GET']);
      expect(requests.map((request) => request.uri.toString()), [
        '$origin/reference/v1/$path/manifest.json',
        '$origin/reference/v1/$path/blobs/$digest.sqlite.gz',
      ]);
      expect(requests[0].request.headers.values, {
        HttpHeaders.acceptHeader: 'application/json',
        HttpHeaders.acceptEncodingHeader: 'identity',
      });
      expect(requests[1].request.headers.values, {
        HttpHeaders.acceptHeader: 'application/gzip, application/octet-stream',
        HttpHeaders.acceptEncodingHeader: 'identity',
      });
      expect(requests.map((r) => r.request.body), [isEmpty, isEmpty]);
      expect(
        requests.every(
          (r) => r.closed && !r.request.followRedirects && !r.autoUncompress,
        ),
        isTrue,
      );
    });
  }

  test(
    'rejects redirects, redacts response text, and closes connections',
    () async {
      final transport = _Transport(
        _Response(302, utf8.encode('private-response')),
      );
      final gateway = ReferenceGatewayClient(
        origin: origin,
        clientFactory: () => transport,
      );
      await expectLater(
        gateway.fetchManifest(),
        throwsA(
          isA<ReferenceGatewayException>()
              .having((e) => e.statusCode, 'status', 302)
              .having(
                (e) => e.toString(),
                'description',
                isNot(contains('private-response')),
              ),
        ),
      );
      expect(transport.request.followRedirects, isFalse);
      expect(transport.closed, isTrue);
    },
  );

  test('closes a stalled request when the deadline expires', () async {
    final transport = _Transport(null);
    final gateway = ReferenceGatewayClient(
      origin: origin,
      clientFactory: () => transport,
      timeout: const Duration(milliseconds: 10),
    );
    await expectLater(
      gateway.fetchManifest(),
      throwsA(isA<ReferenceGatewayException>()),
    );
    expect(transport.closed, isTrue);
  });

  test(
    'rejects unsafe origins and digest paths before opening a connection',
    () {
      expect(
        () =>
            ReferenceGatewayClient(origin: Uri.parse('http://gateway.example')),
        throwsArgumentError,
      );
      final gateway = ReferenceGatewayClient(
        origin: origin,
        clientFactory: () => throw StateError('no connection'),
      );
      expect(() => gateway.fetchBlob('../blob'), throwsArgumentError);
    },
  );
}

class _Transport implements HttpClient {
  _Transport(this.response);
  final _Response? response;
  final pending = Completer<HttpClientRequest>();
  late _Request request;
  late String method;
  late Uri uri;
  bool closed = false;

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    this.method = method;
    uri = url;
    final response = this.response;
    if (response == null) return pending.future;
    return request = _Request(response);
  }

  @override
  void close({bool force = false}) {
    closed = force;
    if (response == null) pending.completeError(const HttpException('Closed'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final _Response response;
  final body = <int>[];
  @override
  final _Headers headers = _Headers();
  @override
  bool followRedirects = true;

  @override
  void add(List<int> data) => body.addAll(data);
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  final values = <String, Object>{};
  @override
  ContentType? contentType;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) =>
      values[name] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, this.bytes);
  @override
  final int statusCode;
  final List<int> bytes;
  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
