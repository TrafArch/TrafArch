part of 'gallery_app.dart';

extension _ForegroundReading on _GalleryLiveRead {
  bool get _sensitive =>
      _holds > 0 ||
      openingQr ||
      app.qrAcquiring ||
      app.archiveTransfer.busy ||
      navigation.faceCrop?.editing == true ||
      switch (navigation.overlay) {
        GalleryOverlay.face ||
        GalleryOverlay.rename ||
        GalleryOverlay.save ||
        GalleryOverlay.delete ||
        GalleryOverlay.importPreview => true,
        _ => false,
      };

  bool get _canDiscover =>
      !_disposed &&
      _host?.mounted == true &&
      _hostVisible &&
      _foreground &&
      !_sensitive &&
      !_presentingUpdate &&
      !_closing &&
      app.canListen;

  bool get _eligible =>
      _canDiscover &&
      _attempt == null &&
      navigation.page == GalleryPage.home &&
      !busy &&
      _guiding;

  bool get _homeVisible =>
      _hostVisible &&
      navigation.page == GalleryPage.home &&
      navigation.overlay == null;

  bool get _homeRetryVisible =>
      _homeVisible &&
      _foreground &&
      !_sensitive &&
      !_presentingUpdate &&
      app.nfcUnavailableMessage == null;

  // A failed wait clears listening before its close acknowledgement.
  // Suspending that guide must invalidate the old reply too.
  bool get _hasPendingWait =>
      app.scan.listening || (_guiding && app.scan.releasing);

  // Coalesce navigation, lifecycle and app notifications. In particular a
  // stop must settle before a resumed reader can claim a fresh session ID.
  void _scheduleListening() {
    if (_disposed) return;
    // A root dialog can cover Home and disappear before NFC closes
    // without changing the selected page or its overlays.
    if (openingQr && !_homeVisible) _qrOpenInterrupted = true;
    if (!app.foregroundSupported) return;
    // A retry can still be waiting for the old handle's close. Remember even
    // a brief trip away before coalescing navigation or lifecycle changes.
    if (_closing && !_homeRetryVisible) _guideRevision++;
    if (_scheduled) return;
    _scheduled = true;
    _listeningZone.scheduleMicrotask(() {
      _scheduled = false;
      if (_disposed) return;
      if (!_eligible) {
        // A bounded reconnect owns a single silent discovery. Suspending it
        // must not start another one when a covering route is dismissed.
        if (_reconnectWindow != null) {
          _endGuide();
          _refreshReadUi();
        }
        if (_hasPendingWait) unawaited(_stopWaiting());
        if (!_hostVisible && _needsNfcSession) {
          unawaited(cancel());
        }
        return;
      }
      if (!_waiting && _retry == null) unawaited(_waitForCard());
    });
  }

  Future<void> _stopWaiting() async {
    // A suspended manual guide may resume before its cancelled wait returns.
    if (_guiding) _guideRevision++;
    await app.stopListening();
    _scheduleListening();
  }

  void _endGuide() {
    _guiding = false;
    // A successful tap or a new manual request supersedes the previous
    // discovery hint. Leave unrelated save and undo actions untouched.
    if (_guideErrorToken case final token?) {
      _guideErrorToken = null;
      final context = _host;
      if (context != null && context.mounted) {
        GalleryFeedbackHost.readStatus(context, token, null);
      }
    }
    _reconnectWindow?.cancel();
    _reconnectWindow = null;
    _retry?.cancel();
    _retry = null;
  }

  void _retryInitialConnection() {
    if (_guideRetried ||
        !_canDiscover ||
        navigation.page != GalleryPage.home ||
        app.scan.phase != ScanPhase.failed ||
        !app.scan.lostBeforeFirstResponse) {
      return;
    }
    // The failed physical session has already closed. Arm a fresh discovery
    // immediately, without retrying any command on the failed connection.
    _guideRetried = true;
    _guiding = true;
    promptStage = _ReadPromptStage.reconnecting;
    _reconnectWindow = Timer(const Duration(seconds: 2), () {
      _endGuide();
      _refreshReadUi();
    });
  }

