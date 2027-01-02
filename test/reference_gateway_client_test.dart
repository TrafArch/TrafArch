import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/platform/attestation/reference_gateway_client.dart';

void main() {
  final digest = 'ab' * 32;
  final origin = Uri.parse('https://gateway.example');

  Future<VisualUpdateResult> checkTu(
    HttpClient Function() connect, {
    ReferenceRequestScope? scope,
  }) => VisualUpdateService(
    gateway: ReferenceGatewayClient(
      origin: origin,
      stream: ReferenceUpdateStream.tu,
      clientFactory: connect,
      scope: scope,
    ),
    trustedSpkiBase64: [productionReferenceSigningSpkiBase64],
    readActiveRevision: () async => (revision: 0, sha256: null),
    activate: ({required revision, required sha256, required sqliteBytes}) =>
        throw StateError('unexpected activation'),
  ).update();

  test('清单 200 返回 HTML 时说明响应异常，不重试也不显示正文', () async {
    var attempts = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream != ReferenceUpdateStream.tu) {
        return VisualUpdateResult.upToDate;
      }
      return checkTu(() {
        attempts++;
        return _Transport(_Response(200, utf8.encode('<html>private</html>')));
      });
    });
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(report.first.message, contains('版本清单格式异常'));
    expect(report.first.message, isNot(contains('private')));
    expect(attempts, 1);
  });

  test('手动加入前 TU 已经返回 503，等其他项完成后只补查一次 TU', () async {
    final cuStarted = Completer<void>();
    final finishCu = Completer<void>();
    final calls = <String>[];
    var attempts = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      if (stream == ReferenceUpdateStream.cu) {
        cuStarted.complete();
        await finishCu.future;
      }
      if (stream == ReferenceUpdateStream.tu && ++attempts == 1) {
        return checkTu(() => _Transport(_Response(503, [])));
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    final startup = updates.checkAtStartup();
    await cuStarted.future;
    final manual = updates.checkManually();
    expect(updates.checkManually(), same(manual));
    finishCu.complete();
    final report = await manual;
    await startup;
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'tu']);
    expect(report.map((entry) => entry.stream.wireName), [
      'tu',
      'cu',
      'visuals',
      'bus-tu',
    ]);
    expect(
      report.every((e) => e.status == ReferenceUpdateStatus.upToDate),
      isTrue,
    );
    expect(updates.pendingAutomaticReport, isNull);
  });

  for (final (stream, version) in [
    for (final stream in ReferenceUpdateStream.values)
      (stream, ReferenceGatewayVersion.v1),
    (ReferenceUpdateStream.visuals, ReferenceGatewayVersion.v2),
  ]) {
    final path = stream == ReferenceUpdateStream.busTu ? 'bus-tu' : stream.name;
    test('uses only anonymous GETs for ${version.name}/$path', () async {
      final requests = <_Transport>[];
      final replies = <Object>[
        {'version': 1},
        <int>[0x1f, 0x8b],
      ];
      final gateway = ReferenceGatewayClient(
        origin: origin,
        stream: stream,
        version: version,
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
        '$origin/reference/${version.name}/$path/manifest.json',
        '$origin/reference/${version.name}/$path/blobs/$digest.sqlite.gz',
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

  test('production reference URLs use V2 only for the visual stream', () async {
    for (final stream in ReferenceUpdateStream.values) {
      final requests = <_Transport>[];
      final updater = VisualUpdateService.production(
        stream: stream,
        readActiveRevision: () async => (revision: 0, sha256: null),
        activate: ({
          required revision,
          required sha256,
          required sqliteBytes,
        }) => throw StateError('unexpected activation'),
      );
      await expectLater(
        HttpOverrides.runZoned(
          updater.update,
          createHttpClient: (_) {
            final transport = _Transport(_Response(404, []));
            requests.add(transport);
            return transport;
          },
        ),
        throwsA(isA<VisualUpdateException>()),
      );
      final version = stream == ReferenceUpdateStream.visuals ? 'v2' : 'v1';
      expect(
        requests.single.uri.path,
        '/reference/$version/${stream.wireName}/manifest.json',
      );
    }
  });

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
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.kind,
          'failure',
          ReferenceGatewayIssue.timeout,
        ),
      ),
    );
    expect(transport.closed, isTrue);
  });

  test('终止轮次会释放正在等待的连接，且不会再创建客户端', () async {
    final scope = ReferenceRequestScope();
    final transport = _Transport(null);
    var calls = 0;
    final gateway = ReferenceGatewayClient(
      origin: origin,
      scope: scope,
      clientFactory: () {
        calls++;
        return transport;
      },
    );
    final pending = gateway.fetchManifest();
    await Future<void>.delayed(Duration.zero);
    scope.cancel();
    await expectLater(pending, throwsA(isA<ReferenceGatewayException>()));
    await expectLater(
      gateway.fetchBlob(digest),
      throwsA(isA<ReferenceGatewayException>()),
    );
    expect(transport.closed, isTrue);
    expect(calls, 1);
  });

  testWidgets('整轮补查限时包含退避，超时后迟到的连接不能再发出 GET', (tester) async {
    final first = _Transport(_Response(502, []));
    final lateOpen = _Transport(null)..finishOnClose = false;
    var attempts = 0;
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator.scoped((stream, scope) async {
      calls.add(stream.wireName);
      if (stream == ReferenceUpdateStream.cu) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('unavailable', statusCode: 503),
        );
      }
      if (stream == ReferenceUpdateStream.tu) {
        await checkTu(() => ++attempts == 1 ? first : lateOpen, scope: scope);
      }
      return (
        result: VisualUpdateResult.upToDate,
        revision: 1,
        releaseNotes: null,
      );
    }, stopwatchFactory: tester.binding.clock.stopwatch);
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 7999));
    expect(first.closed, isTrue);
    expect(attempts, 2);
    expect(lateOpen.closed, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(lateOpen.closed, isTrue);
    final report = await pending;
    expect(report.first.message, contains('版本检查超时'));
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'tu']);
    final summary = jsonDecode(updates.diagnostics!)['rounds'].single;
    expect(summary['results']['cu']['retrySkipped'], 'deadline');
    final request = _Request(_Response(200, []));
    lateOpen.pending.complete(request);
    await tester.pump();
    expect(request.sent, isFalse);
    expect(request.aborted, isTrue);
    expect(updates.pendingAutomaticReport, isNull);
  });

  testWidgets('收到部分数据后触发总超时会取消读取并保留进度', (tester) async {
    final cleanup = Completer<void>();
    final body = StreamController<List<int>>(onCancel: () => cleanup.future);
    final response = _Response(200, [])..stream = body.stream;
    final transport = _Transport(response);
    final gateway = ReferenceGatewayClient(
      origin: origin,
      clientFactory: () => transport,
    );
    Object? failure;
    unawaited(
      gateway
          .fetchBlob(digest)
          .then<void>(
            (_) => fail('accepted partial response'),
            onError: (Object e) {
              failure = e;
            },
          ),
    );
    await tester.pump();
    expect(body.hasListener, isTrue);
    body.add([1, 2, 3]);
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(transport.closed, isTrue);
    expect(body.hasListener, isFalse);
    expect(
      failure,
      isA<ReferenceGatewayException>()
          .having((e) => e.kind, 'issue', ReferenceGatewayIssue.timeout)
          .having((e) => e.receivedBytes, 'partial bytes', 3)
          .having((e) => e.statusCode, 'status', 200),
    );
    cleanup.complete();
    unawaited(body.close());
    await tester.pump();
    expect(body.isClosed, isTrue);
  });

  for (final needsBlob in [false, true]) {
    testWidgets('补查时本地校验或启用超过 8 秒，保留剩余网络预算 needsBlob=$needsBlob', (
      tester,
    ) async {
      final local = Completer<void>();
      final started = Completer<void>();
      final paths = <String>[];
      final attempts = <ReferenceUpdateStream, int>{};
      final updates = ReferenceUpdateCoordinator.scoped((stream, scope) async {
        final n = attempts.update(stream, (v) => v + 1, ifAbsent: () => 1);
        final firstFails =
            stream == ReferenceUpdateStream.tu ||
            stream == ReferenceUpdateStream.cu;
        final gateway = ReferenceGatewayClient(
          origin: origin,
          stream: stream,
          scope: scope,
          clientFactory: () {
            paths.add(stream.wireName);
            return _Transport(
              _Response(firstFails && n == 1 ? 503 : 200, utf8.encode('{}')),
            );
          },
        );
        try {
          await gateway.fetchManifest();
          if (stream == ReferenceUpdateStream.tu) {
            started.complete();
            await local.future;
            if (needsBlob) await gateway.fetchBlob(digest);
          }
        } on ReferenceGatewayException catch (e) {
          throw VisualUpdateException(
            VisualUpdateFailure.gateway,
            stage: ReferenceRequestStage.manifest,
            gateway: e,
          );
        }
        return (
          result: VisualUpdateResult.upToDate,
          revision: 1,
          releaseNotes: null,
        );
      }, stopwatchFactory: tester.binding.clock.stopwatch);
      addTearDown(updates.dispose);
      final pending = updates.checkManually();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(started.isCompleted, isTrue);
      await tester.pump(const Duration(seconds: 9));
      local.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final report = await pending;
      expect(paths, [
        'tu',
        'cu',
        'visuals',
        'bus-tu',
        'tu',
        needsBlob ? 'tu' : 'cu',
      ]);
      expect(report.first.status, ReferenceUpdateStatus.upToDate);
      expect(
        report[1].status,
        needsBlob
            ? ReferenceUpdateStatus.failed
            : ReferenceUpdateStatus.upToDate,
      );
      final cu = jsonDecode(
        updates.diagnostics!,
      )['rounds'].single['results']['cu'];
      expect(cu['retries'], needsBlob ? 0 : 1);
      expect(cu['retrySkipped'], needsBlob ? 'limit' : null);
    });
  }

  testWidgets('慢速本地启用不消耗网络预算，两次退避和两次传输合用八秒', (tester) async {
    final firstBody = StreamController<List<int>>();
    final activation = Completer<void>();
    final stalled = _Transport(null);
    final attempts = <ReferenceUpdateStream, int>{};
    final updates = ReferenceUpdateCoordinator.scoped((stream, scope) async {
      final n = attempts.update(stream, (v) => v + 1, ifAbsent: () => 1);
      if (stream == ReferenceUpdateStream.tu ||
          stream == ReferenceUpdateStream.cu) {
        final gateway = ReferenceGatewayClient(
          origin: origin,
          stream: stream,
          scope: scope,
          clientFactory: () {
            if (n == 1) return _Transport(_Response(502, []));
            if (stream == ReferenceUpdateStream.cu) return stalled;
            return _Transport(_Response(200, [])..stream = firstBody.stream);
          },
        );
        try {
          await gateway.fetchManifest();
        } on ReferenceGatewayException catch (error) {
          throw VisualUpdateException(
            VisualUpdateFailure.gateway,
            stage: ReferenceRequestStage.manifest,
            gateway: error,
          );
        }
        await activation.future;
      }
      return (
        result: VisualUpdateResult.upToDate,
        revision: 7,
        releaseNotes: null,
      );
    }, stopwatchFactory: tester.binding.clock.stopwatch);
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(firstBody.hasListener, isTrue);
    firstBody.add(utf8.encode('{}'));
    unawaited(firstBody.close());
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    activation.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 4999));
    expect(attempts[ReferenceUpdateStream.cu], 2);
    expect(stalled.closed, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(stalled.closed, isTrue);
    final report = await pending;
    expect(report.first.status, ReferenceUpdateStatus.upToDate);
    expect(report[1].message, contains('超时'));
  });

  test('清单和后续资料包共用 GET 上限，用尽时不新建连接', () async {
    final scope = ReferenceRequestScope()..limitTo(2);
    addTearDown(scope.cancel);
    var clients = 0;
    final gateway = ReferenceGatewayClient(
      origin: origin,
      scope: scope,
      clientFactory: () {
        clients++;
        return _Transport(_Response(200, utf8.encode('{}')));
      },
    );
    await gateway.fetchManifest();
    await gateway.fetchBlob(digest);
    await expectLater(
      gateway.fetchManifest(),
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.kind,
          'limit',
          ReferenceGatewayIssue.exhausted,
        ),
      ),
    );
    expect(clients, 2);
  });

  test('后台恢复时截止计时器尚未执行也不允许迟到的建连发出请求', () async {
    var expired = false;
    final scope = ReferenceRequestScope()..limitTo(2, expired: () => expired);
    addTearDown(scope.cancel);
    final connecting = _Transport(null)..finishOnClose = false;
    var clients = 0;
    final gateway = ReferenceGatewayClient(
      origin: origin,
      scope: scope,
      clientFactory: () {
        clients++;
        return connecting;
      },
    );
    final pending = gateway.fetchManifest();
    await Future<void>.delayed(Duration.zero);
    expired = true;
    final lateRequest = _Request(_Response(200, utf8.encode('{}')));
    connecting.pending.complete(lateRequest);
    await expectLater(
      pending,
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.kind,
          'kind',
          ReferenceGatewayIssue.timeout,
        ),
      ),
    );
    expect(lateRequest.sent, isFalse);
    expect(lateRequest.aborted, isTrue);
    expect(scope.canRequest, isFalse);
    await expectLater(
      gateway.fetchManifest(),
      throwsA(isA<ReferenceGatewayException>()),
    );
    expect(clients, 1);
  });

  test('截止计时器延迟时丢弃超出期限的正文，不交给后续校验', () async {
    var expired = false;
    final scope = ReferenceRequestScope()..limitTo(1, expired: () => expired);
    addTearDown(scope.cancel);
    final body = StreamController<List<int>>();
    final response = _Response(200, [])..stream = body.stream;
    final gateway = ReferenceGatewayClient(
      origin: origin,
      scope: scope,
      clientFactory: () => _Transport(response),
    );
    final pending = expectLater(
      gateway.fetchBlob(digest),
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.kind,
          'kind',
          ReferenceGatewayIssue.timeout,
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(body.hasListener, isTrue);
    expired = true;
    body.add([1, 2, 3]);
    await body.close();
    await pending;
  });

  test('HTTP 日期的 Retry-After 作为相对等待时间保留', () async {
    final response = _Response(503, []);
    response.headers.set(
      HttpHeaders.retryAfterHeader,
      HttpDate.format(DateTime.now().toUtc().add(const Duration(hours: 1))),
    );
    final gateway = ReferenceGatewayClient(
      origin: origin,
      clientFactory: () => _Transport(response),
    );
    await expectLater(
      gateway.fetchManifest(),
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.retryAfter?.inSeconds,
          'delay',
          inInclusiveRange(3590, 3600),
        ),
      ),
    );
  });

  test('收到限流响应头时恰好到达截止点，保留状态和等待时间但不读正文', () async {
    var expired = false;
    final scope = ReferenceRequestScope()..limitTo(1, expired: () => expired);
    addTearDown(scope.cancel);
    final response = _Response(429, [])..onHeaders = () => expired = true;
    response.headers.set(HttpHeaders.retryAfterHeader, '45');
    final client = _Transport(response);
    final gateway = ReferenceGatewayClient(
      origin: origin,
      scope: scope,
      clientFactory: () => client,
    );
    await expectLater(
      gateway.fetchManifest(),
      throwsA(
        isA<ReferenceGatewayException>()
            .having((e) => e.kind, 'issue', ReferenceGatewayIssue.http)
            .having((e) => e.statusCode, 'status', 429)
            .having((e) => e.retryAfter, 'wait', const Duration(seconds: 45)),
      ),
    );
    expect(client.closed, isTrue);
  });

  test('旧式两位年份按当前世纪解释，不把明天的限流期限当成已到期', () async {
    final future = DateTime.now().toUtc().add(const Duration(days: 1));
    final date = HttpDate.format(future).split(' ');
    final weekday = const [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ][future.weekday - 1];
    final header =
        '$weekday, ${date[1]}-${date[2]}-${date[3].substring(2)} ${date[4]} GMT';
    final response = _Response(429, []);
    response.headers.set(HttpHeaders.retryAfterHeader, header);
    final gateway = ReferenceGatewayClient(
      origin: origin,
      clientFactory: () => _Transport(response),
    );
    await expectLater(
      gateway.fetchManifest(),
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.retryAfter?.inSeconds,
          'delay',
          inInclusiveRange(86390, 86400),
        ),
      ),
    );
  });

  testWidgets('无效日历日期不能绕过 429 冷却，连续两次手动操作只请求一次', (tester) async {
    var requests = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream != ReferenceUpdateStream.tu) {
        return VisualUpdateResult.upToDate;
      }
      return checkTu(() {
        requests++;
        final reply = _Response(429, []);
        reply.headers.set(
          HttpHeaders.retryAfterHeader,
          'Sun, 31 Feb 1994 08:49:37 GMT',
        );
        return _Transport(reply);
      });
    });
    addTearDown(updates.dispose);
    for (var i = 0; i < 2; i++) {
      final pending = updates.checkManually();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final report = await pending;
      expect(report.first.message, contains('频繁'));
    }
    expect(requests, 1);
  });

  test('首次 GET 自身的期限已到时，不让已就绪的 Future 越过超时计时器', () async {
    final gateway = ReferenceGatewayClient(
      origin: origin,
      timeout: Duration.zero,
      clientFactory: () => _Transport(_Response(200, utf8.encode('{}'))),
    );
    await expectLater(
      gateway.fetchManifest(),
      throwsA(
        isA<ReferenceGatewayException>().having(
          (e) => e.kind,
          'expired',
          ReferenceGatewayIssue.timeout,
        ),
      ),
    );
  });

  test('创建连接客户端时的底层异常也要分类并去除主机信息', () async {
    final gateway = ReferenceGatewayClient(
      origin: origin,
      clientFactory: () => throw const SocketException('private-host'),
    );
    await expectLater(
      gateway.fetchManifest(),
      throwsA(
        isA<ReferenceGatewayException>()
            .having((e) => e.kind, 'kind', ReferenceGatewayIssue.connection)
            .having(
              (e) => e.toString(),
              'safe',
              isNot(contains('private-host')),
            ),
      ),
    );
  });

  for (final (error, issue) in [
    (const SocketException('private-host'), ReferenceGatewayIssue.connection),
    (const HandshakeException('private-cert'), ReferenceGatewayIssue.tls),
    for (final message in [
      'Socket closed before request was sent',
      'Read failed',
      'Write failed',
    ])
      (HttpException(message), ReferenceGatewayIssue.interrupted),
    (
      const SocketException(
        'HTTP connection timed out after 0:00:10, host: private',
      ),
      ReferenceGatewayIssue.timeout,
    ),
  ]) {
    test(
      '连接阶段区分 ${issue.name}，移除原始异常 ${error is HttpException ? error.message : ''}',
      () async {
        final transport = _Transport(_Response(200, []))..error = error;
        final gateway = ReferenceGatewayClient(
          origin: origin,
          clientFactory: () => transport,
        );
        await expectLater(
          gateway.fetchManifest(),
          throwsA(
            isA<ReferenceGatewayException>()
                .having((e) => e.kind, 'kind', issue)
                .having((e) => e.statusCode, 'no response', isNull)
                .having(
                  (e) => e.toString(),
                  'sanitized',
                  isNot(contains('private')),
                ),
          ),
        );
        expect(transport.closed, isTrue);
      },
    );
  }

  for (final (status, header, seconds) in [
    (429, '6', 6),
    (503, '0', 0),
    (429, '-1', null),
    (503, 'not-a-time', null),
    (404, '12', null),
    (503, 'Sun, 06 Nov 1994 08:49:37 GMT', 0),
    (429, 'Sunday, 06-Nov-94 08:49:37 GMT', 0),
    (429, 'Sun Nov  6 08:49:37 1994', 0),
    (429, 'Sun Nov 06 08:49:37 1994', 0),
    (429, 'Sun Nov 6 08:49:37 1994', null),
    (429, 'Sunday, 06-Nov-1994 08:49:37 GMT', null),
    (429, 'SUN, 06 NOV 1994 08:49:37 GMT', null),
    (429, 'Sat, 31 Dec 2016 23:59:60 GMT', 0),
    (429, 'Thu, 29 Feb 2024 11:20:30 GMT', 0),
    (429, 'Wed, 06 Nov 1994 08:49:37 GMT', null),
    (429, 'Sun, 06 Nov 1994 08:9:07 GMT', null),
    (429, 'Sun, 31 Feb 1994 08:49:37 GMT', null),
    (429, 'Sun, 06 Nov 1994 99:99:99 GMT', null),
    (429, 'Sun, 06 Nov 1994 08:49:61 GMT', null),
  ]) {
    test('HTTP $status 只提取可用的 Retry-After $header', () async {
      final response = _Response(status, utf8.encode('private-body'));
      response.headers.set(HttpHeaders.retryAfterHeader, header);
      final gateway = ReferenceGatewayClient(
        origin: origin,
        clientFactory: () => _Transport(response),
      );
      await expectLater(
        gateway.fetchManifest(),
        throwsA(
          isA<ReferenceGatewayException>()
              .having((e) => e.kind, 'kind', ReferenceGatewayIssue.http)
              .having((e) => e.statusCode, 'status', status)
              .having((e) => e.retryAfter?.inSeconds, 'seconds', seconds),
        ),
      );
    });
  }

  testWidgets('收到 200 后仅连接中断允许补查，HTTP 分块格式异常不重复请求', (tester) async {
    for (final (message, kind, expected) in [
      ('Failed to parse HTTP, 90 is expected to be a Hex digit', 'response', 1),
      ('Chunk size overflows the integer', 'response', 1),
      ('Connection closed before full body was received', 'interrupted', 2),
    ]) {
      Stream<List<int>> brokenBody() async* {
        yield [123];
        throw HttpException(message, uri: Uri.https('private.example'));
      }

      var calls = 0;
      final updates = ReferenceUpdateCoordinator((stream) async {
        if (stream != ReferenceUpdateStream.tu) {
          return VisualUpdateResult.upToDate;
        }
        return checkTu(() {
          calls++;
          return _Transport(_Response(200, [])..stream = brokenBody());
        });
      });
      addTearDown(updates.dispose);
      final pending = updates.checkManually();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final report = await pending;
      expect(calls, expected, reason: message);
      expect(report.first.message, contains(expected == 1 ? '响应异常' : '接收中断'));
      final text = updates.diagnostics!;
      expect(text, isNot(contains('private.example')));
      final issue = jsonDecode(text)['rounds'].single['failures'].first;
      expect(issue['kind'], kind);
      expect(issue['statusCode'], 200);
      expect(issue['receivedBytes'], 1);
    }
  });

  test('正文中断保留状态码和已收到的字节数，清单与资料包仍然限长', () async {
    final interrupted = _Response(200, [1, 2, 3])..interrupt = true;
    for (final (reply, kind, received) in [
      (interrupted, ReferenceGatewayIssue.interrupted, 3),
      (
        _Response(200, List.filled(65537, 1)),
        ReferenceGatewayIssue.tooLarge,
        0,
      ),
      (_Response(200, [0xff]), ReferenceGatewayIssue.invalidJson, 1),
      (_Response(200, utf8.encode('[]')), ReferenceGatewayIssue.invalidJson, 2),
    ]) {
      final gateway = ReferenceGatewayClient(
        origin: origin,
        clientFactory: () => _Transport(reply),
      );
      await expectLater(
        gateway.fetchManifest(),
        throwsA(
          isA<ReferenceGatewayException>()
              .having((e) => e.kind, 'kind', kind)
              .having((e) => e.statusCode, 'status', 200)
              .having((e) => e.receivedBytes, 'bytes', received)
              .having((e) => e.toString(), 'safe', isNot(contains('private'))),
        ),
      );
    }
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
  bool finishOnClose = true;
  Exception? error;

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (error case final cause?) throw cause;
    this.method = method;
    uri = url;
    final response = this.response;
    if (response == null) return pending.future;
    return request = _Request(response);
  }

  @override
  void close({bool force = false}) {
    closed = force;
    if (response == null && finishOnClose) {
      pending.completeError(const HttpException('Closed'));
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final _Response response;
  final body = <int>[];
  bool sent = false;
  bool aborted = false;
  @override
  void abort([Object? exception, StackTrace? stackTrace]) => aborted = true;
  @override
  final _Headers headers = _Headers();
  @override
  bool followRedirects = true;

  @override
  void add(List<int> data) => body.addAll(data);
  @override
  Future<HttpClientResponse> close() async {
    sent = true;
    response.onHeaders?.call();
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  final values = <String, Object>{};
  @override
  List<String>? operator [](String name) =>
      values[name] == null ? null : [values[name].toString()];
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
  bool interrupt = false;
  void Function()? onHeaders;
  Stream<List<int>>? stream;
  @override
  final _Headers headers = _Headers();
  Stream<List<int>> _body() async* {
    yield bytes;
    if (interrupt) {
      throw const HttpException('Connection closed while receiving data');
    }
  }

  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => (stream ?? _body()).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
