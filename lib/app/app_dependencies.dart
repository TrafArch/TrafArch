import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:flutter/painting.dart';

import 'app_info.dart';
import '../features/updates/cnb_release.dart';
import '../features/updates/cnb_transport.dart';
import '../features/updates/update_channel_resolver.dart';
import '../features/updates/update_controller.dart';
import '../features/updates/update_service.dart';
import '../platform/updates/android_update_platform.dart';
import '../features/transit_analysis/tunion_analysis_models.dart';
import '../features/transit_analysis/downloaded_bus_cycle_lookup.dart';
import '../services/downloaded_bus_tu.dart';
import '../features/transit_analysis/tft_terminal_analysis.dart';
import '../features/transit_analysis/shanghai_balance_display.dart';
import '../features/transit_analysis/balance_interpretation.dart';
import '../protocols/transit/card_parser.dart';
import '../features/reference_data/data/tunion_knowledge_base.dart';
import '../platform/storage/settings_store.dart';
import '../protocols/felica/felica.dart';
import '../platform/storage/app_logger.dart';
import '../platform/storage/log_exporter.dart';
import '../platform/nfc/felica_channel.dart';
import '../platform/nfc/nfc_models.dart';
import '../platform/nfc/nfc_service.dart';
import '../protocols/transit/city_union/city_union_models.dart';
import '../protocols/transit/local/local_card_models.dart';
import '../protocols/transit/multiapp/application_evidence.dart';
import '../protocols/transit/qr/jt_t1179_qr_parser.dart';
import '../protocols/transit/tunion/tunion_models.dart';
import '../features/archive/data/app_database.dart';
import '../features/archive/domain/pending_card_save.dart';
import '../features/archive/data/card_repository.dart';
import '../features/archive/application/card_identification_service.dart';

import '../shared/application/owned_notifier.dart';
import '../shared/domain/archive_conflict_policy.dart';
import '../features/scan/application/scan_controller.dart';
import '../features/scan/application/card_read_coordinator.dart';
import '../features/scan/domain/card_read_outcome.dart';
import '../features/scan/domain/scan_presentation.dart';
import '../features/reference_data/application/reference_data_controller.dart';
import '../features/reference_data/application/reference_update_coordinator.dart';
import '../features/reference_data/application/card_provider_resolver.dart';
import '../features/settings/application/settings_controller.dart';
import '../features/settings/application/diagnostics_controller.dart';
import '../features/qr/application/qr_controller.dart';
import '../features/archive/application/archive_controller.dart';
import '../features/archive/application/archive_transfer_controller.dart';
import '../platform/storage/archive_document_store.dart';
import '../platform/storage/image_document_store.dart';
import '../features/archive/domain/card_types.dart';
import '../features/recovery/recovery_state.dart';
import '../features/recovery/capture_read_result.dart';
import '../features/archive/domain/card_session_snapshot.dart';
import '../features/scan/application/card_diagnostic_capture.dart';
import '../platform/memory/memory_platform.dart';
import '../features/trips/suica_trip_presenter.dart';
import '../protocols/octopus/octopus_balance.dart';

export '../features/archive/application/archive_controller.dart'
    show ArchiveSaveResult;

