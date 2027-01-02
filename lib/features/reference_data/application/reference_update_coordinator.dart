import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../../services/downloaded_bus_tu.dart';
import '../../../services/downloaded_visual_pack.dart';
import '../../../shared/application/owned_notifier.dart';
import '../visual_update_service.dart';
import 'reference_data_controller.dart';

part 'reference_update_round.dart';

typedef ReferenceStreamUpdate = Future<VisualUpdateResult> Function(
  ReferenceUpdateStream stream,
);

enum ReferenceUpdateStatus { updated, upToDate, failed }

typedef ReferenceUpdateEntry = ({
  ReferenceUpdateStream stream,
  String title,
  ReferenceUpdateStatus status,
  String message,
  int? revision,
  ReferenceReleaseNotes? releaseNotes,
  bool? available,
});

typedef _StreamAttempt = ({
  ReferenceStreamResult? result,
  VisualUpdateFailure? failure,
  String message,
});

class ReferenceUpdateCoordinator extends OwnedNotifier {
  ReferenceUpdateCoordinator(
    ReferenceStreamUpdate update, {
    Future<void> Function()? prepare,
  }) : this.withDetails(
         (stream) async =>
             (result: await update(stream), revision: null, releaseNotes: null),
         prepare: prepare,
       );

  ReferenceUpdateCoordinator.withDetails(
    Future<ReferenceStreamResult> Function(ReferenceUpdateStream) update, {
    Future<void> Function()? prepare,
    Future<CachedReferenceRevision> Function(ReferenceUpdateStream)? readCache,
    int? Function(String protocol)? loadedStationRevision,
  }) : this.scoped(
         (stream, _) => update(stream),
         prepare: prepare,
         readCache: readCache,
         loadedStationRevision: loadedStationRevision,
       );

  /// Pass the round scope to every gateway used by the supplied update.
  ReferenceUpdateCoordinator.scoped(
    this._update, {
    this.prepare,
    this.readCache,
    this.loadedStationRevision,
    Stopwatch Function()? stopwatchFactory,
  }) : _stopwatchFactory = stopwatchFactory ?? Stopwatch.new;

  factory ReferenceUpdateCoordinator.production(
    ReferenceDataController data,
  ) => ReferenceUpdateCoordinator.scoped(
    (stream, scope) {
      final (readIdentity, ActivateVisualRevision activate) = switch (stream) {
        ReferenceUpdateStream.tu => _stationStorage(data, 'TU'),
        ReferenceUpdateStream.cu => _stationStorage(data, 'CU'),
        ReferenceUpdateStream.visuals => (
          activeDownloadedVisualIdentity,
          ({required revision, required sha256, required sqliteBytes}) =>
              installDownloadedVisualPack(
                schemaVersion: 2,
                revision: revision,
                sha256: sha256,
                sqliteBytes: sqliteBytes,
              ),
        ),
        ReferenceUpdateStream.busTu => (
          activeDownloadedBusTuIdentity,
          installDownloadedBusTu,
        ),
      };
      return VisualUpdateService.production(
        stream: stream,
        scope: scope,
        readActiveRevision: readIdentity,
        readCachedRevision: stream == ReferenceUpdateStream.visuals
            ? cachedDownloadedVisualUpdateRevision
            : () => _readProductionCache(data, stream, verifyFile: true),
        activate: ({required revision, required sha256, required sqliteBytes}) {
          if (data.disposed) throw StateError('Reference data disposed');
          return activate(
            revision: revision,
            sha256: sha256,
            sqliteBytes: sqliteBytes,
          );
        },
      ).updateWithDetails();
    },
    prepare: data.initialize,
    loadedStationRevision: data.loadedStationRevision,
    // A failed update reports what users can still access in this session.
    readCache: (stream) =>
        _readProductionCache(data, stream, verifyFile: false),
  );

  static (ReadVisualRevision, ActivateVisualRevision) _stationStorage(
    ReferenceDataController data,
    String protocol,
  ) => (
    () => data.activeVisualReference(protocol),
    ({required revision, required sha256, required sqliteBytes}) =>
        data.activateVisualReference(
          protocol,
          revision: revision,
          sha256: sha256,
          sqliteBytes: sqliteBytes,
        ),
  );

  static Future<CachedReferenceRevision> _readProductionCache(
    ReferenceDataController data,
    ReferenceUpdateStream stream, {
    required bool verifyFile,
  }) => switch (stream) {
    ReferenceUpdateStream.tu => data.cachedStationReference(
      'TU',
      verifyFile: verifyFile,
    ),
    ReferenceUpdateStream.cu => data.cachedStationReference(
      'CU',
      verifyFile: verifyFile,
    ),
    ReferenceUpdateStream.visuals => cachedDownloadedVisualRevision(
      verifyFile: verifyFile,
    ),
    ReferenceUpdateStream.busTu => cachedDownloadedBusTuRevision(),
  };