  Future<void> _waitForCard() async {
    _waiting = true;
    final guide = _guideRevision;
    var promoted = false;
    try {
      final tag = await app.waitForTag(silentRetry: _reconnectWindow != null);
      if (tag == null) {
        // An unsolicited native stop must not spin up another discovery.
        if (guide == _guideRevision && _eligible) {
          _endGuide();
          _refreshReadUi();
        }
        return;
      }
      if (!_eligible || !app.scan.listening) {
        await app.stopListening();
        return;
      }
      // The read attempt and native close now own this session. A cancelled
      // exchange may complete after a fresh wait has already started.
      promoted = true;
      _waiting = false;
      await _readCard(discovered: tag);
    } catch (error) {
      // A failed wait can be reported only after its native close returns.
      // The user may already be elsewhere or have requested a new wait.
      if (_disposed || guide != _guideRevision || !promoted && !_eligible) {
        return;
      }
      if (promoted ||
          _guideRetried ||
          error is! PlatformException ||
          error.code != 'NFC_SCAN_FAILED') {
        _endGuide();
        _refreshReadUi();
        _readError(_guideErrorToken = Object(), '读取中断，请点按读取按钮重试');
        return;
      }
      _readError(_guideErrorToken = Object(), '读取中断，请重新贴卡');
      _guideRetried = true;
      _retry = Timer(const Duration(seconds: 1), () {
        _retry = null;
        _scheduleListening();
      });
    } finally {
      if (!promoted) _waiting = false;
      _scheduleListening();
    }
  }

  bool get canPresentUpdate =>
      !_disposed &&
      _host?.mounted == true &&
      _hostVisible &&
      _foreground &&
      !_sensitive &&
      !_closing &&
      !_guiding &&
      _attempt == null &&
      !busy &&
      !app.scanning &&
      !app.exportingLog &&
      app.recoveryReady &&
      !app.savingRecoveredCapture &&
      !app.pendingRecoveryNavigation &&
      navigation.overlay == null;

  /// Yield to a real read. Unlike protect(), never cancel an active attempt.
  Future<bool> presentUpdate(Future<void> Function() show) async {
    if (_presentingUpdate || !canPresentUpdate) return false;
    _presentingUpdate = true;
    try {
      if (app.scan.listening) await app.stopListening();
      if (!canPresentUpdate || app.scan.listening) return false;
      await show();
      return true;
    } finally {
      _presentingUpdate = false;
      _scheduleListening();
    }
  }

  /// Keep a write flow protected from the picker until its confirmation and
  /// transaction finish. A transfer's individual busy intervals have gaps.
  Future<T> protect<T>(Future<T> Function() operation) async {
    _holds++;
    try {
      if (app.scan.listening) await app.stopListening();
      if (_needsNfcSession) await cancel();
      return await operation();
    } finally {
      _holds--;
      _scheduleListening();
    }
  }

  void _readError(Object token, String message) {
    final context = _host;
    if (context == null || !context.mounted) return;
    GalleryFeedbackHost.readStatus(
      context,
      token,
      message,
      type: GalleryFeedbackType.error,
      lifetime: const Duration(seconds: 2),
    );
  }

  void _declineConflict() {
    final pending = _conflict;
    if (pending != null && !pending.isCompleted) pending.complete(false);
  }

  Future<bool> _askUpdate(Object token, String name) async {
    final context = _host;
    if (context == null || !context.mounted) return false;
    final answer = _conflict = Completer<bool>();
    GalleryFeedbackHost.readStatus(
      context,
      token,
      '“$name”已在卡包中',
      actionLabel: '更新',
      onAction: () {
        if (!answer.isCompleted) answer.complete(true);
      },
      onClosed: _declineConflict,
    );
    final update = await answer.future;
    if (identical(_conflict, answer)) _conflict = null;
    return update;
  }

  Future<void> _readCard({NfcScanResult? discovered}) async {
    final token = _attempt = Object();
    _endGuide();
    _error = null;
    _attemptStartedWith = _readStamp(app);
    promptStage = discovered == null
        ? _ReadPromptStage.waiting
        : _ReadPromptStage.reading;
    _ledgerInput = null;
    _readLedger = null;
    _freshCurrent = false;
    bool current() => !_disposed && identical(_attempt, token);
    try {
      await app.scanOnceForGallery(discovered: discovered);
      if (!current()) return;
      if (!app.hasCompletedRead || app.lastResult == null) {
        if (app.scan.failedForNfcAdapter) {
          _error = _ReadFailure.interrupted;
        } else if (app.error != null) {
          _error = _ReadFailure.incomplete;
          if (discovered != null) _retryInitialConnection();
        } else if (app.scan.phase != ScanPhase.cancelled) {
          _error = _ReadFailure.noCard;
        }
        return;
      }
      final capture = app.completedCardCapture;
      if (capture != null) await _resolveCapture(token, capture);
    } finally {
      if (current()) {
        _attempt = null;
        _deciding = false;
        _currentKey = null;
        _refreshReadUi();
        _scheduleListening();
      }
    }
  }

