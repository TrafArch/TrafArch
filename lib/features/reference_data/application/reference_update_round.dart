part of 'reference_update_coordinator.dart';

// A server wait applies to this stream even if the user quickly starts
// another check. Do not keep the original exception or download callback.
class _Cooldown {
  _Cooldown(this.code, this.stage, this.delay, this._clock);

  final int code;
  final ReferenceRequestStage? stage;
  final Duration delay;
  final Stopwatch _clock;
  Duration get remaining => delay - _clock.elapsed;

  static _Cooldown? fromFailure(
    VisualUpdateException error,
    Stopwatch Function() stopwatchFactory,
  ) {
    final gateway = error.gateway;
    if (gateway == null || gateway.kind != ReferenceGatewayIssue.http) {
      return null;
    }
    final code = gateway.statusCode;
    if (code != 429 && code != 503) return null;
    final wait =
        gateway.retryAfter ??
        (code == 429 ? const Duration(seconds: 30) : Duration.zero);
    return wait > Duration.zero
        ? _Cooldown(code!, error.stage, wait, stopwatchFactory()..start())
        : null;
  }

  VisualUpdateException get failure => VisualUpdateException(
    VisualUpdateFailure.gateway,
    stage: stage,
    gateway: ReferenceGatewayException(
      'Retry deferred.',
      statusCode: code,
      retryAfter: remaining,
    ),
  );
}

bool _isTransient(VisualUpdateException error) {
  final gateway = error.gateway;
  if (error.failure != VisualUpdateFailure.gateway || gateway == null) {
    return false;
  }
  // A blob can only be retried against the very same signed manifest.
  if (error.stage == ReferenceRequestStage.blob &&
      error.resumeDownload == null) {
    return false;
  }
  return switch (gateway.kind) {
    ReferenceGatewayIssue.interrupted ||
    ReferenceGatewayIssue.connection => true,
    ReferenceGatewayIssue.timeout =>
      error.stage != ReferenceRequestStage.blob || gateway.receivedBytes == 0,
    ReferenceGatewayIssue.http => switch (gateway.statusCode) {
      408 || 502 || 503 || 504 => true,
      429 => gateway.retryAfter != null,
      _ => false,
    },
    _ => false,
  };
}

String _failureMessage(VisualUpdateException? error, {required bool blocked}) {
  if (error?.stage == ReferenceRequestStage.cache) return '本地版本读取失败';
  final gateway = error?.gateway;
  if (gateway == null) {
    return switch (error?.failure) {
      VisualUpdateFailure.unconfigured => '此版本未配置更新公钥',
      VisualUpdateFailure.gateway => '更新服务暂不可用',
      VisualUpdateFailure.invalidManifest ||
      VisualUpdateFailure.rollback ||
      VisualUpdateFailure.invalidDownload => '校验未通过',
      VisualUpdateFailure.activation => '未能启用',
      null => '更新失败',
    };
  }
  final blob = error!.stage == ReferenceRequestStage.blob;
  final step = blob ? '资料包下载' : '版本检查';
  if (blocked) {
    final reason = gateway.statusCode == 429
        ? '上次请求过于频繁'
        : '服务要求延后请求（HTTP 503）';
    return '$reason，暂未发送新请求，请稍后重试';
  }
  return switch (gateway.kind) {
    ReferenceGatewayIssue.connection => '$step失败，请检查网络后重试',
    ReferenceGatewayIssue.tls => '$step时安全连接失败',
    ReferenceGatewayIssue.timeout => '$step超时，请稍后重试',
    ReferenceGatewayIssue.interrupted => '${blob ? '资料包下载' : '版本清单接收'}中断，请稍后重试',
    ReferenceGatewayIssue.invalidJson => '版本清单格式异常',
    ReferenceGatewayIssue.tooLarge => '${blob ? '资料包' : '版本清单'}超出大小限制',
    ReferenceGatewayIssue.response => '$step响应异常',
    ReferenceGatewayIssue.exhausted => '补查已达上限，请稍后重试',
    ReferenceGatewayIssue.http => switch (gateway.statusCode ?? 0) {
      429 => '$step过于频繁，请稍后重试',
      408 || 504 => '$step超时（HTTP ${gateway.statusCode}），请稍后重试',
      >= 500 => '$step失败（HTTP ${gateway.statusCode}），请稍后重试',
      0 => '$step响应异常',
      _ => '$step响应异常（HTTP ${gateway.statusCode}）',
    },
  };
}

class _ReferenceRound {
  _ReferenceRound(this.number, this._elapsed);

  static const _budget = Duration(seconds: 8);
  static const _limit = 2;
  final int number;
  final _start = DateTime.now().toUtc();
  final scope = ReferenceRequestScope();
  final candidates =
      <ReferenceUpdateStream, Future<ReferenceStreamResult> Function()?>{};
  final retried = <ReferenceUpdateStream>{};
  final cacheRevisions = <ReferenceUpdateStream, int>{};
  final skipped = <ReferenceUpdateStream, String>{};
  final failures = <Map<String, Object>>[];
  bool preparationFailed = false;
  bool automatic = false;
  DateTime? manualAt;
  bool get joinedStartup => automatic && manualAt != null;
  bool retrying = false;
  bool get canRetry => scope.canRequest && retried.length < _limit;
  Timer? _deadline;
  Timer? _timer;
  Completer<bool>? _waiting;
  final Stopwatch _elapsed;