  final Future<ReferenceStreamResult> Function(
    ReferenceUpdateStream,
    ReferenceRequestScope,
  )
  _update;
  final Future<void> Function()? prepare;
  final Stopwatch Function() _stopwatchFactory;
  final int? Function(String protocol)? loadedStationRevision;
  final Future<CachedReferenceRevision> Function(ReferenceUpdateStream)?
  readCache;
  Future<List<ReferenceUpdateEntry>>? _pending;
  Future<List<ReferenceUpdateEntry>>? _manualRound;
  List<ReferenceUpdateEntry>? _unseenManualReport;
  List<ReferenceUpdateEntry>? _automaticReport;
  final Set<Object> _manualPresenters = {};
  bool _startupRequested = false;
  String? _current;
  String? get current => _current;
  _ReferenceRound? _round;
  int _roundNumber = 0;
  final _cooldowns = <ReferenceUpdateStream, _Cooldown>{};
  final _history =
      <({bool failed, bool manual, Map<String, Object> summary})>[];

  bool get joinedStartup => _round?.joinedStartup ?? false;
  bool get retrying => _round?.retrying ?? false;
  bool get canCopyDiagnostics =>
      _manualRound == null &&
      _history.isNotEmpty &&
      _history.last.manual &&
      _hasFailures;
  bool get _hasFailures => _history.any((entry) => entry.failed);

  /// Only the last two rounds, including a successful follow-up. Never persist
  /// raw exceptions, payloads, release notes or paths in the diagnostics.
  String? get diagnostics => _hasFailures
      ? jsonEncode({
          'rounds': [for (final e in _history) e.summary],
        })
      : null;

  // Leaving settings releases the presenter, not the manual check. Its
  // retries can still supersede failures in a queued startup dialog.
  List<ReferenceUpdateEntry>? get pendingAutomaticReport =>
      disposed || _manualRound != null || _manualPresenters.isNotEmpty
      ? null
      : _automaticReport;

  void acknowledgeAutomaticReport(List<ReferenceUpdateEntry> report) {
    if (!identical(_automaticReport, report)) return;
    if (identical(_unseenManualReport, report)) _unseenManualReport = null;
    _automaticReport = null;
    notifyListeners();
  }

  void beginManualPresentation(Object owner) {
    if (!disposed && _manualPresenters.add(owner) && _automaticReport != null) {
      notifyListeners();
    }
  }

  void endManualPresentation(
    Object owner, {
    List<ReferenceUpdateEntry>? displayed,
  }) {
    if (!_manualPresenters.remove(owner)) return;
    if (displayed != null && identical(_unseenManualReport, displayed)) {
      _unseenManualReport = null;
    }
    if (displayed != null && identical(_automaticReport, displayed)) {
      _automaticReport = null;
    }
    if (_automaticReport != null && _manualPresenters.isEmpty) {
      notifyListeners();
    }
  }

  Future<void> checkAtStartup() async {
    if (disposed || _startupRequested) return;
    _startupRequested = true;
    // The first-frame callback may run after an explicit check. Do not
    // turn that check into an automatic install or replace its unread report.
    if (_manualRound case final manual?) {
      await manual;
      return;
    }
    if (_history.any((entry) => entry.manual)) return;
    _automaticRound = check();
    _round!.automatic = true;
    await _automaticRound;
  }

  Future<List<ReferenceUpdateEntry>>? _automaticRound;

  /// Reattach a settings route without launching a second round or treating
  /// an automatic-only check as a manual request.
  Future<List<ReferenceUpdateEntry>>? get pendingManualCheck {
    if (disposed) return null;
    final report = _unseenManualReport;
    return _manualRound ?? (report == null ? null : Future.value(report));
  }

  Future<List<ReferenceUpdateEntry>> checkManually() {
    if (disposed) return Future.value(const []);
    final pending = check();
    _round!.manualAt ??= DateTime.now().toUtc();
    return _manualRound = pending;
  }