/// Composition root and presentation facade. Controllers own mutable state and
/// resources; this object wires their lifetimes and propagates UI notifications.
class AppDependencies extends OwnedNotifier {
  AppDependencies({
    NfcChannel? channel,
    Stream<NfcAdapterState>? nfcAdapterStates,
    Future<bool?> Function()? felicaReaderSupport,
    FelicaChannel? felicaChannel,
    AssetBundle? bundle,
    SettingsStore? settingsStore,
    AppLogger? logger,
    LogExporter? logExporter,
    AppDatabase? database,
    UpdateService? updateService,
    AndroidUpdatePlatform? updatePlatform,
    ReferenceStreamUpdate? updateReferenceStream,
    ArchiveDocumentStore? archiveDocumentStore,
    MemoryPlatform? memoryPlatform,
  }) {
    updates =
        updateService ??
        UpdateService(
          currentBuild: int.parse(AppInfo.buildNumber),
          manifestUrl: Platform.isAndroid
              ? const String.fromEnvironment(
                  'UPDATE_MANIFEST_URL',
                  defaultValue: CnbRelease.latest,
                )
              : const String.fromEnvironment('UPDATE_MANIFEST_URL'),
        );
    final platform = updatePlatform ?? AndroidUpdatePlatform();
    updateChannel = Platform.isAndroid || updatePlatform != null
        ? UpdateChannelResolver(platform)
        : null;
    appUpdate = updates.manifestUrl == CnbRelease.latest
        ? UpdateController(
            service: updates,
            platform: platform,
            resolver: updateChannel,
            beforeInstall: _ensureInstallSafe,
          )
        : null;
    final assets = bundle ?? rootBundle;
    _logger =
        logger ??
        AppLogger(
          appVersion: AppInfo.version,
          buildNumber: AppInfo.buildNumber,
        );
    _database = database ?? AppDatabase();
    _ownsDatabase = database == null;
    final store = settingsStore ?? FileSettingsStore();
    settings = SettingsController(store, _logger);
    references = ReferenceDataController(assets);
    referenceUpdates = updateReferenceStream == null
        ? ReferenceUpdateCoordinator.production(references)
        : ReferenceUpdateCoordinator(
            updateReferenceStream,
            prepare: references.initialize,
          );
    _startupReferenceUpdates =
        Platform.isAndroid || updateReferenceStream != null;
    qr = QrController(diagnostics: _logger);
    diagnostics = DiagnosticsController(
      _logger,
      logExporter ?? const MethodChannelLogExporter(),
    );
    archive = ArchiveController(CardRepository(_database));
    archiveTransfer = ArchiveTransferController(
      archive.repository,
      archiveDocumentStore ?? const MethodChannelArchiveDocumentStore(),
      knowledge: () => references.knowledge,
    );
    scan = ScanController(
      channel: channel ?? const MethodChannelNfcChannel(),
      felicaChannel: felicaChannel ?? const MethodChannelFelicaChannel(),
      coordinator: const CardReadCoordinator(),
      diagnostics: _logger,
    );
    scan.onStarted = () {
      if (recoveryReady && !_unreadRecovery) _discardRecoveryFile();
      _view = null;
      _completedScanRequest = null;
      _deferredCaptureId = null;
      _completedCapture = null;
      archive.clearSession();
    };
    scan.onTagDiscovered = (tag) {
      if (!recoveryReady || _unreadRecovery) {
        if (!recoveryReady) _tagDiscoveredDuringStartup = true;
        _discardRecoveryFile();
      }
      recoveredCapture = null;
      recoveryNotice = null;
      _rejectedRecovery = false;
      if (!tag.isoDepConnected || _archiveIndexPreparation != null) return;
      // Prepare an existing archive during radio I/O. Reading a card does
      // not depend on this optimisation succeeding; the lookup can retry.
      _archiveIndexPreparation = cardRepository
          .prepareReadArchiveIndex()
          .catchError((Object _) {
            _archiveIndexPreparation = null;
          });
    };
    scan.onCompleted = _complete;
    _children = [
      settings,
      references,
      qr,
      diagnostics,
      archive,
      archiveTransfer,
      scan,
    ];
    for (final child in _children) {
      child.addListener(notifyListeners);
    }
    _memory = memoryPlatform ?? MemoryPlatform.create();
    _recoveryStoreKey = _memory is AndroidMemoryPlatform
        ? AndroidMemoryPlatform.channel
        : _memory;
    _recoveryOwners[_recoveryStoreKey] = _recoveryOwner;
    _memory.listen(handleMemoryPressure);
    _nfcAdapterSubscription = (nfcAdapterStates ?? watchNfcAdapterState())
        .listen(_onNfcAdapterState);
    unawaited(
      _loadFelicaReaderSupport(felicaReaderSupport ?? getFelicaReaderSupport),
    );
  }
  late final UpdateService updates;
  late final UpdateChannelResolver? updateChannel;
  late final UpdateController? appUpdate;
  late final SettingsController settings;
  late final ReferenceDataController references;
  late final ReferenceUpdateCoordinator referenceUpdates;
  late final bool _startupReferenceUpdates;
  late final QrController qr;
  late final DiagnosticsController diagnostics;
  late final ArchiveController archive;
  late final ArchiveTransferController archiveTransfer;
  final ImageDocumentStore images = const MethodChannelImageDocumentStore();
  late final ScanController scan;
  late final AppLogger _logger;
  late final AppDatabase _database;
  late final bool _ownsDatabase;
  late final List<OwnedNotifier> _children;
  ScanPresentation? _view;
  Future<void>? _initializing;
  Future<void>? _archiveIndexPreparation;
  int _scanRequest = 0;
  int? _unifiedScanRequest;
  int? _completedScanRequest;
  bool _gallerySave = false;
  bool _qrAcquiring = false;
  int _qrAcquisitionRevision = 0;
  int _qrContentRevision = 0;
  Future<bool> _qrCheckpointSaved = Future.value(true);
  Future<bool>? _pendingQrClear;
  Future<bool> get qrCheckpointSaved => _qrCheckpointSaved;
  String? _deferredCaptureId;
  Future<void>? _ordinaryStop;
  late final StreamSubscription<NfcAdapterState> _nfcAdapterSubscription;
  NfcAdapterState? _nfcAdapterState;
  int _nfcAdapterRevision = 0;
  late final MemoryPlatform _memory;
  // Android wrappers share one file. Keep only an opaque token so the last
  // accepted save can clean it up after disposal, until another app takes over.
  static final _recoveryOwners = Expando<Object>();
  final _recoveryOwner = Object();
  late final Object _recoveryStoreKey;
  PendingCardSave? _completedCapture;
  RecoveryCapture? recoveredCapture;
  String? recoveryNotice;
  bool recoveryReady = false;
  bool _unreadRecovery = false;
  // Expired or invalid data can be consumed. Only an unread file needs
  // protection from overwrites while the home page shows the warning.
  bool _rejectedRecovery = false;
  String? get unreadRecoveryNotice =>
      _unreadRecovery || _rejectedRecovery ? recoveryNotice : null;
  // A request owns navigation immediately; only discovering a new tag supersedes the capture.
  bool _startupNavigationClaimed = false;
  bool _tagDiscoveredDuringStartup = false;
  bool _preparingRecovery = false;
  Future<bool>? _killPreparation;
  int recoveryTab = 0;
  String? recoveryRoute;
  String? pendingRecoveryRoute;
  bool pendingRecoveryNavigation = false;
  final Map<String, List<String>> recoveryFilters = {};
  Completer<bool>? _recoveredSave;
  bool get savingRecoveredCapture => _recoveredSave != null;

  Future<void> _recoveryIo = Future.value();