  Future<void> _resolveCapture(Object token, PendingCardSave capture) async {
    final existing = app.archive.matchedCard;
    final name = existing?.displayName ?? capture.displayName;
    var decision = app.archive.readDecision;
    // Home already shows the saved badge or the pending save button.
    if (decision == ArchiveSaveResult.newCardSaveFailed) {
      _readError(token, '卡片保存失败，请重试。');
      return;
    }
    if (decision == ArchiveSaveResult.created ||
        decision == ArchiveSaveResult.newCard) {
      return;
    }
    final context = _host;
    if (context == null || !context.mounted) return;
    if (decision == ArchiveSaveResult.needsConfirmation && existing != null) {
      _deciding = true;
      _refreshReadUi();
      decision = await _confirmExisting(token, capture, existing);
    }
    if (_disposed || _attempt != token || !context.mounted) return;
    if (decision == ArchiveSaveResult.created ||
        decision == ArchiveSaveResult.updated) {
      final action = decision == ArchiveSaveResult.created ? '已自动保存' : '已更新';
      GalleryFeedbackHost.readStatus(
        context,
        token,
        '$action“$name”',
        type: GalleryFeedbackType.success,
      );
    } else if (decision == ArchiveSaveResult.skipped) {
      GalleryFeedbackHost.readStatus(context, token, '已跳过“$name”');
    } else {
      _readError(token, _saveFailure(decision));
    }
  }

  String _saveFailure(ArchiveSaveResult? result) =>
      result == ArchiveSaveResult.stale ? '原卡片已变化，请重新确认保存' : '卡片保存失败，请重试。';

  Future<ArchiveSaveResult> _confirmExisting(
    Object token,
    PendingCardSave capture,
    SavedCard existing,
  ) async {
    final update = await _askUpdate(token, existing.displayName);
    if (_disposed ||
        app.pendingCardSave?.pendingSaveId != capture.pendingSaveId) {
      return ArchiveSaveResult.stale;
    }
    return app.savePendingCard(
      capture.pendingSaveId,
      expectedCardId: existing.id,
      conflictPolicy: update
          ? ArchiveConflictPolicy.overwrite
          : ArchiveConflictPolicy.skip,
    );
  }

  Future<void> saveHomeCard(PendingCardSave capture) async {
    final id = capture.pendingSaveId;
    if (_disposed || app.pendingCardSave?.pendingSaveId != id) return;
    var result = await app.savePendingCard(id);
    final existing = app.archive.matchedCard;
    if (_disposed || app.completedCardCapture?.pendingSaveId != id) return;
    if (result == ArchiveSaveResult.needsConfirmation && existing != null) {
      result = await _confirmExisting(capture, capture, existing);
    }
    if (_disposed || app.completedCardCapture?.pendingSaveId != id) return;
    if (!result.succeeded) {
      _readError(capture, _saveFailure(result));
      return;
    }
    final saved = app.archive.matchedCard;
    final context = _host;
    if (_disposed || context == null || !context.mounted || saved == null) {
      return;
    }
    if (result == ArchiveSaveResult.created) {
      GalleryFeedbackHost.show(
        context,
        '已保存“${saved.displayName}”',
        type: GalleryFeedbackType.success,
        actionLabel: '重命名',
        onAction: () => unawaited(protect(() => _renameSavedCard(saved))),
      );
    } else {
      GalleryFeedbackHost.show(
        context,
        result == ArchiveSaveResult.skipped
            ? '已跳过“${saved.displayName}”'
            : '已更新“${saved.displayName}”',
      );
    }
  }

  Future<void> _renameSavedCard(SavedCard saved) async {
    final SavedCard? found;
    try {
      found = await app.cardRepository.cardByFingerprint(saved.cardFingerprint);
    } catch (_) {
      _readError(saved, '卡片名称读取失败，请重试。');
      return;
    }
    final context = _host;
    if (_disposed || context == null || !context.mounted) return;
    final target = found;
    if (target == null || target.id != saved.id) {
      _readError(saved, '卡片不存在或已删除');
      return;
    }
    await showGalleryDialog<void>(
      context: context,
      builder: (dialog) => GalleryPanelDialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('重命名', style: GalleryTypography.section),
                const SizedBox(height: 12),
                _GalleryNameForm(
                  initialName: target.displayName,
                  onCancel: () => Navigator.pop(dialog),
                  onSubmit: (name) async {
                    try {
                      await app.cardRepository.renameCard(target.id, name);
                      if (dialog.mounted &&
                          ModalRoute.of(dialog)?.isCurrent == true) {
                        Navigator.pop(dialog);
                      }
                    } catch (_) {
                      _readError(saved, '卡片名称未能保存，请重试。');
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
