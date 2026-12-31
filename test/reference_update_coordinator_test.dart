import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';

void main() {
  const transient = VisualUpdateException(
    VisualUpdateFailure.gateway,
    stage: ReferenceRequestStage.manifest,
    gateway: ReferenceGatewayException('private', statusCode: 503),
  );

  testWidgets('首次手动检查串行完成再退避，补查每项一次、每轮最多两个', (tester) async {
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      throw transient;
    });
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu']);
    await tester.pump(const Duration(milliseconds: 299));
    expect(calls, hasLength(4));
    await tester.pump(const Duration(seconds: 2));
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'tu', 'cu']);
    final report = await pending;
    expect(
      report.every((e) => e.status == ReferenceUpdateStatus.failed),
      isTrue,
    );
    expect(report.first.message, contains('503'));
    expect(report.last.message, contains('稍后重试'));
    final summary = jsonDecode(updates.diagnostics!)['rounds'].single;
    expect(summary['results']['visuals']['retrySkipped'], 'limit');
    expect(summary['results']['bus-tu']['retries'], 0);
  });

  testWidgets('长时间限流不会挡住可先恢复的资料项，展示顺序不变', (tester) async {
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      if (calls.length == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException(
            'limited',
            statusCode: 429,
            retryAfter: Duration(seconds: 7),
          ),
        );
      }
      if (calls.length == 2) throw transient;
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 810));
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'cu']);
    await tester.pump(const Duration(seconds: 6));
    expect(calls, hasLength(5));
    await tester.pump(const Duration(milliseconds: 1180));
    expect(calls.last, 'tu');
    final report = await pending;
    expect(report.map((e) => e.title), ['TU', 'CU', '视觉库', '公交库']);
    expect(
      report.every((e) => e.status == ReferenceUpdateStatus.upToDate),
      isTrue,
    );
  });

  testWidgets('站点补查恢复另一库时，最终提示和诊断以恢复后的本地状态为准', (tester) async {
    var recovered = false;
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        calls.add(stream.wireName);
        if (stream == ReferenceUpdateStream.tu) {
          if (calls.length == 1) throw transient;
          recovered = true;
        }
        if (stream == ReferenceUpdateStream.cu) {
          throw const VisualUpdateException(
            VisualUpdateFailure.gateway,
            stage: ReferenceRequestStage.manifest,
            gateway: ReferenceGatewayException('forbidden', statusCode: 403),
          );
        }
        return (
          result: VisualUpdateResult.upToDate,
          revision: 7,
          releaseNotes: null,
        );
      },
      readCache: (_) async => (revision: 7, sha256: null, available: recovered),
    );
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final report = await pending;
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'tu']);
    expect(report[1].status, ReferenceUpdateStatus.failed);
    expect(report[1].message, contains('403'));
    expect(report[1].message, contains('保留现有资料'));
    expect(report[1].available, isTrue);
    final summary = jsonDecode(updates.diagnostics!)['rounds'].single;
    expect(summary['results']['cu']['available'], isTrue);
    expect(summary['results']['cu']['retries'], 0);
  });

  testWidgets('启动检查结束前仍在读取缓存状态时加入也能补查', (tester) async {
    var attempts = 0;
    final cache = Completer<CachedReferenceRevision>();
    var reading = false;
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        if (stream == ReferenceUpdateStream.busTu && ++attempts == 1) {
          throw transient;
        }
        return (
          result: VisualUpdateResult.upToDate,
          revision: 7,
          releaseNotes: null,
        );
      },
      readCache: (_) {
        reading = true;
        return cache.future;
      },
    );
    addTearDown(updates.dispose);
    final startup = updates.checkAtStartup();
    await tester.pump();
    expect(reading, isTrue);
    final pending = updates.checkManually();
    cache.complete((revision: 7, sha256: null, available: true));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect((await pending).last.status, ReferenceUpdateStatus.upToDate);
    await startup;
    expect(attempts, 2);
  });

  test('首检均失败，汇总时 CU 恢复了 TU，两个站点库的状态都反映最终可用性', () async {
    final checks = <String>[];
    final cacheReads = <String>[];
    var tuAvailable = false;
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        checks.add(stream.wireName);
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('unavailable', statusCode: 403),
        );
      },
      readCache: (stream) async {
        cacheReads.add(stream.wireName);
        if (stream == ReferenceUpdateStream.cu) tuAvailable = true;
        return (
          revision: 1,
          sha256: null,
          available:
              stream == ReferenceUpdateStream.cu ||
              (stream == ReferenceUpdateStream.tu && tuAvailable),
        );
      },
    );
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(report.map((e) => e.available), [true, true, false, false]);
    expect(report.first.message, contains('保留现有资料'));
    expect(checks, ['tu', 'cu', 'visuals', 'bus-tu']);
    expect(cacheReads.where((s) => s == 'bus-tu'), hasLength(1));
    expect(cacheReads.where((s) => s == 'visuals'), hasLength(1));
    expect(cacheReads.length, lessThanOrEqualTo(5));
    expect(
      jsonDecode(
        updates.diagnostics!,
      )['rounds'].single['results']['tu']['available'],
      isTrue,
    );
  });

  for (final snapshotError in [false, true]) {
    test('稳定缺包时不反复读目录，快照故障不影响其他报告 snapshotError=$snapshotError', () async {
      final reads = <String>[];
      final updates = ReferenceUpdateCoordinator.withDetails(
        (_) async => throw const VisualUpdateException(
          VisualUpdateFailure.invalidManifest,
        ),
        readCache: (stream) async {
          reads.add(stream.wireName);
          return (revision: 0, sha256: null, available: false);
        },
        loadedStationRevision: (protocol) {
          if (protocol == 'TU' && snapshotError) {
            throw StateError('private-path');
          }
          return protocol == 'CU' ? 7 : null;
        },
      );
      addTearDown(updates.dispose);
      final report = await updates.checkManually();
      expect(report.map((entry) => entry.available), [
        false,
        true,
        false,
        false,
      ]);
      expect(reads, ['tu', 'cu', 'visuals', 'bus-tu']);
      expect(updates.diagnostics, isNot(contains('private-path')));
    });
  }

  testWidgets('启动轮已结束，手动检查在短冷却结束后重新取清单', (tester) async {
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      if (calls.length == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.blob,
          gateway: ReferenceGatewayException(
            'busy',
            statusCode: 503,
            retryAfter: Duration(seconds: 2),
          ),
        );
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'cu', 'visuals', 'bus-tu']);
    await tester.pump(const Duration(milliseconds: 600));
    expect(calls, hasLength(8));
    expect(calls.last, 'tu');
    expect((await pending).first.status, ReferenceUpdateStatus.upToDate);
    final detail = jsonDecode(updates.diagnostics!)['rounds'].last;
    expect(detail['failures'].single['deferred'], isTrue);
    expect(detail['results']['tu']['retrySkipped'], isNull);
  });

  test('纯启动不追加请求，下一轮独立手动刷新重新检查所有资料', () async {
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      if (calls.length == 1) throw transient;
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    expect(updates.pendingAutomaticReport, isNull);
    expect(calls, hasLength(4));
    final report = await updates.checkManually();
    expect(
      report.every((e) => e.status == ReferenceUpdateStatus.upToDate),
      isTrue,
    );
    expect(calls, [
      'tu',
      'cu',
      'visuals',
      'bus-tu',
      'tu',
      'cu',
      'visuals',
      'bus-tu',
    ]);
  });

  testWidgets('退避期间释放协调器，立即结束且不会补查', (tester) async {
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      if (stream == ReferenceUpdateStream.tu) throw transient;
      return VisualUpdateResult.upToDate;
    });
    final pending = updates.checkManually();
    await tester.pump();
    expect(updates.retrying, isTrue);
    updates.dispose();
    await tester.pump();
    await pending;
    await tester.pump(const Duration(seconds: 10));
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu']);
    expect(updates.diagnostics, isNull);
  });

  for (final (code, wait) in [(429, 9), (503, 120), (429, null)]) {
    test('HTTP $code 的等待时间 $wait 不在预算内，重复点击不会绕过冷却', () async {
      final calls = <String>[];
      final updates = ReferenceUpdateCoordinator((stream) async {
        calls.add(stream.wireName);
        if (stream == ReferenceUpdateStream.tu) {
          throw VisualUpdateException(
            VisualUpdateFailure.gateway,
            stage: ReferenceRequestStage.manifest,
            gateway: ReferenceGatewayException(
              'private',
              statusCode: code,
              retryAfter: wait == null ? null : Duration(seconds: wait),
            ),
          );
        }
        return VisualUpdateResult.upToDate;
      });
      addTearDown(updates.dispose);
      for (var i = 0; i < 2; i++) {
        final report = await updates.checkManually();
        expect(report.first.message, contains(code == 429 ? '频繁' : '503'));
        expect(report.first.message, contains('稍后重试'));
        if (i == 1) expect(report.first.message, contains('暂未发送'));
        final summary = jsonDecode(updates.diagnostics!)['rounds'].last;
        expect(
          summary['results']['tu']['retrySkipped'],
          i == 1 || wait == null ? 'cooldown' : 'retryAfter',
        );
        expect(
          report
              .skip(1)
              .every((e) => e.status == ReferenceUpdateStatus.upToDate),
          isTrue,
        );
      }
      expect(calls.where((e) => e == 'tu'), hasLength(1));
      expect(calls, hasLength(7));
    });
  }

  testWidgets('所有补查都超出等待预算时不把最后一项误报成补查中', (tester) async {
    final gate = Completer<CachedReferenceRevision>();
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      if (stream == ReferenceUpdateStream.tu) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException(
            'limited',
            statusCode: 429,
            retryAfter: Duration(seconds: 60),
          ),
        );
      }
      return (
        result: VisualUpdateResult.upToDate,
        revision: 1,
        releaseNotes: null,
      );
    }, readCache: (_) => gate.future);
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    final retrying = updates.retrying;
    gate.complete((revision: 1, sha256: null, available: true));
    await tester.pump();
    await pending;
    expect(retrying, isFalse);
  });

  testWidgets('短 Retry-After 按服务端指示等待，恢复后保留脱敏诊断', (tester) async {
    var attempts = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream == ReferenceUpdateStream.cu && ++attempts == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException(
            'https://private.example/?token=secret',
            statusCode: 429,
            retryAfter: Duration(seconds: 2),
            elapsed: Duration(milliseconds: 45),
            receivedBytes: 7,
          ),
        );
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    expect(attempts, 1);
    await tester.pump(const Duration(milliseconds: 600));
    final report = await pending;
    expect(report[1].status, ReferenceUpdateStatus.upToDate);
    expect(attempts, 2);
    final text = updates.diagnostics!;
    expect(text, isNot(contains('private')));
    expect(text, isNot(contains('secret')));
    final detail = jsonDecode(text)['rounds'].last;
    expect(detail['source'], 'manual');
    final failure = detail['failures'].single;
    expect(failure['stream'], 'cu');
    expect(failure['stage'], 'manifest');
    expect(failure['statusCode'], 429);
    expect(failure['elapsedMs'], 45);
    expect(failure['receivedBytes'], 7);
    expect(failure['retryAfterMs'], 2000);
    expect(detail['results']['cu']['retries'], 1);
    expect(detail['results']['cu']['status'], 'upToDate');
    expect(detail['results']['cu']['available'], isTrue);
    await updates.checkManually();
    expect(updates.diagnostics, isNotNull);
    await updates.checkManually();
    expect(updates.diagnostics, isNull);
  });

  testWidgets('限流时钟持续运行，前一项的本地处理可以跨过另一项的冷却截止点', (tester) async {
    final calls = <String>[];
    final local = Completer<void>();
    final updates = ReferenceUpdateCoordinator.scoped((stream, scope) async {
      calls.add(stream.wireName);
      if (calls.length == 1) throw transient;
      if (calls.length == 2) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException(
            'rate limit',
            statusCode: 429,
            retryAfter: Duration(seconds: 6),
          ),
        );
      }
      if (calls.length == 5) await local.future;
      return (
        result: VisualUpdateResult.upToDate,
        revision: 7,
        releaseNotes: null,
      );
    }, stopwatchFactory: tester.binding.clock.stopwatch);
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(seconds: 7));
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'tu']);
    local.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 801));
    expect(calls.last, 'cu');
    expect((await pending)[1].status, ReferenceUpdateStatus.upToDate);
  });

  testWidgets('跨轮限流从原始 429 开始计时，反复点击不会延长或缩短冷却', (tester) async {
    var tuCalls = 0;
    final updates = ReferenceUpdateCoordinator.scoped((stream, scope) async {
      if (stream == ReferenceUpdateStream.tu && ++tuCalls == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('limited', statusCode: 429),
        );
      }
      return (
        result: VisualUpdateResult.upToDate,
        revision: 7,
        releaseNotes: null,
      );
    }, stopwatchFactory: tester.binding.clock.stopwatch);
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    await tester.pump(const Duration(seconds: 20));
    final tooEarly = await updates.checkManually();
    expect(tooEarly.first.message, contains('暂未发送'));
    expect(tuCalls, 1);
    await tester.pump(const Duration(seconds: 5));
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 4999));
    expect(tuCalls, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(tuCalls, 2);
    expect((await pending).first.status, ReferenceUpdateStatus.upToDate);
  });

  test('正在下载的资料包总超时、证书和格式错误均不自动重发', () async {
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        calls.add(stream.wireName);
        final kind = switch (stream) {
          ReferenceUpdateStream.tu => ReferenceGatewayIssue.timeout,
          ReferenceUpdateStream.cu => ReferenceGatewayIssue.tls,
          ReferenceUpdateStream.visuals => ReferenceGatewayIssue.invalidJson,
          ReferenceUpdateStream.busTu => ReferenceGatewayIssue.tooLarge,
        };
        throw VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: stream == ReferenceUpdateStream.tu
              ? ReferenceRequestStage.blob
              : ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException(
            'private',
            kind: kind,
            receivedBytes: 32,
          ),
        );
      },
      readCache: (stream) async => (
        revision: 7,
        sha256: 'do-not-log',
        available: stream != ReferenceUpdateStream.cu,
      ),
    );
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(calls, hasLength(4));
    expect(report.first.message, contains('资料包下载超时'));
    expect(report.first.message, contains('保留现有资料'));
    expect(report[1].message, contains('安全连接失败'));
    expect(report[1].message, contains('暂无可用资料'));
    expect(report[2].message, contains('版本清单格式异常'));
    expect(report.last.message, contains('大小限制'));
    expect(updates.diagnostics, isNot(contains('do-not-log')));
  });

  test('手动检查先开始，启动检查稍后加入也不误报为接续启动检查', () async {
    final updates = ReferenceUpdateCoordinator(
      (_) async => throw const VisualUpdateException(
        VisualUpdateFailure.invalidManifest,
      ),
    );
    addTearDown(updates.dispose);
    final report = updates.checkManually();
    await updates.checkAtStartup();
    await report;
    expect(
      jsonDecode(updates.diagnostics!)['rounds'].single['source'],
      'manual',
    );
  });

  for (final finished in [false, true]) {
    test('迟到的启动检查不抢占手动更新结果，手动已完成=$finished', () async {
      final release = Completer<void>();
      final started = Completer<void>();
      final calls = <String>[];
      final updates = ReferenceUpdateCoordinator((stream) async {
        calls.add(stream.wireName);
        if (calls.length == 1) {
          started.complete();
          await release.future;
          return VisualUpdateResult.updated;
        }
        if (stream == ReferenceUpdateStream.cu) {
          throw const VisualUpdateException(
            VisualUpdateFailure.invalidManifest,
          );
        }
        return VisualUpdateResult.upToDate;
      });
      addTearDown(updates.dispose);
      final owner = Object();
      updates.beginManualPresentation(owner);
      final manual = updates.checkManually();
      await started.future;
      updates.endManualPresentation(owner);
      if (finished) {
        release.complete();
        await manual;
      }
      final startup = updates.checkAtStartup();
      if (!finished) release.complete();
      await startup;
      final report = await manual;
      expect(calls, ['tu', 'cu', 'visuals', 'bus-tu']);
      expect(updates.pendingAutomaticReport, isNull);
      expect(await updates.pendingManualCheck, same(report));
      expect(updates.canCopyDiagnostics, isTrue);
      expect(
        jsonDecode(updates.diagnostics!)['rounds'].single['source'],
        'manual',
      );
      await updates.checkManually();
      expect(calls, hasLength(8));
    });
  }

  testWidgets('补查时遇到限流，准确区分已尝试的补查和下一轮的冷却', (tester) async {
    var attempts = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream != ReferenceUpdateStream.tu) {
        return VisualUpdateResult.upToDate;
      }
      if (++attempts == 1) throw transient;
      throw const VisualUpdateException(
        VisualUpdateFailure.gateway,
        stage: ReferenceRequestStage.manifest,
        gateway: ReferenceGatewayException('rate limited', statusCode: 429),
      );
    });
    addTearDown(updates.dispose);
    final pending = updates.checkManually();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await pending;
    await updates.checkManually();
    final rounds = jsonDecode(updates.diagnostics!)['rounds'];
    final first = rounds.first['results']['tu'];
    final second = rounds.last['results']['tu'];
    expect(first['retries'], 1);
    expect(first['retrySkipped'], isNull);
    expect(second['retries'], 0);
    expect(second['retrySkipped'], 'cooldown');
    expect(attempts, 2);
  });

  testWidgets('只补查临时网络错误和允许的 HTTP 状态，保留成功项和发布说明', (tester) async {
    final notes = ReferenceReleaseNotes(
      summary: 'private notes',
      items: const [],
    );
    for (final (issue, status, shouldRetry) in [
      (ReferenceGatewayIssue.connection, null, true),
      (ReferenceGatewayIssue.timeout, null, true),
      (ReferenceGatewayIssue.interrupted, 200, true),
      for (final code in [408, 502, 503, 504])
        (ReferenceGatewayIssue.http, code, true),
      for (final code in [302, 304, 401, 403, 404, 500])
        (ReferenceGatewayIssue.http, code, false),
    ]) {
      final calls = <String>[];
      final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
        calls.add(stream.wireName);
        if (stream == ReferenceUpdateStream.cu && calls.length == 2) {
          throw VisualUpdateException(
            VisualUpdateFailure.gateway,
            stage: ReferenceRequestStage.manifest,
            gateway: ReferenceGatewayException(
              'private details',
              kind: issue,
              statusCode: status,
            ),
          );
        }
        final tu = stream == ReferenceUpdateStream.tu;
        return (
          result: tu ? VisualUpdateResult.updated : VisualUpdateResult.upToDate,
          revision: 13,
          releaseNotes: tu ? notes : null,
        );
      });
      addTearDown(updates.dispose);
      final pending = updates.checkManually();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 801));
      expect(calls, [
        'tu',
        'cu',
        'visuals',
        'bus-tu',
        if (shouldRetry) 'cu',
      ], reason: '$issue $status');
      final result = await pending;
      expect(result.first.releaseNotes, same(notes));
      expect(
        result[1].status,
        shouldRetry
            ? ReferenceUpdateStatus.upToDate
            : ReferenceUpdateStatus.failed,
      );
      expect(updates.diagnostics, isNot(contains('private')));
    }
  });

  test(
    'startup and manual share one round; a failed stream does not stop it',
    () async {
      final ready = Completer<void>();
      final calls = <ReferenceUpdateStream>[];
      const order = [
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.cu,
        ReferenceUpdateStream.visuals,
        ReferenceUpdateStream.busTu,
      ];
      final updates = ReferenceUpdateCoordinator((stream) async {
        calls.add(stream);
        return switch (stream) {
          ReferenceUpdateStream.tu => throw const VisualUpdateException(
            VisualUpdateFailure.gateway,
          ),
          ReferenceUpdateStream.cu => VisualUpdateResult.upToDate,
          ReferenceUpdateStream.visuals => VisualUpdateResult.updated,
          ReferenceUpdateStream.busTu => VisualUpdateResult.upToDate,
        };
      }, prepare: () => ready.future);
      addTearDown(updates.dispose);

      final startup = updates.checkAtStartup();
      final manual = updates.check();
      expect(updates.check(), same(manual));
      await Future<void>.delayed(Duration.zero);
      expect(calls, isEmpty);
      ready.complete();
      final report = await manual;
      expect(report.map((entry) => entry.message), [
        'TU：更新服务暂不可用',
        'CU：已是最新',
        '视觉库：已更新',
        '公交库：已是最新',
      ]);
      await startup;
      expect(updates.pendingAutomaticReport, same(report));
      expect(report.map((entry) => entry.status), [
        ReferenceUpdateStatus.failed,
        ReferenceUpdateStatus.upToDate,
        ReferenceUpdateStatus.updated,
        ReferenceUpdateStatus.upToDate,
      ]);
      updates.acknowledgeAutomaticReport(List.of(report));
      expect(updates.pendingAutomaticReport, same(report));
      updates.acknowledgeAutomaticReport(report);
      await updates.checkAtStartup();
      expect(updates.pendingAutomaticReport, isNull);
      expect(calls, order);
      await updates.check();
      expect(calls, [...order, ...order]);
    },
  );

  for (final displayed in [false, true]) {
    test(
      'manual visibility controls suppression of automatic result: $displayed',
      () async {
        final updates = ReferenceUpdateCoordinator(
          (_) async => VisualUpdateResult.updated,
        );
        addTearDown(updates.dispose);
        final startup = updates.checkAtStartup();
        final owner = Object();
        updates.beginManualPresentation(owner);
        final report = await updates.check();
        await startup;
        expect(updates.pendingAutomaticReport, isNull);
        updates.endManualPresentation(
          owner,
          displayed: displayed ? report : null,
        );
        expect(
          updates.pendingAutomaticReport,
          displayed ? isNull : same(report),
        );
      },
    );
  }

  test('startup stays silent unless a stream was actually updated', () async {
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream == ReferenceUpdateStream.tu) {
        throw const VisualUpdateException(VisualUpdateFailure.gateway);
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    expect(updates.pendingAutomaticReport, isNull);
  });

  test('successful TU is available while CU is still running', () async {
    final cuStarted = Completer<void>();
    final finishCu = Completer<void>();
    final installed = <ReferenceUpdateStream>{};
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        if (stream == ReferenceUpdateStream.cu) {
          cuStarted.complete();
          await finishCu.future;
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        if (stream == ReferenceUpdateStream.visuals) {
          throw const VisualUpdateException(
            VisualUpdateFailure.invalidDownload,
          );
        }
        if (stream == ReferenceUpdateStream.busTu) {
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        installed.add(stream);
        return (
          result: VisualUpdateResult.updated,
          revision: 1,
          releaseNotes: null,
        );
      },
      readCache: (stream) async => (
        revision: installed.contains(stream) ? 1 : 0,
        sha256: null,
        available:
            installed.contains(stream) ||
            stream == ReferenceUpdateStream.visuals,
      ),
    );
    addTearDown(updates.dispose);
    final startup = updates.checkAtStartup();
    await cuStarted.future;
    expect(installed, {ReferenceUpdateStream.tu});
    expect(updates.pendingAutomaticReport, isNull);
    finishCu.complete();
    await startup;
    final report = updates.pendingAutomaticReport!;
    expect(report.map((entry) => entry.available), [true, false, true, false]);
    expect(report[1].message, contains('暂无可用资料'));
    expect(report[2].message, contains('保留现有资料'));
    expect(report[3].message, '公交库：更新服务暂不可用，暂无可用资料');
  });

  test('等待展示的启动报告在手动重试后移除已恢复的失败提示，保留有效更新说明', () async {
    var startup = true;
    final notes = ReferenceReleaseNotes(summary: '调整站点名称', items: const []);
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        if (stream == ReferenceUpdateStream.visuals ||
            startup && stream == ReferenceUpdateStream.cu) {
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        final installed = startup && stream == ReferenceUpdateStream.tu;
        return (
          result: installed
              ? VisualUpdateResult.updated
              : VisualUpdateResult.upToDate,
          revision: 7,
          releaseNotes: installed ? notes : null,
        );
      },
      readCache: (stream) async => (
        revision: 7,
        sha256: null,
        available: startup && stream == ReferenceUpdateStream.visuals,
      ),
    );
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    final original = updates.pendingAutomaticReport!;
    expect(original[1].message, contains('暂无可用资料'));
    expect(original[2].available, isTrue);
    startup = false;
    final owner = Object();
    updates.beginManualPresentation(owner);
    final manual = await updates.checkManually();
    expect(manual[1].status, ReferenceUpdateStatus.upToDate);
    updates.endManualPresentation(owner, displayed: manual);
    final pending = updates.pendingAutomaticReport!;
    expect(pending.first.releaseNotes, same(notes));
    final failures = pending.where(
      (entry) => entry.status == ReferenceUpdateStatus.failed,
    );
    expect(failures.map((entry) => entry.stream), [
      ReferenceUpdateStream.visuals,
    ]);
    expect(failures.single.available, isFalse);
    updates.acknowledgeAutomaticReport(original);
    expect(updates.pendingAutomaticReport, same(pending));
  });

  test('等待展示的启动报告不再把手动复查时已无法使用的公交库报为已更新', () async {
    var missing = false;
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      final bus = stream == ReferenceUpdateStream.busTu;
      if (bus && missing) {
        throw const VisualUpdateException(VisualUpdateFailure.gateway);
      }
      return (
        result: bus ? VisualUpdateResult.updated : VisualUpdateResult.upToDate,
        revision: 1,
        releaseNotes: null,
      );
    }, readCache: (_) async => (revision: 1, sha256: null, available: false));
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    expect(updates.pendingAutomaticReport, isNotNull);
    missing = true;
    final manual = await updates.checkManually();
    expect(manual.last.available, isFalse);
    expect(updates.pendingAutomaticReport, isNull);
  });

  for (final failed in [false, true]) {
    test('待展示的自动更新说明只保留仍在使用的发布序号，手动请求失败=$failed', () async {
      var startup = true;
      final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
        final tu = stream == ReferenceUpdateStream.tu;
        final installed = startup && (tu || stream == ReferenceUpdateStream.cu);
        if (!startup && tu && failed) {
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        return (
          result: installed
              ? VisualUpdateResult.updated
              : VisualUpdateResult.upToDate,
          revision: tu && !startup ? 14 : 13,
          releaseNotes: installed
              ? ReferenceReleaseNotes(summary: stream.wireName, items: const [])
              : null,
        );
      }, readCache: (_) async => (revision: 14, sha256: null, available: true));
      addTearDown(updates.dispose);
      await updates.checkAtStartup();
      final old = updates.pendingAutomaticReport!;
      expect(old.first.releaseNotes?.summary, 'tu');
      startup = false;
      final manual = await updates.checkManually();
      if (failed) expect(manual.first.revision, isNull);
      final queued = updates.pendingAutomaticReport!;
      final installed = queued.where(
        (e) => e.status == ReferenceUpdateStatus.updated,
      );
      expect(installed.map((e) => e.stream), [ReferenceUpdateStream.cu]);
      expect(installed.single.releaseNotes?.summary, 'cu');
      updates.acknowledgeAutomaticReport(old);
      expect(updates.pendingAutomaticReport, same(queued));
    });
  }

  test('disposing the app stops remaining streams', () async {
    final entered = Completer<void>();
    final pending = Completer<VisualUpdateResult>();
    final calls = <ReferenceUpdateStream>[];
    final updates = ReferenceUpdateCoordinator((stream) {
      calls.add(stream);
      entered.complete();
      return pending.future;
    });
    final check = updates.check();
    await entered.future;
    updates.dispose();
    pending.complete(VisualUpdateResult.upToDate);
    await check;
    expect(calls, [ReferenceUpdateStream.tu]);
  });

  test('协调器释放后不返回半轮成功报告，也不再提供未读结果', () async {
    final entered = Completer<void>();
    final finishing = Completer<VisualUpdateResult>();
    final updates = ReferenceUpdateCoordinator((_) {
      entered.complete();
      return finishing.future;
    });
    final manual = updates.checkManually();
    await entered.future;
    updates.dispose();
    expect(updates.pendingManualCheck, isNull);
    finishing.complete(VisualUpdateResult.updated);
    expect(await manual, isEmpty);
    expect(updates.diagnostics, isNull);
    final completed = ReferenceUpdateCoordinator(
      (_) async => VisualUpdateResult.updated,
    );
    await completed.checkManually();
    expect(completed.pendingManualCheck, isNotNull);
    completed.dispose();
    expect(completed.pendingManualCheck, isNull);
  });

  test(
    'a later round cannot announce an automatic result for superseded streams',
    () async {
      final changing = {
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.visuals,
      };
      final updates = ReferenceUpdateCoordinator(
        (stream) async => changing.contains(stream)
            ? VisualUpdateResult.updated
            : VisualUpdateResult.upToDate,
      );
      addTearDown(updates.dispose);
      await updates.checkAtStartup();
      final automatic = updates.pendingAutomaticReport;
      expect(automatic, isNotNull);
      changing.clear();
      await updates.check();
      expect(updates.pendingAutomaticReport, same(automatic));
      changing.add(ReferenceUpdateStream.visuals);
      await updates.check();
      expect(updates.pendingAutomaticReport!.map((entry) => entry.stream), [
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.cu,
        ReferenceUpdateStream.busTu,
      ]);
      changing.add(ReferenceUpdateStream.tu);
      await updates.check();
      expect(updates.pendingAutomaticReport, isNull);
    },
  );
}