  void startRetries() {
    retrying = true;
    scope.limitTo(
      _limit,
      expired: () => _elapsed.elapsed >= _budget,
      onActivity: _countTime,
    );
  }

  // Only backoff and active GETs share the retry budget. Signature checks,
  // cache reads and atomic activation must not starve the next stream.
  void _countTime(bool active) {
    if (!active) {
      _elapsed.stop();
      _deadline?.cancel();
      return;
    }
    _elapsed.start();
    _deadline = Timer(_budget - _elapsed.elapsed, () {
      scope.expireRequests();
      _stopWaiting();
    });
  }

  // A long Retry-After for one stream must not consume the opportunity to
  // recover another. Snapshot remaining waits once and break ties in order.
  Iterable<ReferenceUpdateStream> retryOrder(
    Map<ReferenceUpdateStream, _Cooldown> cooldowns,
  ) {
    final order =
        [
          for (final (index, stream) in candidates.keys.indexed)
            (
              index: index,
              stream: stream,
              wait: max(0, cooldowns[stream]?.remaining.inMicroseconds ?? 0),
            ),
        ]..sort(
          (a, b) => a.wait == b.wait
              ? a.index.compareTo(b.index)
              : a.wait.compareTo(b.wait),
        );
    return order.map((item) => item.stream);
  }

  Duration? retryDelay(ReferenceUpdateStream stream, _Cooldown? cooldown) {
    if (!canRetry) {
      skipped[stream] = scope.stopped ? 'deadline' : 'limit';
      return null;
    }
    final jitter = Duration(milliseconds: 300 + Random().nextInt(501));
    final minimum = cooldown?.remaining ?? Duration.zero;
    // Dart timers take whole milliseconds. Never round a server wait down.
    final delay = minimum > jitter
        ? Duration(
            milliseconds:
                (minimum.inMicroseconds / Duration.microsecondsPerMillisecond)
                    .ceil(),
          )
        : jitter;
    if (delay + _elapsed.elapsed < _budget) return delay;
    skipped[stream] ??= minimum > jitter ? 'retryAfter' : 'deadline';
    return null;
  }

  Future<bool> wait(Duration delay) {
    _countTime(true);
    final ready = _waiting = Completer<bool>();
    _timer = Timer(delay, () {
      _countTime(false);
      _waiting = null;
      ready.complete(canRetry);
    });
    return ready.future;
  }

  void cancel() {
    scope.cancel();
    _stopWaiting();
  }

  void _stopWaiting() {
    _countTime(false);
    _timer?.cancel();
    _waiting?.complete(false);
    _waiting = null;
  }

  void recordPreparationFailure() {
    preparationFailed = true;
    failures.add({
      'atUtc': DateTime.now().toUtc().toIso8601String(),
      'stage': 'prepare',
      'kind': 'local',
      'retry': false,
    });
  }

  void skipLocalRetry(ReferenceUpdateStream stream, String reason) {
    retried.remove(stream);
    skipped[stream] = reason;
  }

  void record(
    ReferenceUpdateStream stream,
    VisualUpdateException? error, {
    required bool blocked,
  }) {
    if (blocked) {
      // A fresh round must check the manifest again when the wait expires.
      // Never resume a previous round's blob using its old signed manifest.
      candidates[stream] = null;
    } else if (!retrying && error != null && _isTransient(error)) {
      candidates[stream] = error.resumeDownload;
    }
    final gateway = error?.gateway;
    if (blocked ||
        (!retrying &&
            gateway?.statusCode == 429 &&
            gateway?.retryAfter == null)) {
      skipped[stream] = 'cooldown';
    }
    failures.add({
      'stream': stream.wireName,
      'atUtc': DateTime.now().toUtc().toIso8601String(),
      'stage': error?.stage?.name ?? error?.failure.name ?? 'unknown',
      'kind': error?.stage == ReferenceRequestStage.cache
          ? 'local'
          : gateway?.kind.name ?? error?.failure.name ?? 'unknown',
      'retry': retried.contains(stream),
      if (blocked) 'deferred': true,
      if (gateway != null) ...{
        'statusCode': ?gateway.statusCode,
        'elapsedMs': gateway.elapsed.inMilliseconds,
        'receivedBytes': gateway.receivedBytes,
        'retryAfterMs': ?gateway.retryAfter?.inMilliseconds,
      },
    });
  }

  Map<String, Object> summary(List<ReferenceUpdateEntry> report) => {
    'round': number,
    'source': joinedStartup
        ? 'joinedStartup'
        : automatic
        ? 'startup'
        : manualAt == null
        ? 'check'
        : 'manual',
    'startedAtUtc': _start.toIso8601String(),
    'manualAtUtc': ?manualAt?.toIso8601String(),
    'failures': failures,
    'results': {
      for (final entry in report)
        entry.stream.wireName: {
          'status': entry.status.name,
          'available': entry.available,
          'retries': retried.contains(entry.stream) ? 1 : 0,
          'retrySkipped': ?skipped[entry.stream],
        },
    },
  };
}
