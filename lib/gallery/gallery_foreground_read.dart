part of 'gallery_app.dart';

extension _ForegroundReading on _GalleryLiveRead {
  bool get continuous => false;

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
      // Off home the previous card's artwork or ledger can refresh after
      // listening resumes. Do not discard the next tag for that UI work.
      (navigation.page == GalleryPage.home ? !busy && _guiding : continuous);

  bool get _homeRetryVisible =>
      _hostVisible &&
      _foreground &&
      navigation.page == GalleryPage.home &&
      navigation.overlay == null &&
      !_sensitive &&
      !_presentingUpdate &&
      app.nfcUnavailableMessage == null;

  // Coalesce navigation, lifecycle and app notifications. In particular a
  // stop must settle before a resumed reader can claim a fresh session ID.
  void _scheduleListening() {
    if (_disposed || !app.foregroundSupported) return;
    // A retry can still be waiting for the old handle's close. Remember even
    // a brief trip away before coalescing navigation or lifecycle changes.
    if (_closing && !_homeRetryVisible) _guideRevision++;
    if (_scheduled) return;
    _scheduled = true;
    _listeningZone.scheduleMicrotask(() {
      _scheduled = false;
      if (_disposed) return;
      if (continuous &&
          app.nfcReleaseFailed &&
          _foreground &&
          _retry == null &&
          !_closing &&
          _attempt == null &&
          app.nfcUnavailableMessage == null) {
        // Retry the same close, including the native retirement barrier.
        _retry = Timer(const Duration(seconds: 2), () async {
          if (!_disposed &&
              _foreground &&
              app.nfcReleaseFailed &&
              !app.scanning) {
            await app.stop();
          }
          _retry = null;
          _scheduleListening();
        });
      }
      if (!_eligible) {
        // A bounded reconnect owns a single silent discovery. Suspending it
        // must not start another one when a covering route is dismissed.
        if (_reconnectWindow != null) {
          _endGuide();
          _refreshReadUi();
        }
        if (app.scan.listening) unawaited(_stopWaiting());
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
    if (!continuous) {
      _retry?.cancel();
      _retry = null;
    }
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
      if (_attempt != null && !_deciding && !app.hasCompletedRead) {
        await cancel();
      }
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
    final away = _away = navigation.page != GalleryPage.home;
    final previousError = _error;
    final wasFresh = _freshCurrent;
    _endGuide();
    _error = null;
    _attemptStartedWith = _readStamp(app);
    promptStage = discovered == null
        ? _ReadPromptStage.waiting
        : _ReadPromptStage.reading;
    if (away || continuous) {
      final restore = app.preserveRead();
      _restorePrevious = () {
        restore();
        _freshCurrent = wasFresh;
        _error = previousError;
      };
    }
    if (!away) {
      _ledgerInput = null;
      _readLedger = null;
      _freshCurrent = false;
    }
    final context = _host;
    if (away && context != null && context.mounted) {
      GalleryFeedbackHost.readStatus(
        context,
        token,
        '正在读取卡片，请勿移开…',
        loading: true,
      );
    }
    bool current() => !_disposed && identical(_attempt, token);
    var publish = false;
    try {
      await app.scanOnceForGallery(discovered: discovered);
      if (!current()) return;
      if (!app.hasCompletedRead || app.lastResult == null) {
        if (away || continuous) {
          _readError(token, '读取中断，请重新贴卡');
        } else if (app.scan.failedForNfcAdapter) {
          _error = _ReadFailure.adapterInterrupted;
        } else if (app.error != null) {
          _error = _ReadFailure.incomplete;
          if (discovered != null) _retryInitialConnection();
        } else if (app.scan.phase != ScanPhase.cancelled) {
          _error = _ReadFailure.noCard;
        }
        return;
      }
      final capture = app.completedCardCapture;
      if (capture == null) {
        if (away ||
            continuous && app.parsedCard == null && app.felicaResult == null) {
          _readError(token, '无法识别该卡片');
        } else {
          publish = true;
        }
        return;
      }
      publish = await _resolveCapture(token, capture, away);
    } finally {
      if (current()) {
        if (!publish) _restorePrevious?.call();
        _restorePrevious = null;
        _attempt = null;
        _away = false;
        _deciding = false;
        _currentKey = null;
        _refreshReadUi();
        _scheduleListening();
      }
    }
  }

  Future<bool> _resolveCapture(
    Object token,
    PendingCardSave capture,
    bool away,
  ) async {
    final existing = app.archive.matchedCard;
    final name = existing?.displayName ?? capture.displayName;
    var decision = app.archive.readDecision;
    final retryNewCard = decision == ArchiveSaveResult.newCardSaveFailed;
    final needsNewCardSave =
        decision == ArchiveSaveResult.newCard || retryNewCard;
    // Home already shows the saved badge or the pending save button.
    if (!away && (decision == ArchiveSaveResult.created || needsNewCardSave)) {
      if (retryNewCard) _readError(token, '卡片保存失败，请重试。');
      return true;
    }
    final context = _host;
    if (context == null || !context.mounted) return false;
    final summary = _LiveCardSummary.fromRead(
      app,
      readAt: app.lastResult!.timestamp,
    );
    final balance = _readBalance(summary);
    if (needsNewCardSave) {
      GalleryFeedbackHost.readStatus(context, token, null);
      _deciding = true;
      final saved = await showGalleryDialog<String>(
        context: context,
        barrierDismissible: false,
        useSurfaceTransition: true,
        builder: (_) => _NewCardDialog(
          name: capture.displayName,
          city: summary.city,
          balance: balance,
          saveFailed: retryNewCard,
          onSave: (value) async {
            if (_disposed || _attempt != token) return false;
            final result = await app.savePendingCard(
              capture.pendingSaveId,
              initialCustomName: value == capture.displayName ? null : value,
              conflictPolicy: ArchiveConflictPolicy.ask,
            );
            return result == ArchiveSaveResult.created;
          },
        ),
      );
      if (_disposed || _attempt != token) return false;
      if (saved == null) {
        app.archive.decline(capture.pendingSaveId);
        return false;
      }
      if (context.mounted) {
        GalleryFeedbackHost.show(
          context,
          '已保存“$saved”',
          type: GalleryFeedbackType.success,
        );
      }
      return true;
    }
    if (decision == ArchiveSaveResult.needsConfirmation && existing != null) {
      _deciding = true;
      _refreshReadUi();
      decision = await _confirmExisting(token, capture, existing);
    }
    if (_disposed || _attempt != token || !context.mounted) return false;
    if (decision == ArchiveSaveResult.created ||
        decision == ArchiveSaveResult.updated) {
      final action = decision == ArchiveSaveResult.created ? '已自动保存' : '已更新';
      final summaryText = balance.contains('余额') || balance.startsWith('剩余')
          ? balance
          : '余额 $balance';
      GalleryFeedbackHost.readStatus(
        context,
        token,
        away ? '$action“$name” · $summaryText' : '$action“$name”',
        type: GalleryFeedbackType.success,
      );
    } else if (decision == ArchiveSaveResult.skipped) {
      GalleryFeedbackHost.readStatus(context, token, '已跳过“$name”');
    } else {
      _readError(token, '卡片保存失败，请重试。');
    }
    return true;
  }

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
      _readError(capture, '卡片保存失败，请重试。');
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

  String _readBalance(_LiveCardSummary summary) {
    if (app.isOctopusCard && app.includeOctopusOverdraft) {
      final amount = app.currentOctopusResult?.purseValue.includingReserveMinor;
      if (amount != null) return GalleryCurrency.hkd.format(amount);
    }
    return galleryDisplayAmount(summary.balance ?? '余额未知');
  }
}

class _NewCardDialog extends StatefulWidget {
  const _NewCardDialog({
    required this.name,
    required this.city,
    required this.balance,
    required this.saveFailed,
    required this.onSave,
  });
  final String name, city, balance;
  final bool saveFailed;
  final Future<bool> Function(String) onSave;

  @override
  State<_NewCardDialog> createState() => _NewCardDialogState();
}

class _NewCardDialogState extends State<_NewCardDialog> {
  late final _input = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.name,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.name.length),
    ),
  );
  bool _saving = false;
  late bool _failed = widget.saveFailed;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final value = _input.text.trim();
    final name = value.isEmpty ? widget.name : value;
    final saved = await widget.onSave(name);
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, name);
    } else {
      setState(() {
        _saving = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<GalleryTokens>()!;
    final media = MediaQuery.of(context);
    final available =
        media.size.height - media.viewInsets.bottom - media.padding.vertical;
    final compact = available < 260;
    final type = widget.city == '未知'
        ? widget.name
        : '${widget.city}·${widget.name}';
    Widget field(String key, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(key, style: GalleryTypography.field.copyWith(color: t.muted)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: GalleryTypography.field.copyWith(color: t.text),
            ),
          ),
        ],
      ),
    );
    // GalleryPanelDialog consumes viewInsets once. Only the summary scrolls
    // when a keyboard or resized window reduces the available height.
    return PopScope(
      canPop: !_saving,
      child: GalleryPanelDialog(
        backgroundColor: t.raised,
        insetPadding: EdgeInsets.symmetric(
          horizontal: 16,
          vertical: compact ? 0 : 8,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 18,
              vertical: compact ? 4 : 18,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '识别到新卡',
                  style: GalleryTypography.section.copyWith(color: t.text),
                ),
                SizedBox(height: compact ? 4 : 12),
                TextField(
                  controller: _input,
                  autofocus: true,
                  enabled: !_saving,
                  maxLength: 80,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => FocusScope.of(context).unfocus(),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: '卡片名称',
                    counterText: '',
                    errorText: _failed ? '卡片保存失败，请重试。' : null,
                    suffixIcon: _input.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空卡片名称',
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => setState(_input.clear),
                          ),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(vertical: compact ? 2 : 12),
                    child: Column(
                      children: [
                        field('卡种类型', type),
                        field('当前余额', widget.balance),
                      ],
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context),
                        child: const Text('不保存'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: _saving ? null : _save,
                        child: const Text('保存到卡包'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
