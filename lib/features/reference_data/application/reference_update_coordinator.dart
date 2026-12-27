import '../../../services/downloaded_bus_tu.dart';
import '../../../services/downloaded_visual_pack.dart';
import '../../../shared/application/owned_notifier.dart';
import '../visual_update_service.dart';
import 'reference_data_controller.dart';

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
    this._update, {
    this.prepare,
    this.readCache,
  });

  factory ReferenceUpdateCoordinator.production(
    ReferenceDataController data,
  ) => ReferenceUpdateCoordinator.withDetails(
    (stream) {
      final (readIdentity, activate) = switch (stream) {
        ReferenceUpdateStream.tu => _stationStorage(data, 'TU'),
        ReferenceUpdateStream.cu => _stationStorage(data, 'CU'),
        ReferenceUpdateStream.visuals => (
          activeDownloadedVisualIdentity,
          installDownloadedVisualPack,
        ),
        ReferenceUpdateStream.busTu => (
          activeDownloadedBusTuIdentity,
          installDownloadedBusTu,
        ),
      };
      return VisualUpdateService.production(
        stream: stream,
        readActiveRevision: readIdentity,
        readCachedRevision: () =>
            _readProductionCache(data, stream, verifyFile: true),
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

  final Future<ReferenceStreamResult> Function(ReferenceUpdateStream) _update;
  final Future<void> Function()? prepare;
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

  List<ReferenceUpdateEntry>? get pendingAutomaticReport =>
      disposed || _manualPresenters.isNotEmpty ? null : _automaticReport;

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
    _automaticRound = check();
    await _automaticRound;
  }

  Future<List<ReferenceUpdateEntry>>? _automaticRound;

  /// Reattach a settings route without launching a second round or treating
  /// an automatic-only check as a manual request.
  Future<List<ReferenceUpdateEntry>>? get pendingManualCheck {
    final report = _unseenManualReport;
    return _manualRound ?? (report == null ? null : Future.value(report));
  }

  Future<List<ReferenceUpdateEntry>> checkManually() => _manualRound = check();

  Future<List<ReferenceUpdateEntry>> check() {
    if (disposed) return Future.value(const []);
    if (_pending == null) _unseenManualReport = null;
    return _pending ??= Future.microtask(_run)
        .then((report) {
          if (!disposed && identical(_manualRound, _pending)) {
            _unseenManualReport = report;
          }
          if (identical(_automaticRound, _pending)) {
            _automaticRound = null;
            if (!disposed &&
                report.any(
                  (entry) => entry.status == ReferenceUpdateStatus.updated,
                )) {
              _automaticReport = report;
            }
          } else if (_automaticReport case final previous?) {
            _refreshAutomaticReport(previous, report);
          }
          return report;
        })
        .whenComplete(() {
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
  ) {
    final latest = {for (final entry in report) entry.stream: entry};
    final remaining = <ReferenceUpdateEntry>[];
    var changed = false;
    for (final entry in previous) {
      final next = latest[entry.stream];
      if (next?.status == ReferenceUpdateStatus.updated) {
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

  Future<List<ReferenceUpdateEntry>> _run() async {
    final results = <ReferenceUpdateEntry>[];
    if (disposed) return const [];
    await prepare?.call();
    for (final (stream, title) in const [
      (ReferenceUpdateStream.tu, 'TU'),
      (ReferenceUpdateStream.cu, 'CU'),
      (ReferenceUpdateStream.visuals, '视觉库'),
      (ReferenceUpdateStream.busTu, '公交库'),
    ]) {
      if (disposed) break;
      _current = title;
      notifyListeners();
      Future<ReferenceUpdateEntry> failure(
        String message, {
        bool mentionRetained = true,
      }) async {
        bool? available;
        try {
          available = (await readCache?.call(stream))?.available;
        } catch (_) {
          // A bad cache record must not stop checks for other streams.
          available = false;
        }
        return (
          stream: stream,
          title: title,
          status: ReferenceUpdateStatus.failed,
          message:
              '$title：$message${available == false
                  ? '，暂无可用资料'
                  : mentionRetained
                  ? '，保留现有资料'
                  : ''}',
          revision: null,
          releaseNotes: null,
          available: available,
        );
      }

      try {
        final result = await _update(stream);
        final updated = result.result == VisualUpdateResult.updated;
        results.add((
          stream: stream,
          title: title,
          status: updated
              ? ReferenceUpdateStatus.updated
              : ReferenceUpdateStatus.upToDate,
          message: '$title：${updated ? '已更新' : '已是最新'}',
          revision: result.revision,
          releaseNotes: updated ? result.releaseNotes : null,
          available: true,
        ));
      } on VisualUpdateException catch (error) {
        final message = switch (error.failure) {
          VisualUpdateFailure.unconfigured => '此版本未配置更新公钥',
          VisualUpdateFailure.gateway => '更新服务暂不可用',
          VisualUpdateFailure.invalidManifest ||
          VisualUpdateFailure.rollback ||
          VisualUpdateFailure.invalidDownload => '校验未通过',
          VisualUpdateFailure.activation => '未能启用',
        };
        results.add(
          await failure(
            message,
            mentionRetained:
                error.failure != VisualUpdateFailure.gateway &&
                error.failure != VisualUpdateFailure.unconfigured,
          ),
        );
      } catch (_) {
        results.add(await failure('更新失败'));
      }
    }
    return List.unmodifiable(results);
  }
}