  // A QR-only update reads and rewrites the same file used by KILL and NFC.
  // Serialize whole operations so a late write cannot resurrect cleared data.
  Future<T> _withRecoveryStore<T>(Future<T> Function() operation) {
    final result = _recoveryIo.then((_) => operation());
    _recoveryIo = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  bool get _ownsRecoveryStore =>
      identical(_recoveryOwners[_recoveryStoreKey], _recoveryOwner);

  Future<void> _writeOwnedRecovery(RecoveryState state) async {
    // The owner can change while this write waits behind a QR operation.
    if (!_ownsRecoveryStore) return;
    if (disposed) {
      // A failed save may have no other copy after startup consumed the file.
      // Preserve an existing checkpoint verbatim, including unknown fields.
      if (state.capture?.canSave != true ||
          await _memory.readRecovery() != null ||
          !_ownsRecoveryStore) {
        return;
      }
    }
    await _memory.writeRecovery(state.encode());
  }

  Future<void> _clearOwnedRecovery({PendingCardSave? committed}) async {
    if (!_ownsRecoveryStore) return;
    if (disposed && committed != null) {
      // The write outlived the UI. Only consume its original pending read.
      // A new instance may claim the file during either asynchronous step.
      final saved = await _memory.readRecovery();
      if (!_ownsRecoveryStore) return;
      if (saved != null) {
        final capture = (await _decodeRecovery(saved))?.capture;
        final item = capture?.pending;
        if (!_ownsRecoveryStore ||
            capture?.canSave != true ||
            item == null ||
            committed.pendingSaveId.isEmpty ||
            committed.fingerprint.isEmpty ||
            item.pendingSaveId != committed.pendingSaveId ||
            item.fingerprint != committed.fingerprint ||
            item.readAt?.microsecondsSinceEpoch !=
                committed.readAt?.microsecondsSinceEpoch ||
            item.sessionDataJson != committed.sessionDataJson) {
          return;
        }
      }
      // Only a KILL waiting for this recovered save needs a new checkpoint.
      // Use the last QR choice, never the code in an older copy on disk.
      if (_preparingRecovery &&
          identical(recoveredCapture?.pending, committed) &&
          qr.qrRaw?.isNotEmpty == true) {
        try {
          final content = _recoveryState(null).encode();
          await _retryRecoveryIo(
            () => _memory.writeRecovery(content),
            canRetry: () => _preparingRecovery && _ownsRecoveryStore,
          );
          return;
        } catch (_) {
          // A failed replacement must not offer the committed card again.
          if (!_ownsRecoveryStore) return;
        }
      }
      if (saved == null) return;
    }
    await _memory.clearRecovery();
  }

  void _discardRecoveryFile({PendingCardSave? committed}) {
    _unreadRecovery = false;
    unawaited(
      _withRecoveryStore(
        () => _retryRecoveryIo(() => _clearOwnedRecovery(committed: committed)),
      ).catchError((Object _) {}),
    );
  }

  Future<ArchiveSaveResult> saveRecoveredCapture({
    ArchiveConflictPolicy? conflictPolicy,
    String? initialCustomName,
    String? expectedCardId,
  }) async {
    final capture = recoveredCapture;
    final item = capture?.pending;
    if (savingRecoveredCapture ||
        capture == null ||
        !capture.canSave ||
        capture.interrupted ||
        item == null ||
        _preparingRecovery) {
      return ArchiveSaveResult.stale;
    }
    final done = _recoveredSave = Completer<bool>();
    var committed = false;
    archive.pending = item;
    try {
      final result = await archive.savePending(
        item.pendingSaveId,
        capturedParseVersion: capture.snapshotJson == null
            ? null
            : CardSessionSnapshot.decode(capture.snapshotJson!)?.parseVersion,
        conflictPolicy: conflictPolicy ?? settings.archiveConflictPolicy,
        initialCustomName: initialCustomName,
        expectedCardId: expectedCardId,
        onCommitted: () => _discardRecoveryFile(committed: item),
      );
      committed = result.succeeded;
      if (!disposed && identical(capture, recoveredCapture)) {
        if (committed) {
          recoveredCapture = capture.withoutPendingSave(
            result == ArchiveSaveResult.skipped
                ? CaptureSaveDisposition.skipped
                : CaptureSaveDisposition.saved,
            savedBatchId: archive.committedBatchFor(item.pendingSaveId),
          );
        }
        recoveryNotice = switch (result) {
          ArchiveSaveResult.created || ArchiveSaveResult.updated => '这次读取已保存。',
          ArchiveSaveResult.skipped => '已跳过已存在的记录。',
          ArchiveSaveResult.failed => '保存失败，请重试。',
          _ => recoveryNotice,
        };
      }
      return result;
    } finally {
      if (identical(archive.pending, item)) archive.pending = null;
      _recoveredSave = null;
      done.complete(committed);
      notifyListeners();
    }
  }

  void declineRecoveredCapture() {
    if (savingRecoveredCapture ||
        _preparingRecovery ||
        recoveredCapture?.canSave != true) {
      return;
    }
    _discardRecoveryFile();
    recoveredCapture = recoveredCapture?.withoutPendingSave(
      CaptureSaveDisposition.discarded,
    );
    archive.clearSession();
    notifyListeners();
  }

  Future<void> init({Future<void>? afterFirstFrame}) =>
      _initializing ??= Future.wait<void>([
        _restoreStartupSession(),
        _loadBackgroundResources(afterFirstFrame),
      ]);

  // Only the UI entry point defers maintenance. A direct call to init, an
  // explicit lookup or a completed NFC read never requires a Flutter frame.
  Future<void> _loadBackgroundResources(Future<void>? afterFirstFrame) async {
    if (afterFirstFrame != null) await afterFirstFrame;
    if (disposed) return;
    await Future.wait<void>([
      references.initialize(),
      _logger.prune().catchError((Object _) {}),
    ]);
  }

  // Navigation and an explicit request to wait for a tag only need the user's
  // settings and checkpoint. Full init still joins maintenance, and _complete
  // waits for verified reference data before it interprets a new read.
  Future<void> _restoreStartupSession() async {
    final preferences = settings.initialize();
    final restored = _withRecoveryStore(_restoreRecovery);
    Future<void> consume() async {
      if (disposed) return;
      try {
        await _retryRecoveryIo(_clearOwnedRecovery);
      } catch (_) {
        // Cleanup cannot invalidate a successfully restored capture.
      }
    }

    var deferCleanup = false;
    final ready = Future.wait<void>([preferences, restored]).then((_) async {
      if (disposed) return;
      // Reserve cleanup before a listener can queue a fresh checkpoint.
      final deferred = deferCleanup ? _withRecoveryStore(consume) : null;
      recoveryReady = true;
      notifyListeners();
      await deferred;
    });
    final cleanup = _withRecoveryStore(() async {
      if (!await restored) return;
      // Keep the only copy while settings load, but release the queue so
      // clearing or replacing its QR can persist before a possible restart.
      if (!settings.initialized) {
        deferCleanup = true;
        return;
      }
      await ready;
      await consume();
    });
    await Future.wait([ready, cleanup]);
  }

  Future<void> checkReferenceUpdatesAtStartup() => _startupReferenceUpdates
      ? referenceUpdates.checkAtStartup()
      : Future.value();

  /// A route the user has chosen takes precedence over a pending startup route.
  void claimStartupNavigation() {
    if (recoveryReady) return;
    _startupNavigationClaimed = true;
    if (!pendingRecoveryNavigation) return;
    pendingRecoveryNavigation = false;
    pendingRecoveryRoute = null;
    recoveryRoute = null;
    recoveryTab = 0;
    recoveryFilters.clear();
  }

  Future<T> _retryRecoveryIo<T>(
    Future<T> Function() operation, {
    bool Function()? canRetry,
  }) async {
    try {
      return await operation();
    } on PlatformException catch (error) {
      if (error.code != 'RECOVERY_IO_FAILED' ||
          !(canRetry?.call() ?? !disposed)) {
        rethrow;
      }
      return operation();
    }
  }

  static RecoveryState? _decodeCheckpoint(String text) {
    try {
      return RecoveryState.decode(text);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static Future<RecoveryState?> _decodeRecovery(String saved) async {
    if (saved.length <= 32 * 1024) return _decodeCheckpoint(saved);
    return compute(
      _decodeCheckpoint,
      saved,
      debugLabel: 'TrafArch restore checkpoint',
    );
  }

  // A successfully read checkpoint is consumed even if invalid or expired.
  // A missing file or a failed read must never schedule a deletion.
  Future<bool> _restoreRecovery() async {
    final RecoveryState? state;
    try {
      final saved = await _retryRecoveryIo(_memory.readRecovery);
      if (saved == null || disposed) return false;
      state = await _decodeRecovery(saved);
    } on MissingPluginException {
      return false;
    } catch (_) {
      // The file may still contain the only copy of a pending read. Never
      // clear it or write an empty checkpoint over it on a storage failure.
      if (!disposed && !_tagDiscoveredDuringStartup) {
        _unreadRecovery = true;
        recoveryNotice = '暂时无法读取上次现场。请重启应用重试，再次贴卡会替换上次现场。';
      }
      return false;
    }
    if (disposed) return false;
    if (state == null) {
      if (!_tagDiscoveredDuringStartup) {
        _rejectedRecovery = true;
        recoveryNotice = '上次现场无法恢复或已过期，请重新读取。';
      }
      return true;
    }
    try {
      if (state.qrBytes case final bytes? when _qrContentRevision == 0) {
        qr.restoreQrBytes(bytes, state.qrCapturedAt);
      }
      if (_tagDiscoveredDuringStartup) return true;
      recoveredCapture = state.capture;
      if (!_startupNavigationClaimed) {
        recoveryTab = state.tab;
        recoveryRoute = state.route;
        pendingRecoveryRoute = state.route;
        pendingRecoveryNavigation = true;
        recoveryFilters.addAll(state.filters);
      }
      scan.autoScanConsumed = true;
      final capture = state.capture;
      _rejectedRecovery = state.captureRejected || state.pendingRejected;
      recoveryNotice = state.captureRejected
          ? '上次读卡结果无法恢复，请重新贴卡读取。'
          : state.pendingRejected
          ? '上次读卡信息无法核对，结果只能查看。请重新贴卡后保存。'
          : capture != null && capture.interrupted
          ? capture.frames.isEmpty
                ? '上次读取已中断，请重新贴卡读取。'
                : '上次读取已中断，请重新贴卡读取。已获取的原始证据已保留。'
          : _startupNavigationClaimed
          ? null
          : '已恢复上次页面与读取结果。';
    } catch (_) {
      if (!disposed && !_tagDiscoveredDuringStartup) {
        _rejectedRecovery = true;
        recoveryNotice = '上次现场无法恢复或已过期，请重新读取。';
      }
    }
    return true;
  }

  /// Standard Android pressure and HONOR TRIM share safe, rebuildable caches.
  /// The KILL path has its own deadline; NFC's physical close remains truthful
  /// and may continue after the memory callback, without blocking its reply.
  Future<bool> handleMemoryPressure(bool kill) {
    if (disposed) return Future.value(false);
    if (kill) {
      return _killPreparation ??= _prepareRecovery().whenComplete(() {
        _killPreparation = null;
      });
    }
    try {
      references.releaseMemory();
      PaintingBinding.instance.imageCache.clear();
      return Future.value(true);
    } catch (_) {
      return Future.value(false);
    }
  }

  RecoveryState _recoveryState(RecoveryCapture? capture) => RecoveryState(
    savedAt: DateTime.now(),
    tab: recoveryTab,
    route: recoveryRoute,
    capture: capture,
    qrBytes: qr.qrRaw,
    qrCapturedAt: qr.capturedAt,
    filters: Map.of(recoveryFilters),
  );

  Future<bool> _prepareRecovery() async {
    // Never overwrite an unconsumed recovery file during cold-start loading.
    if (!recoveryReady || !_ownsRecoveryStore) return false;
    _preparingRecovery = true;
    if (scan.listening) unawaited(stopListening());
    // A checkpoint request does not dismiss an open scanner or picker. If
    // the process survives, an active route may still publish its result.
    const budget = Duration(milliseconds: 1800);
    final elapsed = Stopwatch()..start();
    final logIssueBeforeRecovery = _logger.issueRevision;
    // A choice can already fail while waiting for a save or a QR clear.
    final consentFailures = settings.consentFailureRevision?.call();
    try {
      // Queue a fresh checkpoint after the save's post-commit cleanup. A
      // rolled-back transaction must leave the previous checkpoint usable.
      if (_recoveredSave case final save?) {
        final committed = await save.future.timeout(budget);
        // Disposal leaves a stale pending capture in memory. Its transaction
        // already queued the cleanup and any independent QR handoff.
        if (committed && disposed) {
          await _recoveryIo.timeout(budget - elapsed.elapsed);
          return false;
        }
      }
      final active =
          scan.scanning || (_gallerySave && !hasCompletedRead && scanning);
      // A stopped session keeps its tag and received frames. Only a read
      // accepted after the close barrier can be restored as a result.
      final interrupted = active || (!hasCompletedRead && scan.tag != null);
      // Only a completed capture can regain a save action. An active radio
      // session must stop immediately even while an older archive write settles.
      final captureId = _completedCapture?.pendingSaveId;
      var pending = archive.pending;
      if (!interrupted &&
          captureId != null &&
          archive.savingCapture(captureId)) {
        pending = await archive
            .finishCaptureForRecovery(captureId)
            .timeout(budget - elapsed.elapsed);
      }
      final capture =
          recoveredCapture ??
          (scan.tag != null || scan.outcome != null || interrupted
              ? RecoveryCapture(
                  readAt:
                      _completedCapture?.readAt ??
                      scan.tag?.timestamp ??
                      DateTime.now(),
                  summary: {
                    if (octopusBalanceText case final octopusBalance?)
                      'balanceText': octopusBalance
                    else if (_view?.balanceInterpretation case final balance?)
                      'balanceText': balance.accountBalanceText,
                    if (isOctopusCard)
                      if (currentOctopusResult?.purseValue.includingReserveMinor
                          case final int inclusive)
                        'octopusInclusiveBalanceMinor': inclusive,
                    if (scan.outcome case final result?) ...{
                      ...captureCardInfo(
                        result,
                        includeApplications:
                            _completedCapture?.sessionDataJson == null,
                      ),
                      'decoded': captureReadResult(result),
                    },
                    if (suicaTrips.isNotEmpty)
                      'suicaTrips': [
                        for (final trip in suicaTrips) trip.toJson(),
                      ],
                    if (_completedCapture case final item?) ...{
                      'cardName': item.displayName,
                      'cardNumber': item.cardNumber,
                      'balanceFen': item.balanceFen,
                      'currencyCode': item.currencyCode,
                    },
                  },
                  frames: [for (final frame in scan.frames) frame.toJson()],
                  snapshotJson: _completedCapture?.sessionDataJson,
                  pending: pending ?? _completedCapture,
                  canSave: !interrupted && pending != null,
                  saveDisposition: pending == null && !interrupted
                      ? archive.saveDisposition
                      : null,
                  savedBatchId: archive.committedBatchFor(captureId),
                  interrupted: interrupted,
                )
              : null);
      // Synchronous invalidation prevents any late result from publishing or
      // issuing another APDU. Do not await the native ten-second close barrier.
      if (active || _unifiedScanRequest != null) {
        unawaited(stop());
      }
      // The UI hides the code immediately. A failed clear can still roll it
      // back, so never persist that transient empty state as a full checkpoint.
      while (_pendingQrClear != null) {
        await _pendingQrClear!.timeout(budget - elapsed.elapsed);
      }
      var savedQrRevision = _qrContentRevision;
      final state = _recoveryState(capture);
      var consentSaved = await settings
          .finishWrites(
            waitingFor: [
              if (!_unreadRecovery)
                _withRecoveryStore(() => _writeOwnedRecovery(state)),
              flushDiagnostics(),
              archive.finishWrites(),
              archiveTransfer.finishWrites(),
            ],
          )
          .timeout(budget - elapsed.elapsed);
      // Changes accepted during the initial write are serialized behind it.
      // Never acknowledge an obsolete checkpoint as the final result.
      while (savedQrRevision != _qrContentRevision) {
        savedQrRevision = _qrContentRevision;
        final replacement = _qrCheckpointSaved;
        // The user can change a preference during this extra write as well.
        // Include the replacement in the settings queue's final recheck.
        final (replaced, preferencesSaved) = await (
          replacement,
          settings.finishWrites(waitingFor: [replacement]),
        ).wait.timeout(budget - elapsed.elapsed);
        if (!replaced) return false;
        if (!preferencesSaved) consentSaved = false;
      }
      return !disposed &&
          _ownsRecoveryStore &&
          !_unreadRecovery &&
          consentSaved &&
          consentFailures == settings.consentFailureRevision?.call() &&
          !settings.hasUnsavedSettings &&
          _logger.issueRevision == logIssueBeforeRecovery;
    } catch (_) {
      return false;
    } finally {
      _preparingRecovery = false;
      if (!disposed && foregroundSupported) notifyListeners();
    }
  }

  Future<void> _complete(
    CardReadOutcome result,
    String id,
    DateTime readAt,
    bool Function() isCurrent,
  ) async {
    // Acquisition has already finished. Reference initialization never blocks
    // SELECT/READ APDUs or requires an active card to remain in the field.
    await Future.wait([references.initialize(), settings.initialize()]);
    if (!isCurrent()) return;
    final knowledge = references.knowledge ?? KnowledgeBase.empty();
    final busSupplements = switch (result) {
      TransitReadOutcome(:final card)
          when CardParserIds.isTUnionFamily(card.parserId) =>
        await supplementBusCycles(
          knowledge: knowledge,
          records: card.transitProcessRecords,
          open: openDownloadedBusTuWithIdentity,
        ),
      _ => null,
    };
    if (!isCurrent()) return;
    if (result case TransitReadOutcome(:final applications)) {
      identifyTftTerminals(applications, knowledge.tuLookup);
    }
    final view = ScanPresentation(
      result,
      knowledge,
      tag: scan.tag,
      busSupplements: busSupplements?.locations ?? const {},
      busSupplementIdentity: busSupplements?.identity,
    );
    _view = view;
    final deferSave = _gallerySave;
    if (deferSave) _deferredCaptureId = id;
    for (final trip in view.suicaTrips) {
      scan.addStructuredDiagnostic(id, 'parser_record', {
        'parserId': 'felica.suica',
        'fieldCategory': 'journeyPresentation',
        'fields': trip.toJson(),
      });
    }
    _stageCapture(view, id, readAt, prepareSave: !deferSave);
    if (view.parsedCard case final parsed?) {
      final identified = archive.identified;
      scan.addStructuredDiagnostic(id, 'card_info', {
        'cardNumber':
            identified?.cardNumber ??
            parsed.localCard?.info.cardNumber ??
            view.cityUnionPublicInfo?.cityCardNumber ??
            parsed.info.displayCardNumber,
        'applicationSerialRaw': parsed.info.applicationSerial,
        'cardName':
            identified?.displayName ??
            view.knowledge.cardPrefixes
                .lookupByIssuerId(parsed.info.issuerId)
                ?.cardName ??
            view.cityUnionCard?.cardName ??
            parsed.localCard?.info.cardKindLabel ??
            parsed.parserName,
        'cardType': identified?.identity.cardType ?? parsed.parserId,
        'cardTypeLabel': identified == null
            ? parsed.parserName
            : cardTypeLabel(identified.identity.cardType),
        'cardFamily': view.analysis?.identity.cardFamily,
        'cardKindRaw': parsed.info.cardKind,
        'cardTypeRaw': parsed.info.cardTypeId,
        'parserId': parsed.parserId,
        'parserName': parsed.parserName,
        'selectedAid': parsed.selectedAidHex,
        'identificationState': 'resolved',
      });
      final balance = view.balanceInterpretation;
      final display = balance?.isOctopusTunion == true
          ? balance!.accountBalanceText
          : parsed.info.balanceFen == null
          ? 'n/a'
          : '${view.cardCurrency.symbol}${(parsed.info.balanceFen! / 100).toStringAsFixed(2)}';
      scan.addDiagnostic(
        '== 余额核对：parser=${parsed.parserId}; aid=${parsed.selectedAidHex}; '
        'parsedFen=${parsed.info.balanceFen}; '
        'display=$display; '
        'archiveFen=${archive.pending?.balanceFen}; cuFen=${parsed.cityUnionBalanceFen}; '
        'analysisFen=${view.analysis?.wallet.balanceFen}; '
        'accountCurrency=${balance?.accountCurrency}; '
        'accountBalanceMinor=${balance?.accountBalanceMinor}; '
        'balanceRole=${balance?.semantics.name} ==',
      );
    }
    notifyListeners();
  }

  CardRepository get cardRepository => archive.repository;
  PendingCardSave? get pendingCardSave => archive.pending;
  PendingCardSave? get completedCardCapture => _completedCapture;
  String? get lastCardFingerprint => archive.fingerprint;
  IdentifiedCard? get lastIdentified => archive.identified;
  NfcScanResult? get lastResult => scan.tag;
  bool get hasCompletedRead => _completedScanRequest != null;
  bool get nfcHardwareUnavailable =>
      _nfcAdapterState == NfcAdapterState.unavailable;
  bool? _felicaReaderSupport;
  bool? get felicaReaderSupported =>
      nfcHardwareUnavailable ? false : _felicaReaderSupport;

  Future<void> _loadFelicaReaderSupport(Future<bool?> Function() query) async {
    final supported = await query();
    if (disposed || _felicaReaderSupport == supported) return;
    _felicaReaderSupport = supported;
    notifyListeners();
  }

  String? get nfcUnavailableMessage => switch (_nfcAdapterState) {
    NfcAdapterState.disabled => '请先打开系统 NFC',
    NfcAdapterState.unavailable => '当前设备没有 NFC',
    _ => null,
  };

  void _onNfcAdapterState(NfcAdapterState state) {
    if (disposed || _nfcAdapterState == state) return;
    _nfcAdapterRevision++;
    _nfcAdapterState = state;
    if (state == NfcAdapterState.enabled) {
      scan.adapterEnabled();
    } else if (!finishingReadLocally && (scan.listening || scanning)) {
      // Invalidate the attempt now; a quick retry still joins its physical close.
      unawaited(stop());
    }
    notifyListeners();
  }

  bool get nfcReleaseFailed => scan.releaseError != null;
  bool get scanning => _unifiedScanRequest != null || scan.scanning;

  // The physical close precedes processing. Neither local analysis nor the
  // ensuing archive write needs a tag or an enabled adapter.
  bool get finishingReadLocally =>
      !nfcReleaseFailed &&
      (scan.phase == ScanPhase.processing ||
          (_unifiedScanRequest != null &&
              _unifiedScanRequest == _completedScanRequest));

  bool get isOctopusCard =>
      (parsedCard != null &&
          BalanceInterpretation.fromParsedCard(parsedCard!).isOctopusTunion) ||
      switch (felicaResult) {
        final f? when f.systemResults.isNotEmpty =>
          f.cardProductType.isOctopusFamily &&
              f.systemResults[0x8008]?.cardProductType.isOctopusFamily == true,
        final f? =>
          f.cardProductType.isOctopusFamily && f.systemCodes.contains(0x8008),
        null => false,
      };
  OctopusBalanceResult? get currentOctopusResult => _view?.octopusBalance;

  String? get octopusBalanceText {
    if (!isOctopusCard) return null;
    final result = currentOctopusResult;
    final primary = switch (result?.balanceMinor) {
      final hkd? => _formatHkdMinor(hkd),
      null when result != null => '港币净余额未知（卡类未确认）',
      _ => '港币余额未读取',
    };
    final card = parsedCard;
    final tu =
        card != null &&
            BalanceInterpretation.fromParsedCard(card).isOctopusTunion
        ? card.info.balanceFen
        : null;
    return tu == null
        ? primary
        : '$primary (￥${(tu / 100).toStringAsFixed(2)})';
  }

  int? get readProgress => scan.progress;
  String? get error => scan.error ?? scan.releaseError;
  ParsedCard? get parsedCard => _view?.parsedCard;
  CardProviderInfo? get cardProviders => _view?.cardProviders;
  List<ApplicationEvidence> get applications => _view?.applications ?? const [];
  ReadResult? get localReadResult => _view?.localReadResult;
  FelicaScanResult? get felicaResult => _view?.felicaResult;
  List<SuicaTripPresentation> get suicaTrips => _view?.suicaTrips ?? const [];
  TUnionCardInfo? get cardInfo => _view?.cardInfo;
  List<TUnionTransaction> get transactions => _view?.transactions ?? const [];
  List<TUnionProcessRecord> get transitProcessRecords =>
      _view?.transitProcessRecords ?? const [];
  TransitRecord? get railTransitRecord => _view?.railTransitRecord;
  BusTransitRecord? get busTransitRecord => _view?.busTransitRecord;
  bool get cityUnionDetected => _view?.cityUnionDetected ?? false;
  List<CityUnionFileView> get cityUnionFiles =>
      _view?.cityUnionFiles ?? const [];
  Currency get accountCurrency => _view?.accountCurrency ?? Currency.cny;
  Currency get cardCurrency => _view?.cardCurrency ?? Currency.cny;
  ShanghaiBalanceDisplay get balanceDisplay => ShanghaiBalanceDisplay.forCard(
    includeShanghaiOverdraft: includeShanghaiOverdraft,
    parserId: parsedCard?.parserId,
    applicationId: parsedCard?.selectedAidHex,
    cardType: lastIdentified?.identity.cardType,
    currencyCode: cardCurrency.code,
  );
  String? get cardCityCode => _view?.cardCityCode;
  bool isRemoteUse(String? code) => _view?.isRemoteUse(code) ?? false;
  CardAnalysisResult? get analysis => _view?.analysis;
  KnowledgeBase? get knowledgeBase => references.knowledge;
  bool get loggingEnabled => settings.loggingEnabled;
  bool get includeShanghaiOverdraft => settings.includeShanghaiOverdraft;
  bool get includeOctopusOverdraft => settings.includeOctopusOverdraft;
  bool get exportingLog => diagnostics.exportingLog;
  String? get logExportMessage => diagnostics.logExportMessage;
  bool get logExportFailed => diagnostics.logExportFailed;

  /// The release disables this feature without changing stored preferences.
  bool get autoSaveEnabled => settings.autoSaveEnabled;
  bool get foregroundSupported => supportsForegroundReading(scan.channel);
  bool get canListen =>
      foregroundSupported &&
      recoveryReady &&
      (_nfcAdapterState == NfcAdapterState.enabled ||
          (_nfcAdapterState == null &&
              scan.channel is! MethodChannelNfcChannel)) &&
      !disposed &&
      !_preparingRecovery &&
      !savingRecoveredCapture &&
      !_qrAcquiring &&
      !scanning &&
      _ordinaryStop == null &&
      !nfcReleaseFailed;

  Future<NfcScanResult?> waitForTag({bool silentRetry = false}) async {
    if (!canListen) return null;
    final adapterRevision = _nfcAdapterRevision;
    try {
      return await scan.waitForTag(silentRetry: silentRetry);
    } on PlatformException catch (failure) {
      if (failure.code == 'NFC_DISABLED' || failure.code == 'NFC_UNAVAILABLE') {
        // Discovery errors may wait for a physical close. A newer power
        // event can already have brought the reader back online.
        if (adapterRevision != _nfcAdapterRevision) return null;
        _onNfcAdapterState(
          failure.code == 'NFC_DISABLED'
              ? NfcAdapterState.disabled
              : NfcAdapterState.unavailable,
        );
        return null;
      }
      rethrow;
    }
  }

  Future<void> stopListening() async {
    if (scan.listening || scan.releasing) await _stopOrdinaryScan();
    if (_ordinaryStop case final closing?) await closing;
  }

  ArchiveConflictPolicy get archiveConflictPolicy =>
      settings.archiveConflictPolicy;
  bool get monetEnabled => settings.monetEnabled;
  bool get hapticEnabled => settings.hapticEnabled;
  List<String> get apduLog => scan.trace;
  JtT1179QrData? get qrData => qr.qrData;
  List<int>? get qrRaw => qr.qrRaw;
  String? get qrError => qr.qrError;
  bool get hasQrData => qr.hasQrData;
  bool get qrAcquiring => _qrAcquiring;

  Future<bool> runQrAcquisition(
    Future<void> Function(bool Function()) acquire,
  ) async {
    // Reserve the user's tap while a checkpoint is in flight. The wait
    // below still precedes opening the camera or picker and is cancellable.
    if (disposed || _qrAcquiring) return false;
    _qrAcquiring = true;
    final revision = ++_qrAcquisitionRevision;
    final contentBeforeAcquisition = _qrContentRevision;
    bool isCurrent() => !disposed && revision == _qrAcquisitionRevision;
    notifyListeners();
    try {
      // Local processing starts only after a confirmed NFC close. Cancelling
      // it here would discard the card when the camera or picker opens.
      if (!finishingReadLocally) await stop();
      if (_killPreparation case final preparing?) await preparing;
      if (!isCurrent() || nfcReleaseFailed) return false;
      await acquire(isCurrent);
      // Startup may still own the recovery queue. A caller that only
      // acquires the bytes must not hold the scanner open until restore ends.
      if (recoveryReady &&
          isCurrent() &&
          contentBeforeAcquisition != _qrContentRevision) {
        await _qrCheckpointSaved;
      }
      return true;
    } finally {
      _qrAcquiring = false;
      notifyListeners();
    }
  }

  String? cityNameOf(String? code) => references.cityNameOf(code);
  String? cuCityNameOf(String? code) => references.cuCityNameOf(code);
  CardPrefixInfo? cardPrefixByIssuerId(String? issuerId) =>
      references.cardPrefixByIssuerId(issuerId);
  String? resolveCuStationName(
    String? terminalNumber, {
    String? cityCode,
    int? decodedCarrierType,
    DateTime? transactionTime,
  }) => references.resolveCuStationName(
    terminalNumber,
    cityCode: cityCode,
    decodedCarrierType: decodedCarrierType,
    transactionTime: transactionTime,
  );
  bool _parseQr(bool Function() parse) {
    _qrContentRevision++;
    final parsed = parse();
    // Startup may read a checkpoint but fail to remove it. Queue behind
    // that read and update any surviving copy, just as for a later scan.
    if (recoveryReady || _initializing != null) {
      _qrCheckpointSaved = _replaceCheckpointQr(qr.qrRaw, qr.capturedAt);
    }
    return parsed;
  }

  bool parseQrBytes(List<int> bytes, {DateTime? capturedAt}) =>
      _parseQr(() => qr.parseQrBytes(bytes, capturedAt: capturedAt));
  bool parseQrText(String input) => _parseQr(() => qr.parseQrText(input));

  Future<bool> _replaceCheckpointQr(
    List<int>? bytes,
    DateTime? capturedAt,
  ) async {
    try {
      return await _withRecoveryStore(() async {
        if (!_ownsRecoveryStore) return false;
        final text = await _memory.readRecovery();
        if (!_ownsRecoveryStore) return false;
        if (text == null) return true;
        final checkpoint = jsonDecode(text) as Map<String, dynamic>;
        if (bytes == null && checkpoint['qrBytes'] == null) return true;
        checkpoint['qrBytes'] = bytes;
        if (bytes == null || capturedAt == null) {
          checkpoint.remove('qrCapturedAt');
        } else {
          checkpoint['qrCapturedAt'] = capturedAt.toUtc().toIso8601String();
        }
        await _memory.writeRecovery(jsonEncode(checkpoint));
        return _ownsRecoveryStore;
      });
    } catch (_) {
      return false;
    }
  }

  Future<bool> clearQr({void Function()? onFailure}) async {
    _qrAcquisitionRevision++;
    // A second tap can arrive before the clear button disappears. Only the
    // original operation owns the bytes needed to roll back a failed write.
    final clearing = _pendingQrClear;
    if (clearing != null && qr.qrRaw == null && qr.qrError == null) {
      return clearing;
    }
    final previous = qr.qrRaw;
    final capturedAt = qr.capturedAt;
    final revision = ++_qrContentRevision;
    final write = _qrCheckpointSaved = _replaceCheckpointQr(null, null);
    _pendingQrClear = write;
    qr.clearQr();
    final saved = await write;
    if (identical(_pendingQrClear, write)) _pendingQrClear = null;
    if (!saved && !disposed && revision == _qrContentRevision) {
      if (previous != null && qr.qrRaw == null) {
        qr.restoreQrBytes(previous, capturedAt);
      }
      onFailure?.call();
    }
    return saved;
  }

  Future<void> setLoggingEnabled(bool enabled) {
    final write = settings.setLoggingEnabled(enabled);
    if (enabled) scan.refreshWaitingDiagnostics();
    return write;
  }

  Future<void> setAutoSaveEnabled(bool enabled) =>
      settings.setAutoSaveEnabled(enabled);
  Future<void> setArchiveConflictPolicy(ArchiveConflictPolicy policy) =>
      settings.setArchiveConflictPolicy(policy);
  Future<void> setMonetEnabled(bool enabled) =>
      settings.setMonetEnabled(enabled);
  Future<void> setHapticEnabled(bool enabled) =>
      settings.setHapticEnabled(enabled);
  Future<void> setIncludeShanghaiOverdraft(bool enabled) =>
      settings.setIncludeShanghaiOverdraft(enabled);
  Future<void> setIncludeOctopusOverdraft(bool enabled) =>
      settings.setIncludeOctopusOverdraft(enabled);
  Future<bool> openFeedbackEmail(String address) =>
      settings.openFeedbackEmail(address);
  Future<void> openWebLink(Uri url) => settings.openWebLink(url);
  Future<LogExportResult?> exportLog({Set<String>? sessionIds}) =>
      diagnostics.exportLog(sessionIds: sessionIds);
  Future<void> scanOnce() => _scanOnce();
  Future<void> scanOnceForGallery({NfcScanResult? discovered}) =>
      _scanOnce(gallerySave: true, discovered: discovered);

  Future<void> _scanOnce({
    bool gallerySave = false,
    NfcScanResult? discovered,
  }) async {
    if (_qrAcquiring || nfcUnavailableMessage != null) return;
    final request = ++_scanRequest;
    if (disposed || _preparingRecovery || savingRecoveredCapture) return;
    bool current() => !disposed && request == _scanRequest;
    claimStartupNavigation();
    final supersedesRead =
        _unifiedScanRequest != null ||
        scan.scanning ||
        (discovered == null && scan.listening);
    _unifiedScanRequest = request;
    notifyListeners();
    try {
      if (supersedesRead || scan.releasing || scan.releaseError != null) {
        await _stopOrdinaryScan();
      }
      if (_ordinaryStop case final closing?) await closing;
      if (!current() || nfcReleaseFailed) return;
      // Keep the initialized ordinary reader's synchronous discovery start.
      if (!settings.initialized) await settings.initialize();
      if (!current()) return;
      _gallerySave = gallerySave;
      // scanOnce completes only after its physical NFC close barrier.
      await scan.scanOnce(discovered: discovered);
      if (!current() || scan.releaseError != null) return;
      final view = _view;
      if (view == null ||
          !current() ||
          nfcReleaseFailed ||
          scan.phase != ScanPhase.complete ||
          !identical(_view, view)) {
        return;
      }
      _completedScanRequest = request;
      if (_deferredCaptureId case final id?) {
        _stageCapture(view, id, scan.tag!.timestamp);
      }
      if (current()) {
        await archive.autoSave(
          policy: settings.archiveConflictPolicy,
          existingOnly: !autoSaveEnabled,
        );
      }
    } finally {
      if (_unifiedScanRequest == request) {
        _unifiedScanRequest = null;
        if (!disposed) notifyListeners();
      }
    }
  }

  void _stageCapture(
    ScanPresentation view,
    String id,
    DateTime readAt, {
    bool prepareSave = true,
  }) {
    archive.stage(
      view,
      id,
      readAt,
      scan.frames,
      metadataIssues: scan.tag?.metadataIssues ?? const [],
      prepareSave: prepareSave,
    );
    _completedCapture = archive.pending;
  }

  Future<void> flushDiagnostics() => _logger.flush();
  Future<void> stop() async {
    _scanRequest++;
    _unifiedScanRequest = null;
    await _stopOrdinaryScan();
  }

  Future<void> _stopOrdinaryScan() {
    if (_ordinaryStop case final pending?) return pending;
    final done = Completer<void>();
    // Reserve before scan.stop notifies listeners, so a reentrant request joins
    // the same native close instead of clearing the current close owner.
    final stopping = done.future.whenComplete(() {
      _ordinaryStop = null;
      if (!disposed && foregroundSupported) notifyListeners();
    });
    _ordinaryStop = stopping;
    scan.stop().then(done.complete, onError: done.completeError);
    return stopping;
  }

  Future<bool> acceptPendingSave(String id) async =>
      (await savePendingCard(id)).succeeded;

  Future<ArchiveSaveResult> savePendingCard(
    String id, {
    ArchiveConflictPolicy? conflictPolicy,
    String? initialCustomName,
    String? expectedCardId,
  }) {
    if (_preparingRecovery) return Future.value(ArchiveSaveResult.stale);
    final policy = conflictPolicy ?? settings.archiveConflictPolicy;
    final item = archive.pending;
    return archive.savePending(
      id,
      conflictPolicy: policy,
      initialCustomName: initialCustomName,
      expectedCardId: expectedCardId,
      onCommitted: () => _discardRecoveryFile(committed: item),
    );
  }

  /// Keep the ordinary recovery check lightweight. Imported cards may still
  /// have their original identity until the first confirmed NFC overwrite.
  Future<bool> hasArchiveSaveTarget(PendingCardSave capture) async =>
      await archive.cardExists(capture.fingerprint) ||
      await archive.repository.matchImportedRead(capture) != null;

  // A claimed capture temporarily disappears from pending while the write can
  // still fail and restore it. Observe the completed write before deciding.
  Future<void> _ensureInstallSafe() async {
    void checkActivity() {
      if (disposed ||
          !recoveryReady ||
          _preparingRecovery ||
          pendingRecoveryNavigation ||
          scanning ||
          scan.listening ||
          qrAcquiring ||
          archiveTransfer.busy ||
          exportingLog) {
        throw const UpdateFailure('请先完成当前操作，再继续安装');
      }
    }

    checkActivity();
    final bool confirmed;
    try {
      confirmed = await settings
          .finishWrites(
            waitingFor: [
              archive.finishWrites(),
              archiveTransfer.finishWrites(),
              if (_recoveredSave case final saving?) saving.future,
            ],
          )
          .timeout(const Duration(seconds: 5));
    } on TimeoutException {
      throw const UpdateFailure('正在保存，完成后可继续安装');
    } catch (_) {
      throw const UpdateFailure('保存未完成，请先检查读卡结果');
    }
    checkActivity();
    if (!confirmed) {
      throw const UpdateFailure('隐私设置尚未保存，请先检查 Firebase 分析开关');
    }
    if (savingRecoveredCapture ||
        pendingCardSave != null ||
        recoveredCapture?.canSave == true) {
      throw const UpdateFailure('请先处理未保存的读卡结果');
    }
    if (settings.hasUnsavedSettings) {
      throw const UpdateFailure('部分设置尚未保存，请先到设置页点「重试保存」');
    }
  }

  Future<void> _closeStorage() async {
    await scan.finishPending();
    await settings.finishWrites();
    await archive.finishWrites();
    await archiveTransfer.finishWrites();
    await _archiveIndexPreparation;
    if (_ownsDatabase) await _database.close();
    await _logger.close();
  }

  @override
  void dispose() {
    appUpdate?.dispose();
    updateChannel?.dispose();
    referenceUpdates.dispose();
    unawaited(_nfcAdapterSubscription.cancel());
    if (_ownsRecoveryStore) _memory.dispose();
    for (final child in _children) {
      child.removeListener(notifyListeners);
    }
    scan.dispose();
    archive.dispose();
    archiveTransfer.dispose();
    references.dispose();
    settings.dispose();
    qr.dispose();
    diagnostics.dispose();
    unawaited(_closeStorage());
    super.dispose();
  }
}

String _formatHkdMinor(int minor) {
  final sign = minor < 0 ? '-' : '';
  final cents = minor.abs();
  return 'HK\$$sign${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';
}