  Future<List<ReferenceUpdateEntry>> check() {
    if (disposed) return Future.value(const []);
    if (_pending case final pending?) return pending;
    _unseenManualReport = null;
    final round = _round = _ReferenceRound(++_roundNumber, _stopwatchFactory());
    return _pending = Future.microtask(() => _run(round))
        .then((report) {
          if (disposed) return const <ReferenceUpdateEntry>[];
          if (_history.length == 2) _history.removeAt(0);
          _history.add((
            failed: round.failures.isNotEmpty,
            manual: round.manualAt != null,
            summary: round.summary(report),
          ));
          if (identical(_manualRound, _pending)) {
            _unseenManualReport = report;
          }
          if (identical(_automaticRound, _pending)) {
            _automaticRound = null;
            if (report.any(
              (entry) => entry.status == ReferenceUpdateStatus.updated,
            )) {
              _automaticReport = report;
            }
          } else if (_automaticReport case final previous?) {
            if (!round.preparationFailed) {
              _refreshAutomaticReport(previous, report, round.cacheRevisions);
            }
          }
          return report;
        })
        .whenComplete(() {
          round.cancel();
          _round = null;
          _manualRound = null;
          _automaticRound = null;
          _pending = null;
          _current = null;
          notifyListeners();
        });
  }

  // A startup dialog may still be waiting for the app to become idle. Keep
  // its release notes only for installs still in use. Refresh failure details
  // even if a later check recovered the local copy without a new download.
  void _refreshAutomaticReport(
    List<ReferenceUpdateEntry> previous,
    List<ReferenceUpdateEntry> report,
    Map<ReferenceUpdateStream, int> cacheRevisions,
  ) {
    final latest = {for (final entry in report) entry.stream: entry};
    final remaining = <ReferenceUpdateEntry>[];
    var changed = false;
    for (final entry in previous) {
      final next = latest[entry.stream];
      final currentRevision = next?.revision ?? cacheRevisions[entry.stream];
      if (next?.status == ReferenceUpdateStatus.updated ||
          (entry.status == ReferenceUpdateStatus.updated &&
              entry.revision != null &&
              currentRevision != null &&
              currentRevision != entry.revision)) {
        changed = true;
        continue;
      }
      final current =
          next != null &&
              (entry.status == ReferenceUpdateStatus.failed ||
                  next.available == false)
          ? next
          : entry;
      if (current != entry) changed = true;
      remaining.add(current);
    }
    if (!changed) return;
    _automaticReport =
        remaining.any((entry) => entry.status == ReferenceUpdateStatus.updated)
        ? List.unmodifiable(remaining)
        : null;
  }

  static const _titles = {
    ReferenceUpdateStream.tu: 'TU',
    ReferenceUpdateStream.cu: 'CU',
    ReferenceUpdateStream.visuals: '视觉库',
    ReferenceUpdateStream.busTu: '公交库',
  };

  Future<List<ReferenceUpdateEntry>> _run(_ReferenceRound round) async {
    final attempts = <ReferenceUpdateStream, _StreamAttempt>{};
    if (disposed) return const [];
    try {
      await prepare?.call();
    } catch (_) {
      // Preparation precedes all streams. No request ran and no cache
      // availability has been established. Keep the four-entry contract.
      round.recordPreparationFailure();
      return List.unmodifiable([
        for (final entry in _titles.entries)
          (
            stream: entry.key,
            title: entry.value,
            status: ReferenceUpdateStatus.failed,
            message: '本地资料准备失败，请稍后重试',
            revision: null,
            releaseNotes: null,
            available: null,
          ),
      ]);
    }
    for (final stream in _titles.keys) {
      if (disposed) break;
      _current = _titles[stream];
      notifyListeners();
      if (disposed) break;
      attempts[stream] = await _attempt(round, stream);
    }

    if (round.candidates.isEmpty || disposed) return _report(round, attempts);
    if (round.manualAt == null) {
      // A manual tap can also arrive during the last cache lookup.
      final automatic = await _report(round, attempts);
      if (round.manualAt == null || disposed) return automatic;
    }
    for (final stream in round.retryOrder(_cooldowns)) {
      final delay = round.retryDelay(stream, _cooldowns[stream]);
      if (delay == null) continue;
      if (!round.retrying) round.startRetries();
      _current = _titles[stream];
      notifyListeners();
      if (disposed) break;
      if (!await round.wait(delay) || !round.canRetry) {
        round.skipped[stream] = 'deadline';
        continue;
      }
      _cooldowns.remove(stream);
      round.skipped.remove(stream);
      round.retried.add(stream);
      attempts[stream] = await _attempt(round, stream);
    }
    return _report(round, attempts);
  }

  Future<_StreamAttempt> _attempt(
    _ReferenceRound round,
    ReferenceUpdateStream stream,
  ) async {
    final cooldown = _cooldowns[stream];
    final blocked = cooldown != null && cooldown.remaining > Duration.zero;
    final resume = round.candidates[stream];
    try {
      if (blocked) throw cooldown.failure;
      _cooldowns.remove(stream);
      final result = await (resume == null
          ? _update(stream, round.scope)
          : resume());
      if (resume != null && result.result == VisualUpdateResult.upToDate) {
        round.skipLocalRetry(stream, 'restored');
      }
      return (
        result: result,
        failure: null,
        message: result.result == VisualUpdateResult.updated ? '已更新' : '已是最新',
      );
    } catch (error) {
      final failure = error is VisualUpdateException ? error : null;
      if (resume != null && failure?.failure == VisualUpdateFailure.rollback) {
        round.skipLocalRetry(stream, 'revisionChanged');
      } else if (resume != null &&
          failure?.stage == ReferenceRequestStage.cache) {
        round.skipLocalRetry(stream, 'cacheUnavailable');
      }
      round.record(stream, failure, blocked: blocked);
      if (!disposed && !blocked && failure != null) {
        final next = _Cooldown.fromFailure(failure, _stopwatchFactory);
        if (next != null) _cooldowns[stream] = next;
      }
      return (
        result: null,
        failure: failure?.failure,
        message: _failureMessage(failure, blocked: blocked),
      );
    }
  }

  // A station retry may restore both TU and CU. Read availability only when
  // assembling the final results, in display order, without redoing any GET.
  Future<List<ReferenceUpdateEntry>> _report(
    _ReferenceRound round,
    Map<ReferenceUpdateStream, _StreamAttempt> attempts,
  ) async {
    final availableByStream = <ReferenceUpdateStream, bool>{};
    final interrupted = <ReferenceUpdateStream>{};
    round.cacheRevisions.clear();
    Future<void> readAvailability(ReferenceUpdateStream stream) async {
      final read = readCache;
      if (disposed || read == null) return;
      try {
        final cache = await read(stream);
        availableByStream[stream] = cache.available;
        if (cache.available && cache.revision > 0) {
          round.cacheRevisions[stream] = cache.revision;
        }
      } catch (_) {
        // A bad cache record must not stop checks for other streams.
        interrupted.add(stream);
        availableByStream[stream] = false;
      }
    }

    for (final entry in attempts.entries) {
      if (entry.value.result == null) await readAvailability(entry.key);
    }
    const stations = [ReferenceUpdateStream.tu, ReferenceUpdateStream.cu];
    final snapshot = loadedStationRevision;
    if (stations.every(availableByStream.containsKey)) {
      // Only an interrupted lookup needs another I/O attempt. Callers without
      // a live snapshot can also recheck an earlier miss after peer recovery.
      for (final stream in stations) {
        if (interrupted.contains(stream) ||
            (snapshot == null && availableByStream[stream] == false)) {
          await readAvailability(stream);
        }
      }
    }

    // The very last lookup may have restored its peer. Sample both live
    // identities without awaiting or triggering yet another restore.
    if (!disposed && snapshot != null) {
      for (final stream in stations) {
        if (!availableByStream.containsKey(stream)) continue;
        try {
          final revision = snapshot(stream.wireName.toUpperCase());
          if (revision != null && revision > 0) {
            availableByStream[stream] = true;
            round.cacheRevisions[stream] = revision;
          }
        } catch (_) {
          // Preserve this stream's prior verdict if the live lookup failed.
        }
      }
    }

    final results = <ReferenceUpdateEntry>[];
    for (final MapEntry(key: stream, value: attempt) in attempts.entries) {
      final title = _titles[stream]!;
      final result = attempt.result;
      final updated = result?.result == VisualUpdateResult.updated;
      final available = result != null ? true : availableByStream[stream];
      var message = '$title：${attempt.message}';
      if (result == null) {
        final retained = switch (attempt.failure) {
          VisualUpdateFailure.gateway ||
          VisualUpdateFailure.activation => available == true,
          VisualUpdateFailure.unconfigured => false,
          _ => true,
        };
        if (available == false) {
          message += '，暂无可用资料';
        } else if (retained) {
          message += '，保留现有资料';
        }
      }
      results.add((
        stream: stream,
        title: title,
        status: result == null
            ? ReferenceUpdateStatus.failed
            : updated
            ? ReferenceUpdateStatus.updated
            : ReferenceUpdateStatus.upToDate,
        message: message,
        revision: result?.revision,
        releaseNotes: updated ? result?.releaseNotes : null,
        available: available,
      ));
    }
    return List.unmodifiable(results);
  }

  @override
  void dispose() {
    _round?.cancel();
    _unseenManualReport = null;
    _automaticReport = null;
    _manualPresenters.clear();
    _history.clear();
    _cooldowns.clear();
    super.dispose();
  }
}
