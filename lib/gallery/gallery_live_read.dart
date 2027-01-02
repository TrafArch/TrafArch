part of 'gallery_app.dart';

enum _ReadFailure {
  interrupted('本次读取已中断，请重新读取。'),
  incomplete('读取未完成，请重新贴卡。'),
  noCard('未获取到卡片，请重新贴卡。');

  const _ReadFailure(this.message);
  final String message;
}

enum ExpertReadTab {
  information('信息获取', 'expert-info-get'),
  transit('交通数据解析', 'expert-parsed'),
  compliance('JT/T 978 符合性', 'expert-compliance'),
  raw('APDU / Raw Data', 'expert-apdu');

  const ExpertReadTab(this.label, this.storageKey);
  final String label;
  final String storageKey;
}

class _GalleryLiveScope extends InheritedNotifier<_GalleryLiveRead> {
  const _GalleryLiveScope({required super.notifier, required super.child});

  static _GalleryLiveRead? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_GalleryLiveScope>()?.notifier;
}

class _GalleryLiveRead extends ChangeNotifier
    with WidgetsBindingObserver
    implements GalleryLiveAdapter {
  _GalleryLiveRead(
    this.app,
    this.navigation,
    this._now,
    this.preferences,
    this._prepareBrand,
  ) {
    WidgetsBinding.instance.addObserver(this);
    refreshCalendarDay();
    _walletOrderReady = _loadWalletOrder();
    navigation.attachLive(
      this,
      saveWalletOrder: _saveWalletOrder,
      saveTftBalanceSource: app.settings.setTftBalanceSource,
    );
    app.addListener(_appChanged);
    navigation.addListener(_navigationChanged);
    _indexer.start();
    _restoreRoutes();
    _syncController();
    unawaited(
      _walletPreparation.preload(
        preferences,
        app.cardRepository,
        _walletOrderReady,
        () => navigation.hasManualWalletOrder,
      ),
    );
  }

  final AppDependencies app;
  final GalleryController navigation;
  final DateTime Function() _now;
  final GalleryPreferences preferences;
  final Future<void> Function(String brand) _prepareBrand;
  final _faceReady = Expando<bool>();
  final _rawEvidence = Expando<RecoveredRawEvidence>();

  RecoveredRawEvidence? get recoveredRaw {
    final capture = app.recoveredCapture;
    if (capture == null) return null;
    return _rawEvidence[capture] ??= recoveredRawEvidence(capture);
  }

  final _facePending = Map<GalleryCard, Timer>.identity();
  final _deletingCards = <String>{};
  final _faceSources = Expando<String>();
  final _knownSavedFaces = <String, ({String id, String face})>{};
  final _walletPreparation = _WalletFacePreloader();
  final _homePreparation = _FacePreparation(wallet: false);
  Timer? _firstReadArchive;
  bool _receivedReadArchive = false;
  bool _resyncFromFace = false;
  DateTime? _today;
  Timer? _midnight;
  late final _annual = _GalleryAnnualState(
    app.cardRepository,
    _indexer.discard,
    () => app.includeShanghaiOverdraft,
    () {
      _indexer.schedule();
      notifyListeners();
    },
  );
  late final _indexer = _GalleryArchiveIndexer(this);

  void refreshCalendarDay() {
    final now = _now().toLocal();
    final day = galleryCalendarDay(now);
    final changed = _today != day;
    _today = day;
    _midnight?.cancel();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now), refreshCalendarDay);
    if (changed) notifyListeners();
  }

  String tripDayLabel(DateTime day) => galleryTripDateLabel(day, _today!);

  StreamSubscription<List<_LiveArchiveCard>>? _archiveSubscription;
  StreamSubscription<List<SavedCard>>? _walletSubscription;
  StreamSubscription<List<_WalletCardView>>? _detailSubscription;
  List<_WalletIndexCard> _walletCards = const [];
  late final Future<void> _walletOrderReady;
  int _walletOrderRevision = 0;
  List<GalleryCard>? _syncedWallet;
  Map<String, _WalletCardView> _detail = const {};
  Map<String, _WalletCardView>? _syncedDetail;
  String? _detailId;
  bool? _detailOverdraft;
  GalleryCard? _detailPreview;
  PointerDownEvent? _press;
  _WalletOpen? _pressedCard;
  _WalletDetailCache? _lastDetail;
  late final _walletPreload = _WalletDetailPreloader(this);
  int _detailRequest = 0;
  bool _detailLoading = false;
  bool _detailInputReady = false;
  String? _detailIssue;
  String? _walletIssue;
  bool _watchingWallet = false;
  bool _walletLoading = false;
  String? _watchedFingerprint;
  List<ApplicationEvidence> _watchedApplications = const [];
  Set<String> _watchedCuFingerprints = const {};
  int _archiveRequest = 0;
  bool? _watchedOverdraft;
  bool? _archiveOverdraft;
  List<_LiveArchiveCard> _archive = const [];
  Map<String, _LiveArchiveCard> _archiveById = const {};
  Map<String, List<_LiveArchiveCard>> _tuReaderByFingerprint = const {};
  _LiveReadCard? _current;

  /// Signature of the inputs that produced [_current]. A settings notification
  /// (read mode, overdraft, logs) leaves all of them untouched, so the live
  /// projection is reused instead of being rebuilt from the snapshot.
  String? _currentKey;
  _ReadLedgerInput? _ledgerInput;
  AsyncSnapshot<_ReadLedger>? _readLedger;
  List<_LiveArchiveCard>? _syncedArchive;
  List<GalleryCard>? _syncedCards;
  bool _syncedFresh = false;
  bool _freshCurrent = false;
  String? _archiveIssue;
  GalleryCard? _placeholder;
  ExpertReadTab expertTab = ExpertReadTab.information;
  BuildContext? _host;
  bool _hostVisible = false;
  bool _foreground =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  // A dependency can finish restoring in the zone that started it. Reader
  // transitions belong to the same event queue as navigation and cancellation.
  final Zone _listeningZone = Zone.current;
  bool _scheduled = false;
  bool _waiting = false;
  bool _guiding = false;
  int _guideRevision = 0;
  bool _guideRetried = false;
  Object? _guideErrorToken;
  Timer? _reconnectWindow;
  bool _deciding = false;
  int _holds = 0;
  bool _presentingUpdate = false;
  Timer? _retry;
  Completer<bool>? _conflict;
  Object? _attempt;
  String? _attemptStartedWith;
  bool _closing = false;
  bool _disposed = false;
  bool openingQr = false;
  bool _qrOpenInterrupted = false;
  bool _routesRestored = false;
  _ReadFailure? _error;

  GalleryCard get currentCard => _current?.card ?? _placeholderCard;
  List<GalleryCard> get savedCards => [for (final item in _archive) item.card];
  // The Home summary may outlive the current read. Filters and shortcuts
  // must use the ledger actually published to the Trips page.
  bool get hasTripResult => _syncedFresh && navigation.hasRead;
  List<GalleryRecord> get trips => hasTripResult ? navigation.trips : const [];
  ArchiveHistoryResult? get currentHistory => _current?.history;
  CardSessionSnapshot? get recoveredSnapshot => _current?.recoveredSnapshot;
  String? get archiveIssue => _detailIssue ?? _archiveIssue;
  _WalletCardView? _savedArchive(String id) => _detail[id] ?? _archiveById[id];
  SavedCard? savedCardFor(String id) => _savedArchive(id)?.saved;
  String? tuReaderArchiveIdFor(String id) =>
      _savedArchive(id)?.tuReaderArchiveId;

  // The wallet may show a current read in place of its same-ID archive card.
  // Use the saved row, not the current read, for editable archive metadata.
  _WalletCardView? suicaArchiveFor(String id) {
    final archive = _savedArchive(id);
    return archive?.saved.cardType == CardTypes.suica ? archive : null;
  }

  Future<void> setSuicaManualNumber(SavedCard target, String? value) async {
    final archive = suicaArchiveFor(target.id);
    if (_archiveIssue != null ||
        archive == null ||
        archive.saved.cardFingerprint != target.cardFingerprint ||
        archive.suicaManualNumberEditIssue != null) {
      throw StateError('无法确认档案身份，未修改卡面编号');
    }
    await app.cardRepository.setSuicaManualNumber(target.id, value);
  }

  Map? get recoveredDecoded =>
      switch (app.recoveredCapture?.summary['decoded']) {
        final Map fields => fields,
        _ => null,
      };

  BalanceInterpretation? get recoveredTuBalance {
    final capture = app.recoveredCapture;
    if (capture == null) return null;
    if (capture.snapshotJson != null) {
      return recoveredTuBalanceInterpretation(recoveredSnapshot);
    }
    // A checkpoint without an archive can still carry the full TU observation.
    // Never use it to override a rejected or contradictory snapshot.
    if (recoveredDecoded case {
      'parserId': CardParserIds.tunion,
      'selectedAidHex': final String aid,
      'info': {
        'applicationSerial': final String serial,
        'balanceFen': final int amount,
      },
    }) {
      if (aid.isEmpty) return null;
      final balance = BalanceInterpretation.fromCardInfo(
        TUnionCardInfo(applicationSerial: serial, balanceFen: amount),
        parserId: CardParserIds.tunion,
        selectedAidHex: aid,
      );
      if (balance.isOctopusTunion) return balance;
    }
    return null;
  }

  TUnionCardInfo? get recoveredApplicationInfo {
    final summary = app.recoveredCapture?.summary;
    if (summary == null) return null;
    final info = recoveredDecoded?['info'];
    String? field(String key) => info is Map ? tuReaderText(info[key]) : null;
    return TUnionCardInfo(
      issuerId: field('issuerId'),
      appTypeId: field('appTypeId'),
      appVersion: field('appVersion'),
      applicationSerial:
          field('applicationSerial') ??
          tuReaderText(summary['applicationSerialRaw']),
      effectiveDate: parseCardExpiryDate(field('effectiveDate')),
      expireDate: parseCardExpiryDate(field('expireDate')),
      issuerFci: field('issuerFci'),
      countryCode: field('countryCode'),
      provinceCode: field('provinceCode'),
      cityCode: field('cityCode'),
      interopCardType: field('interopCardType'),
      cardKind: field('cardKind') ?? tuReaderText(summary['cardKindRaw']),
    );
  }

  Map? get recoveredCountWallet => switch (recoveredDecoded) {
    {'parserId': CardParserIds.localCard, 'localCard': final Map wallet}
        when wallet['countWallet'] == true =>
      wallet,
    _ => null,
  };

  Object? get currentFelicaSystems {
    if (app.recoveredCapture case final capture?) {
      final systems = recoveredSnapshot?.extensions['felicaSystems'];
      if (systems != null) return systems;
      final decoded = capture.summary['decoded'];
      if (decoded is! Map) return null;
      if (decoded['systemResults'] case final Map results) return results;
      if (decoded
          case {
            'systemCodes': final List codes,
            'productType': final String type,
          }
          when codes.contains(0x8008) &&
              FelicaCardType.values.any(
                (value) => value.name == type && value.isOctopusFamily,
              )) {
        return {'8008': decoded};
      }
      return null;
    }
    if (app.felicaResult case final card?) return captureFelicaSystems(card);
    // Matching the card in the wallet does not mean this read reached
    // the same radio interfaces as another batch.
    return null;
  }

  ArchiveHistoryResult? historyFor(String id) =>
      _freshCurrent &&
          (id == _current?.card.id || id == _current?.relatedArchiveId)
      ? _current?.history
      : _savedArchive(id)?.history;
  Map<String, String> countersFor(String id) {
    final history = historyFor(id);
    if (history != null) return _cardCounters(history);
    if (_freshCurrent &&
        (id == _current?.card.id || id == _current?.relatedArchiveId)) {
      return const {};
    }
    return _savedArchive(id)?.counters ?? const {};
  }

  GallerySpendingSummary? indexedSpendingFor(String id) =>
      _freshCurrent &&
          (id == _current?.card.id || id == _current?.relatedArchiveId)
      ? null
      : _detail[id]?.spending;
  List<ApplicationEvidence> get currentApplications =>
      _current?.applications ?? const [];

  List<String> get sources => [
    '全部来源',
    for (final value in {
      for (final record in navigation.tripPageRecords)
        ...((record['sources'] as List?) ?? [record['source']])
            .whereType<String>(),
    })
      value,
  ];
  List<String> get modes => [
    '全部方式',
    for (final value in {
      for (final record in navigation.tripPageRecords)
        if (record['mode'] case final String mode) mode,
    })
      value,
  ];

  GalleryCard get _placeholderCard {
    final existing = _placeholder;
    if (existing != null) return existing;
    return _placeholder = navigation.cards.isEmpty
        ? GalleryCard.live(
            id: 'live-current',
            saved: false,
            name: '待读取',
            tail: '——',
            pan: '未提供',
            rawBalance: '——',
            city: '未知',
            type: '交通卡',
            valid: '未知',
            when: '尚未读取',
            count: '0 条',
            face: 'blue',
            applications: const [],
            currencyCode: null,
          )
        : navigation.cards.first;
  }

  bool get _preparingLedger =>
      app.recoveredCapture == null &&
      _hasCompletedCurrentRead &&
      !_freshCurrent &&
      _readLedger?.connectionState == ConnectionState.waiting;

  // Only the current NFC result needs artwork before its first success.
  // A restored or retained card never owns the next discovery session.
  bool get _liveResult => _freshCurrent && app.recoveredCapture == null;

  bool get busy =>
      (_attempt != null && !_deciding) ||
      (app.scanning && !app.nfcReleaseFailed) ||
      _firstReadArchive != null ||
      (_liveResult && _facePending.containsKey(_current?.card)) ||
      _preparingLedger;
  bool get closing => _closing;

  // Navigation and focus changes stop radio work. Once close succeeded, the
  // local result can finish without the card or a visible Home route.
  bool get _needsNfcSession =>
      _attempt != null &&
      !_deciding &&
      !app.finishingReadLocally &&
      !app.hasCompletedRead;

  _ReadPromptStage promptStage = _ReadPromptStage.waiting;

  /// Reader percentage (0–100) of the attempt in flight, or null while the tag
  /// is still being discovered. A progress-only notification ends in
  /// [notifyListeners] without touching the projection: [_appChanged] rebuilds
  /// the read stage through [_syncController], which returns [_current]
  /// unchanged while [busy], so the prompt repaints without a card reprojection.
  int? get readProgress => app.readProgress;
  bool get hasFreshCurrent =>
      _freshCurrent && _current != null && !app.nfcReleaseFailed;
  bool get _hasCompletedCurrentRead =>
      app.hasCompletedRead &&
      app.lastResult != null &&
      (_attempt == null || _readStamp(app) != _attemptStartedWith);

  void _refreshReadUi() {
    _syncController();
    notifyListeners();
  }

  void _appChanged() {
    _scheduleListening();
    // A failed close blocks discovery until the user retries. Do not leave
    // the waiting prompt covering the retry action after a lifecycle change.
    if (app.nfcUnavailableMessage != null || app.nfcReleaseFailed) {
      // Passive discovery has no read token yet. Remember the interruption
      // without replacing a completed card or its pending save.
      if (_guiding && app.nfcUnavailableMessage != null) {
        _error ??= _ReadFailure.interrupted;
      }
      _endGuide();
    }
    if (_attempt != null &&
        app.nfcUnavailableMessage != null &&
        !app.finishingReadLocally &&
        !_hasCompletedCurrentRead) {
      // Manual reads share the same interruption state, whether the adapter
      // goes away during discovery or an exchange with a foreground tag.
      _attempt = null;
      _error = _ReadFailure.interrupted;
    }
    _restoreRoutes();
    _syncController();
    notifyListeners();
  }

  // Only immutable query results and the monetary display option cross into
  // the worker. NFC, SQLite, controllers and the selected route stay on the UI.
  static FutureOr<List<_LiveArchiveCard>> _projectArchives(
    List<ArchiveRows> rows,
    bool includeOverdraft,
  ) {
    if (rows.isEmpty) return const <_LiveArchiveCard>[];
    final input = (rows, includeOverdraft);
    if (rows.length == 1) {
      final row = rows.single;
      // A small scalar without imports or retained history costs less than
      // spawning an isolate. Count every capture in the same budget.
      if (row.importedRecords.isEmpty &&
          row.retainedSummaries.isEmpty &&
          row.cardExtensions.isEmpty) {
        var budget = 8 * 1024 - (row.card?.sessionDataJson?.length ?? 0);
        for (final batch in row.batches) {
          budget -= batch.payloadJson.length;
          if (budget < 0) break;
        }
        if (budget >= 0) return _projectArchiveRows(input);
      }
    }
    return compute(
      _projectInWorker,
      input,
      debugLabel: 'TrafArch archive journeys',
    );
  }

  static Future<List<_LiveArchiveCard>> _projectInWorker(
    (List<ArchiveRows>, bool) input,
  ) async {
    final prepared = _PreparedCaptures();
    await prepared.prepare(input.$1, input.$2);
    return _projectArchiveRows(input, prepared: prepared);
  }

  static List<_LiveArchiveCard> _projectArchiveRows(
    (List<ArchiveRows>, bool) input, {
    _PreparedCaptures? prepared,
  }) {
    final (rows, includeOverdraft) = input;
    final archive = <_LiveArchiveCard>[];
    for (final row in rows) {
      final card = row.card;
      if (card == null) continue;
      try {
        archive.add(
          _LiveArchiveCard.fromArchive(includeOverdraft, card, row, prepared),
        );
      } catch (_) {
        continue;
      }
    }
    final byFingerprint = <String, List<_LiveArchiveCard>>{};
    for (final item in archive) {
      for (final fingerprint in item.importedFingerprints) {
        (byFingerprint[fingerprint] ??= []).add(item);
      }
    }

    // Show the same ledger from either archive when both were saved before
    // NFC captures could attach to an imported card.
    final paired = <String, List<_LiveArchiveCard>>{};
    final histories = <String, ArchiveHistoryResult>{};
    final sources = <String, String>{};
    for (final item in archive) {
      final imported = _matchTuReader(
        byFingerprint,
        item.saved.cardFingerprint,
        _snapshotApplications(item.history.latestCapture),
      );
      if (imported == null ||
          imported.saved.id == item.saved.id ||
          item.history.cardExtensions.containsKey('tuReaderDatabase')) {
        continue;
      }
      (paired[imported.saved.id] ??= []).add(item);
      sources[item.saved.id] = imported.saved.id;
      histories[item.saved.id] = _includeTuReaderHistory(
        item.history,
        imported.history,
      );
    }
    final ledgers = Map<ArchiveHistoryResult, List<GalleryRecord>>.identity();
    return List.unmodifiable([
      for (final item in archive)
        if ((histories[item.saved.id] ??
                histories[paired[item.saved.id]?.singleOrNull?.saved.id])
            case final history?)
          item.withHistory(
            history,
            ledgers.putIfAbsent(
              history,
              () => _galleryRecords(history, includeOverdraft),
            ),
            sources[item.saved.id] ?? item.saved.id,
          )
        else
          item,
    ]);
  }

  void _rememberArchiveFaces() {
    if (_archive.isNotEmpty) {
      for (final item in _archive) {
        if (!item.card.saved) continue;
        _knownSavedFaces[item.saved.cardFingerprint] = (
          id: item.card.id,
          face: item.card.face,
        );
      }
      final watched = _watchedFingerprint;
      if (watched != null &&
          !_archive.any(
            (item) => item.card.saved && item.saved.cardFingerprint == watched,
          )) {
        _knownSavedFaces.remove(watched);
      }
      return;
    }
    // The read-scoped archive query briefly clears while a read starts; only a
    // query still scoped to a fingerprint is authoritative when it is empty.
    if (_attempt != null || app.scanning || _preparingLedger) return;
    final watched = _watchedFingerprint;
    if (watched != null) _knownSavedFaces.remove(watched);
  }

  void _forgetSavedFace(String cardId) {
    _knownSavedFaces.removeWhere((_, value) => value.id == cardId);
  }

  // A restored filter can refer to a transaction in an earlier saved batch.
  // Keep the user's current choice until the first scoped result arrives.
  bool get _awaitingRecoveryArchive =>
      app.recoveredCapture != null &&
      !_receivedReadArchive &&
      _archiveIssue == null &&
      (_watchedFingerprint != null || _watchedCuFingerprints.isNotEmpty);

  // Both filter validation and empty-state messages require the full ledger.
  bool get _tripRecordsPending => _awaitingRecoveryArchive || _preparingLedger;

  void _archiveChanged(List<_LiveArchiveCard> archive, bool includeOverdraft) {
    final validateFilters = _awaitingRecoveryArchive;
    _receivedReadArchive = true;
    _archiveOverdraft = includeOverdraft;
    // A new query can confirm the same absence of a saved card, e.g. after
    // changing overdraft display. The current read already used this setting.
    if (!validateFilters &&
        archive.isEmpty &&
        _archive.isEmpty &&
        _archiveIssue == null) {
      _rememberArchiveFaces();
      if (_firstReadArchive != null) {
        _syncController();
        notifyListeners();
      }
      return;
    }
    _archive = archive;
    _rememberArchiveFaces();
    _tuReaderByFingerprint = {};
    for (final item in _archive) {
      if (item.tuReaderArchiveId != item.saved.id) continue;
      for (final fingerprint in item.importedFingerprints) {
        (_tuReaderByFingerprint[fingerprint] ??= []).add(item);
      }
    }
    _archiveById = Map.unmodifiable({
      for (final item in _archive) item.card.id: item,
    });
    _archiveIssue = null;
    // A different archive can change which saved row matches the current read.
    _currentKey = null;
    _syncController();
    notifyListeners();
  }

  // The read UI needs only the saved identity and matching imported evidence.
  // The wallet's index and the selected card have independent subscriptions.
  void _watchArchives() {
    _watchWallet(navigation.mainPage == GalleryPage.cards);
    final selected = navigation.overlay == GalleryOverlay.face
        ? navigation.navigationStack.last.cardId
        : navigation.page == GalleryPage.detail
        ? navigation.selectedCardId
        : null;
    _watchDetail(
      _freshCurrent && selected == _current?.card.id ? null : selected,
    );
    _walletPreload.schedule();
    _indexer.schedule();
    final preparing = _preparingLedger;
    final fingerprint = preparing
        ? app.lastCardFingerprint ?? app.pendingCardSave?.fingerprint
        : _freshCurrent
        ? _current?.fingerprint
        : null;
    final applications = preparing
        ? app.applications
        : _freshCurrent
        ? _current?.applications ?? const <ApplicationEvidence>[]
        : const <ApplicationEvidence>[];
    final cu = identical(applications, _watchedApplications)
        ? _watchedCuFingerprints
        : tuReaderCuCaptureFingerprints(applications);
    _watchedApplications = applications;
    final includeOverdraft = app.includeShanghaiOverdraft;
    if (_watchedFingerprint == fingerprint &&
        setEquals(_watchedCuFingerprints, cu) &&
        (fingerprint == null && cu.isEmpty ||
            _watchedOverdraft == includeOverdraft)) {
      return;
    }
    _watchedOverdraft = includeOverdraft;
    _watchedFingerprint = fingerprint;
    _watchedCuFingerprints = cu;
    _archiveIssue = null;
    final request = ++_archiveRequest;
    unawaited(_archiveSubscription?.cancel());
    _firstReadArchive?.cancel();
    _firstReadArchive = null;
    _receivedReadArchive = false;
    if (fingerprint != null &&
        app.recoveredCapture == null &&
        _hasCompletedCurrentRead &&
        navigation.readState == GalleryReadState.reading) {
      // A cold read can initially have only a temporary id. Give the scoped
      // query a chance to identify its saved face before publishing success.
      _firstReadArchive = Timer(const Duration(seconds: 1), () {
        _firstReadArchive = null;
        _syncController();
        notifyListeners();
      });
    }
    final repository = app.cardRepository;
    final stream = repository.watchArchiveRowsForRead(
      fingerprint: fingerprint,
      tuReaderFingerprints: cu,
    );
    _archiveSubscription = stream
        .asyncMap((rows) => _projectArchives(rows, includeOverdraft))
        .listen(
          (archive) {
            if (_disposed || request != _archiveRequest) return;
            _archiveChanged(archive, includeOverdraft);
          },
          onError: (Object error) {
            if (_disposed || request != _archiveRequest) return;
            _firstReadArchive?.cancel();
            _firstReadArchive = null;
            _archive = const [];
            _archiveById = const {};
            _tuReaderByFingerprint = const {};
            _currentKey = null;
            _archiveIssue = '$error';
            _syncController(publish: true);
            notifyListeners();
          },
        );
  }

  Future<void> _loadWalletOrder() async {
    try {
      final raw = await app.settings.store.read(
        SettingsKeys.galleryWalletOrder,
      );
      if (_disposed || raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        navigation.loadWalletOrder(
          decoded.whereType<String>().where((id) => id.isNotEmpty),
        );
      }
    } catch (_) {
      // An unavailable preference falls back to the archive's natural order.
    }
  }

  Future<void> _saveWalletOrder(List<String> ids) async {
    if (_disposed) return;
    final revision = ++_walletOrderRevision;
    final settings = app.settings;
    await settings.setWalletOrder(ids);
    bool current() =>
        !_disposed &&
        revision == _walletOrderRevision &&
        settings.walletOrderUnsaved;
    final context = _host;
    if (!current() || context == null || !context.mounted) return;
    final feedback = GalleryFeedbackHost.messengerOf(
      context,
      owner: settings,
      isActive: current,
    );
    feedback(
      '卡包顺序未保存。',
      type: GalleryFeedbackType.error,
      actionLabel: '重试保存',
      onAction: () => _saveWalletOrder(ids),
    );
  }

  void _watchWallet(bool enabled) {
    if (_watchingWallet == enabled) return;
    _watchingWallet = enabled;
    if (enabled) {
      _walletPreload.enterWallet();
    } else {
      _walletPreload.clear();
    }
    _detailPreview = null;
    _lastDetail = null;
    _walletIssue = null;
    _walletLoading = enabled;
    _walletCards = const [];
    unawaited(_walletSubscription?.cancel());
    _walletSubscription = null;
    if (!enabled) return;
    _walletSubscription = app.cardRepository
        .watchWalletIndex()
        .asyncMap((rows) async {
          await _walletOrderReady;
          if (!_disposed && _watchingWallet) {
            await _walletPreparation.firstScreen(
              navigation.applyWalletOrder(rows, (row) => row.id),
            );
          }
          return rows;
        })
        .listen(
          (rows) {
            if (_disposed || !_watchingWallet) return;
            if (_walletLoading) {
              _walletPreload.acceptFirstIndex(
                navigation.applyWalletOrder(rows, (row) => row.id),
              );
            } else {
              _walletPreload.clear();
            }
            _walletLoading = false;
            _walletIssue = null;
            // An undo for another card refreshes the whole wallet. Keep the
            // tapped face and section picker until this card's check finishes.
            if (_detailPreview case final preview?) {
              final previous = _walletCards
                  .where((card) => card.id == preview.id)
                  .firstOrNull;
              if (previous == null || !rows.any(previous.matchesIndexRow)) {
                _detailPreview = null;
              }
            }
            if (_detailId == null) _lastDetail = null;
            _walletCards = List<_WalletIndexCard>.generate(
              rows.length,
              (i) => _WalletIndexCard(rows[i]),
              growable: false,
            );
            _syncController();
            notifyListeners();
          },
          onError: (Object error) {
            if (_disposed || !_watchingWallet) return;
            _walletPreload.clear();
            _walletCards = const [];
            _walletLoading = false;
            _walletIssue = '$error';
            _detailPreview = null;
            _lastDetail = null;
            _syncController(publish: true);
            notifyListeners();
          },
        );
  }

  void _beginArchivePress(PointerDownEvent event, String? id) {
    if (_disposed) return;
    _endArchivePress();
    _press = event;
    if (id == null) {
      _annual.press();
    } else if (_watchingWallet) {
      _pressedCard = _WalletOpen(
        app.cardRepository.displayIndex,
        id,
        app.includeShanghaiOverdraft,
        pressed: true,
      );
    }
  }

  void _endArchivePress([int? pointer]) {
    if (_press == null || pointer != null && _press?.pointer != pointer) return;
    _press = null;
    _pressedCard?.cancel();
    _pressedCard = null;
    if (_annual.cancelPress()) _indexer.schedule();
  }

  void _watchDetail(String? id) {
    final includeOverdraft = app.includeShanghaiOverdraft;
    if (_detailId == id &&
        (id == null || _detailOverdraft == includeOverdraft)) {
      return;
    }
    if (id != _detailPreview?.id || _detailId != null || !_watchingWallet) {
      _detailPreview = null;
    }
    final request = ++_detailRequest;
    _detailId = id;
    _detailOverdraft = includeOverdraft;
    _detailLoading = id != null;
    _detailInputReady = false;
    _detailIssue = null;
    _detail = const {};
    unawaited(_detailSubscription?.cancel());
    _detailSubscription = null;
    if (id == null) return;
    unawaited(_listenDetail(id, includeOverdraft, request));
  }

  Future<void> _listenDetail(
    String id,
    bool includeOverdraft,
    int request,
  ) async {
    final pressed =
        _pressedCard?.id == id && _pressedCard?.overdraft == includeOverdraft
        ? _pressedCard
        : null;
    if (pressed != null) _pressedCard = null;
    if (_watchingWallet &&
        (_lastDetail?.id != id ||
            _lastDetail?.includeOverdraft != includeOverdraft)) {
      final prepared = _walletPreload.take(id, includeOverdraft);
      final ready = prepared is Future<_WalletDetailCache?>
          ? await prepared
          : prepared;
      if (_disposed || request != _detailRequest) {
        pressed?.cancel();
        return;
      }
      _lastDetail = ready ?? _WalletDetailCache(id, includeOverdraft);
    }
    final cache = _lastDetail;
    if (cache?._result != null) pressed?.cancel();
    final views = _watchCardViews(
      id,
      includeOverdraft,
      cache,
      request,
      pressed,
    );
    _detailSubscription = views.listen(
      (archive) {
        if (_disposed || request != _detailRequest) return;
        _detailPreview = null;
        _detailLoading = false;
        _detailIssue = null;
        _detail = {for (final item in archive) item.card.id: item};
        // Only a completed query establishes that the target disappeared.
        // A refresh or transient load error must not discard edits.
        if (navigation.faceCrop?.cardId == id && !_detail.containsKey(id)) {
          navigation.faceCrop = null;
        }
        _syncController(publish: true);
        notifyListeners();
      },
      onError: (Object error) {
        if (_disposed || request != _detailRequest) return;
        _detailPreview = null;
        _lastDetail = null;
        _detailLoading = false;
        _detailIssue = '$error';
        _detail = const {};
        _syncController(publish: true);
        notifyListeners();
      },
    );
  }

  Stream<List<_WalletCardView>> _watchCardViews(
    String id,
    bool overdraft,
    _WalletDetailCache? cache,
    int request,
    _WalletOpen? pressed,
  ) async* {
    // The selected document or its stored projection is now available.
    // Section choice can overlap pairing and verification. No records or
    // management actions are published until the complete view arrives.
    void allowSectionChoice() {
      if (!_detailLoading || _detailInputReady || _detailPreview == null) {
        return;
      }
      _detailInputReady = true;
      notifyListeners();
    }

    final repository = app.cardRepository;
    if (cache?._result == null) {
      final opening =
          pressed ?? _WalletOpen(repository.displayIndex, id, overdraft);
      final entry = await opening.confirm();
      if (_disposed || request != _detailRequest) return;
      if (entry != null) {
        allowSectionChoice();
        final item = await opening.view;
        if (item == null && !opening.rebuilding) {
          // An old entry is already queued. Don't discard its replacement
          // if repacking finished while the detail worker was running.
          await _indexer.discard(entry.key);
        }
        if (_disposed || request != _detailRequest) return;
        // Empty ledgers need the original capture diagnostics.
        if (item != null && item.records.isNotEmpty) {
          // Recheck after decoding, including edits and new companions that
          // raced the worker. Unrelated changes never reload the view bytes.
          await for (final valid in repository.watchDisplayRevision(
            entry.key,
          )) {
            if (!valid) break;
            yield [item];
          }
        }
      }
    }
    if (_disposed || request != _detailRequest) return;
    yield* repository
        .watchArchiveRowsForDetail(id, cache: cache?.input)
        .asyncMap((rows) {
          if (_disposed || request != _detailRequest) {
            return const <_LiveArchiveCard>[];
          }
          if (rows.any(
            (row) => row.card?.id == id && row.documentReadIssue == null,
          )) {
            allowSectionChoice();
          }
          return cache == null
              ? _projectArchives(rows, overdraft)
              : cache.project(rows);
        });
  }

  _LiveArchiveCard? _matchingTuReaderArchive(
    String? fingerprint,
    Iterable<ApplicationEvidence> applications,
  ) => _matchTuReader(_tuReaderByFingerprint, fingerprint, applications);

  static _LiveArchiveCard? _matchTuReader(
    Map<String, List<_LiveArchiveCard>> byFingerprint,
    String? fingerprint,
    Iterable<ApplicationEvidence> applications,
  ) => {
    ...?byFingerprint[fingerprint],
    for (final raw in tuReaderCuCaptureFingerprints(applications))
      ...?byFingerprint[raw],
  }.singleOrNull;

  /// Prepare the result's brand marks and persisted artwork together, while
  /// the prompt still says that the card can be removed.
  bool _prepareFace(GalleryCard card) {
    if (_faceReady[card] == true) return false;
    if (_facePending.containsKey(card)) return true;
    final source = card.saved ? null : _faceSources[card];
    final restore = card.saved || source != null;
    final brands =
        _liveResult && navigation.readState == GalleryReadState.reading
        ? _faceBrands(card)
        : const <String>[];
    if (!restore && brands.isEmpty) {
      _faceReady[card] = true;
      return false;
    }
    Future<void> prepareArtwork() async {
      await preferences.restoreFaceImage(card, sourceId: source);
      if (_disposed ||
          !_facePending.containsKey(card) ||
          !identical(_current?.card, card) ||
          card.image == null) {
        return;
      }
      await _homePreparation.prepare(card);
    }

    // Storage may outlive the view. The first completion wins, including
    // the original one-second fallback, and dispose can cancel the timer.
    void finish() {
      final timer = _facePending.remove(card);
      if (timer == null) return;
      timer.cancel();
      _faceReady[card] = true;
      if (_disposed) return;
      _homePreparation.finish(card);
      _resyncFromFace = true;
      _syncController();
      notifyListeners();
    }

    _facePending[card] = Timer(const Duration(seconds: 1), finish);
    unawaited(
      Future.wait([
        if (restore) prepareArtwork(),
        for (final brand in brands) _prepareBrand(brand),
      ]).then<void>((_) => finish(), onError: (Object _) => finish()),
    );
    return true;
  }

  /// [publish] forces a controller notification for callers that mutated the
  /// controller directly (dismissing an overlay) without changing live data.
  void _syncController({bool publish = false}) {
    if (_disposed) return;
    // A failed or cancelled attempt keeps its last caption while fading out.
    promptStage = switch (app.scan.phase) {
      // A fresh manual wait can retain the previous result until the next
      // tag arrives. Preparing this read's ledger or face needs no new tap.
      _ when _hasCompletedCurrentRead =>
        _guiding ? _ReadPromptStage.waiting : _ReadPromptStage.processing,
      ScanPhase.waiting => _ReadPromptStage.waiting,
      ScanPhase.reading => _ReadPromptStage.reading,
      ScanPhase.processing => _ReadPromptStage.processing,
      _ => promptStage,
    };
    final live = _buildCurrent();
    final previous = _current;
    _current = live;
    _watchArchives();
    // The query may emit an empty list (or yesterday's row) just before
    // auto-save commits. Wait for the row containing this capture, so the
    // first success already has its stable id, name, badge and artwork.
    if (_firstReadArchive != null &&
        _receivedReadArchive &&
        (_attempt == null || _deciding || app.archive.readDecision != null) &&
        (app.archive.saveDisposition != CaptureSaveDisposition.autoSaved ||
            (_freshCurrent && live?.card.saved == true))) {
      _firstReadArchive!.cancel();
      _firstReadArchive = null;
    }
    // Keep warming a restored card, but publish both entry to and exit from
    // the manual wait immediately, even when its old image is still loading.
    final waitForFace =
        _liveResult ||
        (_freshCurrent &&
            !_guiding &&
            navigation.readState != GalleryReadState.reading);
    if (_firstReadArchive != null ||
        (live != null && _prepareFace(live.card) && waitForFace)) {
      _resyncFromFace = true;
      return;
    }
    // The data projection (cards, trips, ledgers, raw evidence and face
    // restore) is expensive and only changes with the read, the archive or the
    // overdraft interpretation. Toggling read mode/logs leaves all of them
    // untouched, so publish just the light scalar flags in that case.
    final resync = _resyncFromFace;
    _resyncFromFace = false;
    final dataChanged =
        resync ||
        !identical(live, previous) ||
        !identical(_archive, _syncedArchive) ||
        !identical(_walletCards, _syncedWallet) ||
        !identical(_detail, _syncedDetail) ||
        !identical(navigation.cards, _syncedCards) ||
        _freshCurrent != _syncedFresh;
    var changed = dataChanged;
    if (dataChanged) {
      final saved = _watchingWallet ? _walletCards : savedCards;
      final detailCard = _detail[_detailId]?.card;
      final currentCard = live?.card ?? _placeholderCard;
      final fresh = _freshCurrent && live != null;
      // A failed read keeps its last summary on Home, but the matching
      // wallet row and its ledger must keep following the archive streams.
      final retained = !fresh && live != null;
      final newer = fresh ? live.newerArchiveCard : null;
      navigation.retainedSummary = retained || newer != null
          ? currentCard
          : null;
      final cards = <GalleryCard>[
        if (!retained) newer ?? currentCard,
        for (final card in saved)
          if (retained || card.id != currentCard.id)
            _detail[card.id]?.card ?? _archiveById[card.id]?.card ?? card,
        if (detailCard != null &&
            (retained || detailCard.id != currentCard.id) &&
            !saved.any((card) => card.id == detailCard.id))
          detailCard,
      ];
      navigation.cards = cards;
      navigation.currentCardId = currentCard.id;
      if (navigation.page != GalleryPage.detail &&
          !_walletLoading &&
          !cards.any((card) => card.id == navigation.selectedCardId)) {
        navigation.selectedCardId = currentCard.id;
      }
      navigation.trips = fresh ? live.records : const [];
      navigation.liveTripPageRecords = fresh ? live.tripPageRecords : null;
      navigation.hasRead = live != null;
      navigation.liveLedgers = {
        for (final item in [..._archive, ..._detail.values])
          item.card.id: item.records,
        if (fresh) live.card.id: live.records,
        if (fresh) ?live.relatedArchiveId: live.records,
      };
      _syncedArchive = _archive;
      _syncedWallet = _walletCards;
      _syncedDetail = _detail;
      _syncedCards = cards;
      _syncedFresh = _freshCurrent;
      // A background projection temporarily hides the ledger. Validate the
      // choice against the completed records, not that empty interval.
      if (!_tripRecordsPending) {
        if (!sources.contains(navigation.source)) {
          navigation.source = '全部来源';
        }
        if (!modes.contains(navigation.mode)) {
          navigation.mode = '全部方式';
        }
      }
    }
    if (navigation.autoSaveEnabled != app.autoSaveEnabled) {
      navigation.autoSaveEnabled = app.autoSaveEnabled;
      changed = true;
    }
    if (navigation.includeOverdraft != app.includeShanghaiOverdraft) {
      navigation.includeOverdraft = app.includeShanghaiOverdraft;
      changed = true;
    }
    if (navigation.includeOctopusOverdraft != app.includeOctopusOverdraft) {
      navigation.includeOctopusOverdraft = app.includeOctopusOverdraft;
      changed = true;
    }
    if (navigation.logsEnabled != app.loggingEnabled) {
      navigation.logsEnabled = app.loggingEnabled;
      changed = true;
    }
    if (navigation.hapticEnabled != app.hapticEnabled) {
      navigation.hapticEnabled = app.hapticEnabled;
      changed = true;
    }
    if (navigation.monet != app.monetEnabled) {
      navigation.monet = app.monetEnabled;
      changed = true;
    }
    final settings = app.settings;
    for (final kind in TftCardKind.values) {
      final source = settings.tftBalanceSource(kind);
      if (navigation.tftBalanceSource(kind) != source) {
        navigation.tftBalanceSources[kind] = source;
        changed = true;
      }
    }
    final palette = GalleryThemeSpec.byId(settings.manualPalette).id;
    if (navigation.themeMode != settings.themeMode ||
        navigation.palette != palette ||
        navigation.docked != settings.dockedNavigation) {
      navigation.themeMode = settings.themeMode;
      navigation.palette = palette;
      navigation.docked = settings.dockedNavigation;
      changed = true;
    }
    // The close error can arrive before the read finishes. Publish the retry
    // action only when start() can actually accept the next attempt.
    final readState = busy || _guiding
        ? GalleryReadState.reading
        : error != null
        ? GalleryReadState.failed
        : live != null
        ? GalleryReadState.success
        : GalleryReadState.unread;
    if (navigation.readState != readState) {
      navigation.readState = readState;
      changed = true;
    }
    _scheduleListening();
    if (!changed && !publish) return;
    navigation.notifyListeners();
  }

  String? get error {
    if (app.nfcReleaseFailed) return 'NFC 连接未确认关闭，请重试。';
    if (app.recoveredCapture == null &&
        _hasCompletedCurrentRead &&
        !_freshCurrent &&
        _readLedger?.hasError == true) {
      return '本次读取的行程整理失败，请重新读取。';
    }
    if (!busy && app.recoveredCapture?.interrupted == true) {
      return app.recoveryNotice ?? '上次读取已中断，请重新贴卡读取。';
    }
    // A cold-start capture can arrive after the interruption. Only show
    // a failed repeat when there is a result to keep.
    if (_error == _ReadFailure.interrupted && _current == null) {
      return null;
    }
    return _error?.message;
  }

  void _navigationChanged() {
    _annual.setOpen(switch (navigation.page) {
      GalleryPage.annual ||
      GalleryPage.annualRanks ||
      GalleryPage.annualList => true,
      _ => false,
    });
    _watchArchives();
    if (!identical(_detail, _syncedDetail) ||
        !identical(_walletCards, _syncedWallet)) {
      _syncController();
    }
    // The initial home projection is passive. Opening another page or an
    // overlay while startup is pending is already a navigation choice.
    if (!app.recoveryReady &&
        (navigation.page != GalleryPage.home || navigation.overlay != null)) {
      app.claimStartupNavigation();
    }
    if (!app.pendingRecoveryNavigation) {
      app.recoveryFilters['gallery:trips'] = [
        navigation.source,
        navigation.mode,
      ];
      app.recoveryTab = switch (navigation.mainPage) {
        GalleryPage.trips => 1,
        GalleryPage.cards => 2,
        GalleryPage.expert => 3,
        _ => 0,
      };
      app.recoveryRoute = switch (navigation.page) {
        GalleryPage.qr => '/qr',
        GalleryPage.settings => '/settings',
        GalleryPage.detail =>
          '/card/${Uri.encodeComponent(navigation.selectedCardId)}',
        _ => null,
      };
    }
    if (navigation.page != GalleryPage.home && _guiding) {
      _endGuide();
      _syncController();
    }
    if (_needsNfcSession &&
        (_sensitive || navigation.page != GalleryPage.home)) {
      unawaited(cancel());
    }
    _scheduleListening();
  }

  void _restoreRoutes() {
    if (_routesRestored || !app.recoveryReady) return;
    _routesRestored = true;
    if (!app.pendingRecoveryNavigation) return;
    final route = app.pendingRecoveryRoute;
    if (app.recoveryFilters['gallery:trips'] case [final source, final mode]) {
      navigation.source = source;
      navigation.mode = mode;
    }
    app.pendingRecoveryNavigation = false;
    app.pendingRecoveryRoute = null;
    navigation.navigate(switch (app.recoveryTab) {
      1 => GalleryPage.trips,
      2 => GalleryPage.cards,
      3 => GalleryPage.expert,
      _ => GalleryPage.home,
    });
    switch (route) {
      case '/qr':
        navigation.navigate(GalleryPage.qr);
      case '/settings':
        navigation.navigate(GalleryPage.settings);
      case final String name when name.startsWith('/card/') && name.length > 6:
        navigation.openCardId(Uri.decodeComponent(name.substring(6)));
    }
  }

  _LiveReadCard? _buildCurrent() {
    final recovery = app.recoveredCapture;
    // Promoting a tag notifies the UI before onTagDiscovered drops recovery.
    // Keep the old summary without republishing its trips as the new read.
    if (recovery != null && _attempt == null) {
      if (recovery.interrupted &&
          recovery.summary.isEmpty &&
          recovery.frames.isEmpty &&
          recovery.snapshotJson == null) {
        _freshCurrent = false;
        return null;
      }
      _freshCurrent = true;
      // The overdraft flag changes how the captured records are projected, so
      // it is part of the signature. Archive changes reset [_currentKey].
      return _memoized(
        'recovery:${identityHashCode(recovery)}'
        '|overdraft:${app.includeShanghaiOverdraft}',
        () => _fromRecovery(recovery),
      );
    }
    if (_hasCompletedCurrentRead) {
      _freshCurrent = true;
      final pending = app.pendingCardSave;
      // A pending save can be replaced in place under the same id (verified
      // Octopus evidence rewrites the snapshot), so hash the instance too.
      final pendingKey = pending == null
          ? '-'
          : '${pending.pendingSaveId}@${identityHashCode(pending)}';
      return _memoized(
        'read:${_readStamp(app)}'
        '|octopus:${app.currentOctopusResult?.balanceMinor}'
        '|overdraft:${app.includeShanghaiOverdraft}'
        '|pending:$pendingKey'
        '|batch:${app.archive.committedBatchFor(app.completedCardCapture?.pendingSaveId)}'
        '|fingerprint:${app.lastCardFingerprint ?? '-'}',
        _fromCompletedRead,
      );
    }
    if (busy || app.nfcReleaseFailed || _error != null) return _current;
    return null;
  }

  /// Projecting the current read decodes the captured snapshot and runs the
  /// trip presenters over every record. The signature in [_buildCurrent] covers
  /// every input that changes the result (read stamp, overdraft interpretation,
  /// pending save, fingerprint) and an archive change resets [_currentKey];
  /// settings toggles reuse [_current] instead of rebuilding it per
  /// notification.
  _LiveReadCard? _memoized(String key, _LiveReadCard? Function() build) {
    if (key == _currentKey && _current != null) return _current;
    final built = build();
    if (_freshCurrent) _currentKey = key;
    return built;
  }

  _LiveReadCard? _fromCompletedRead() {
    final result = app.lastResult;
    if (result == null) return _current;
    final readAt = result.timestamp;
    final summary = _LiveCardSummary.fromRead(app);
    final fingerprint =
        app.lastCardFingerprint ?? app.pendingCardSave?.fingerprint;
    final saved = _archive
        .where(
          (item) =>
              item.card.saved && item.saved.cardFingerprint == fingerprint,
        )
        .firstOrNull;
    final pending = app.pendingCardSave;
    final capture = pending ?? app.completedCardCapture;
    final committedBatch = app.archive.committedBatchFor(
      capture?.pendingSaveId,
    );
    // A skipped save clears the prompt but leaves the new read in memory.
    // An equal or earlier replay can reuse a batch without changing its
    // original attempt id. Only the committed write can confirm that match.
    final sameSavedRead =
        saved != null &&
        pending == null &&
        (capture == null ||
            saved.history.batches.any(
              (batch) =>
                  batch.id == committedBatch ||
                  batch.decoded.snapshot?.extensions['captureAttemptId'] ==
                      capture.pendingSaveId,
            ));
    final imported = _matchingTuReaderArchive(fingerprint, app.applications);
    final overdraft = app.includeShanghaiOverdraft;
    final ArchiveHistoryResult? history;
    final List<GalleryRecord> records;
    if (sameSavedRead) {
      _ledgerInput = null;
      _readLedger = null;
      history = saved.history;
      records = _archiveOverdraft == overdraft
          ? saved.records
          : _galleryRecords(history, overdraft);
    } else if (capture?.sessionDataJson case final String json) {
      final ledger = _ledgerFor((
        json: json,
        id: capture!.pendingSaveId,
        readAt: capture.readAt ?? readAt,
        overdraft: overdraft,
        imported: imported?.history,
      ));
      if (ledger == null) {
        _freshCurrent = false;
        return _current;
      }
      history = ledger.history;
      records = ledger.records;
    } else {
      final current = _currentApplicationHistory(app.applications, readAt);
      history = imported == null
          ? current
          : _includeTuReaderHistory(current, imported.history);
      records = history == null
          ? const []
          : _galleryRecords(history, overdraft);
    }
    if (saved != null && fingerprint != null) {
      _knownSavedFaces[fingerprint] = (
        id: saved.card.id,
        face: saved.card.face,
      );
    }
    // The read-scoped archive query briefly clears while a read starts, so
    // reuse the saved face source already known for this card identity.
    final previousCard = _current?.card;
    final knownFace = fingerprint == null
        ? null
        : _knownSavedFaces[fingerprint];
    final rememberedFace = !sameSavedRead && saved == null
        ? knownFace ??
              (previousCard != null &&
                      previousCard.saved &&
                      _current?.fingerprint == fingerprint
                  ? (id: previousCard.id, face: previousCard.face)
                  : null)
        : null;
    final card = _liveCard(
      id: sameSavedRead
          ? saved.card.id
          : (fingerprint == null ? 'live-current' : 'live:$fingerprint'),
      saved: sameSavedRead,
      amusementIc:
          app.parsedCard == null &&
              app.felicaResult?.cardProductType == FelicaCardType.amusementIc
          ? AmusementIcArchiveIdentity.fromRead(app.felicaResult?.amusementIc)
          : null,
      customName: sameSavedRead ? saved.saved.customName : null,
      name: sameSavedRead ? saved.card.name : summary.name,
      cardNumber: summary.cardNumber,
      applicationNumbers: _observedApplicationNumbers(app.applications),
      evidence: app.applications,
      balance: summary.balance ?? '余额未知',
      octopusInclusiveBalanceMinor:
          app.currentOctopusResult?.purseValue.includingReserveMinor,
      currencyCode: summary.currencyCode,
      city: summary.city,
      type: summary.type,
      valid: sameSavedRead && summary.valid == '未知'
          ? saved.card.valid
          : summary.valid,
      readAt: readAt,
      count: records.length,
      applications: {
        ...summary.applications,
        if (sameSavedRead)
          ...tuReaderApplicationBrands(saved.history.cardExtensions),
      }.toList(),
      face: saved?.card.face ?? rememberedFace?.face,
    );
    if (!sameSavedRead) {
      final faceSource = saved?.card.id ?? rememberedFace?.id;
      if (faceSource != null) _faceSources[card] = faceSource;
    }
    return _LiveReadCard(
      card: card,
      fingerprint: fingerprint,
      expiryDate: app.parsedCard?.expiryDate,
      history: history,
      records: records,
      applications: app.applications,
      newerArchiveCard: sameSavedRead ? saved.newerHeader(readAt) : null,
      relatedArchiveId: imported?.saved.lastReadAt == null
          ? imported?.saved.id
          : null,
    );
  }

  // Archive matches and save notifications can change the card header while
  // the NFC snapshot and its journey evidence are still exactly the same.
  _ReadLedger? _ledgerFor(_ReadLedgerInput input) {
    if (_ledgerInput != input) {
      _ledgerInput = input;
      if (input.json.length < 32 * 1024 && input.imported == null) {
        _readLedger = AsyncSnapshot.withData(
          ConnectionState.done,
          _projectReadLedger(input),
        );
      } else {
        _readLedger = const AsyncSnapshot.waiting();
        unawaited(_loadReadLedger(input));
      }
    }
    return _readLedger?.data;
  }

  Future<void> _loadReadLedger(_ReadLedgerInput input) async {
    late AsyncSnapshot<_ReadLedger> result;
    try {
      final ledger = await compute(
        _projectReadLedger,
        input,
        debugLabel: 'TrafArch NFC journeys',
      );
      result = AsyncSnapshot.withData(ConnectionState.done, ledger);
    } catch (error, stack) {
      result = AsyncSnapshot.withError(ConnectionState.done, error, stack);
    }
    if (_disposed || _ledgerInput != input) return;
    _readLedger = result;
    _currentKey = null;
    _syncController();
    notifyListeners();
  }

  _LiveReadCard? _fromRecovery(RecoveryCapture capture) {
    final summary = capture.summary;
    final readAt = capture.readAt;
    final fingerprint = capture.pending?.fingerprint;
    final saved = fingerprint == null
        ? null
        : _archive
              .where((item) => item.saved.cardFingerprint == fingerprint)
              .firstOrNull;
    final capturedHistory = capture.snapshotJson == null
        ? null
        : _historyFromSnapshot(
            capture.snapshotJson!,
            id: capture.pending?.pendingSaveId ?? 'recovery',
            readAt: readAt,
          );
    final attempt = capture.pending?.pendingSaveId;
    // A restored older backup can have the same fingerprint without this
    // read. Replays can retain the original attempt ID of the saved batch.
    final confirmed =
        capture.saveDisposition == CaptureSaveDisposition.saved ||
        capture.saveDisposition == CaptureSaveDisposition.autoSaved;
    final sameSavedRead =
        saved != null &&
        !capture.canSave &&
        !capture.interrupted &&
        (confirmed || capture.saveDisposition == null) &&
        attempt != null &&
        attempt.isNotEmpty &&
        saved.history.batches.any(
          (batch) =>
              (confirmed && batch.id == capture.savedBatchId) ||
              batch.decoded.snapshot?.extensions['captureAttemptId'] == attempt,
        );
    // Saved trips may supplement the ledger. Read status belongs to this capture.
    final evidence = capture.applications(
      capturedHistory?.latestCapture?.snapshot,
    );
    final baseHistory = capture.snapshotJson == null
        ? _currentApplicationHistory(evidence, readAt) ?? saved?.history
        : capturedHistory;
    final imported = _matchingTuReaderArchive(fingerprint, evidence);
    final history = sameSavedRead
        ? saved.history
        : imported == null
        ? baseHistory
        : _includeTuReaderHistory(baseHistory, imported.history);
    final records =
        sameSavedRead && _archiveOverdraft == app.includeShanghaiOverdraft
        ? saved.records
        : history == null
        ? const <GalleryRecord>[]
        : _galleryRecords(history, app.includeShanghaiOverdraft);
    final decoded = summary['decoded'];
    final info = decoded is Map ? decoded['info'] : null;
    final local = decoded is Map ? decoded['localCard'] : null;
    final primaryWalletExpiry = switch (decoded) {
      {
        'parserId': CardParserIds.cityUnion,
        'cityUnionFiles': final List files,
      } =>
        capturedCityUnionExpiryDate(files.whereType<Map>()),
      {'parserId': final String id, 'localCard': final Map wallet}
          when CardParserIds.isLocalWalletPrimary(id) =>
        parseCardExpiryDate(wallet['expiryDate']),
      _ => null,
    };
    final expiryDate =
        parseCardExpiryDate(info is Map ? info['expireDate'] : null) ??
        primaryWalletExpiry ??
        capturedCardExpiryDate(capturedHistory?.latestCapture?.snapshot);
    final countWallet = recoveredCountWallet;
    // Older checkpoints could label an unsuccessful 8008 selection as an
    // unread HKD purse. A generic FeliCa result has no such account evidence.
    final product = FelicaCardType.values
        .where((type) => type.name == summary['productType'])
        .firstOrNull;
    final genericFelica =
        product == FelicaCardType.unknown ||
        (product == null && summary['cardType'] == 'felica_generic');
    final balanceSummary = genericFelica ? const <String, Object?>{} : summary;
    final capturedBalance = tuReaderText(balanceSummary['balanceText']);
    final snapshot = capturedHistory?.latestCapture?.snapshot;
    final conflict = RecoveryCapture.hasConflictingOctopusIds(snapshot);
    final purse = conflict ? null : capturedOctopusPurse(snapshot);
    final rejectedPurse =
        conflict || (purse == null && hasBlankOctopusPurse(snapshot));
    final hkdText =
        capturedBalance?.startsWith(r'HK$') == true ||
        capturedBalance?.startsWith('港币') == true;
    // A dual-application capture can also contain the TU-side CNY observation.
    // Keep the card face bound to the Octopus HKD amount or its read status.
    final octopusBalance =
        purse != null ||
        rejectedPurse ||
        balanceSummary['octopusInclusiveBalanceMinor'] is int ||
        capture.pending?.identity.cardType == CardTypes.octopusTunion ||
        capture.pending?.identity.cardType == CardTypes.octopus ||
        evidence.any((app) => app.appId == 'octopus' && app.confirmed) ||
        hkdText;
    final macauPrimary =
        decoded is Map &&
        decoded['parserId'] == CardParserIds.localCard &&
        local is Map &&
        local['currencyCode'] == 'MOP';
    final macauWallet = evidence.where((a) => a.appId == 'macau').firstOrNull;
    final rawBalance = macauPrimary
        ? _recoveredMacauBalance(local, macauWallet)
        : countWallet != null
        ? countWallet['remainingTrips'] is int
              ? '剩余 ${countWallet['remainingTrips']} 次'
              : '剩余次数未知'
        : octopusBalance
        ? switch (purse?.balanceMinor) {
            final minor? => GalleryCurrency.hkd.format(minor),
            null when purse != null => '港币净余额未知（卡类未确认）',
            null when rejectedPurse => '港币余额未读取',
            null => hkdText ? capturedBalance!.split(' (￥').first : '港币余额未读取',
          }
        : capturedBalance;
    final context = snapshot?.context;
    final sourceId = snapshot?.extensions['captureAttemptId'];
    final item = capture.pending;
    // A missing summary can be rebuilt only from this same capture, never
    // from a newer wallet entry returned by the archive subscription.
    final fallback =
        !capture.interrupted &&
            item != null &&
            item.readAt?.isAtSameMomentAs(capture.readAt) == true &&
            (sourceId == null || item.pendingSaveId == sourceId)
        ? item
        : null;
    final decodedCurrency = switch (decoded) {
      {'wallets': [{'currency': final String code}]} => tuReaderText(code),
      {'parserId': final String id, 'localCard': final Map wallet}
          when CardParserIds.isLocalWalletPrimary(id) =>
        tuReaderText(wallet['currencyCode']),
      _ => null,
    };
    final currency = countWallet != null
        ? null
        : macauPrimary
        ? 'MOP'
        : octopusBalance
        ? 'HKD'
        : tuReaderText(balanceSummary['currencyCode']) ??
              tuReaderText(capture.pending?.currencyCode) ??
              decodedCurrency ??
              context?.currencyCode;
    final cardNumber =
        tuReaderText(summary['cardNumber']) ??
        tuReaderText(fallback?.cardNumber);
    final balanceFen = switch (balanceSummary['balanceFen']) {
      final int amount => amount,
      _ when rawBalance == null => _recoveredPendingBalance(
        fallback,
        snapshot,
        currency,
      ),
      _ => null,
    };
    final isFelica = summary['idm'] is String || product != null;
    final applications = <String>{
      if (product == FelicaCardType.suica) 'suica',
      if (product?.isOctopusFamily == true) 'octopus',
      if (isFelica && product == null)
        ...switch (summary['cardType']) {
          'octopus_lingnan_dual' || 'octopus_shenzhen_tong_dual' => ['octopus'],
          final String type => _applicationsForCardType(type),
          _ => [if (octopusBalance) 'octopus'],
        },
      if (!isFelica && octopusBalance) 'octopus',
      for (final a in evidence)
        if (a.confirmed) a.appId,
    }.toList();
    final identity = capture.pending?.identity;
    final capturedType =
        identity?.cardType ?? tuReaderText(summary['cardType']);
    final isAmusementIc = fallback != null
        ? fallback.identity.cardType == CardTypes.amusementIc
        : product == FelicaCardType.amusementIc ||
              (product == null &&
                  (capturedType == CardTypes.amusementIc ||
                      (decoded is Map &&
                          decoded['productType'] ==
                              FelicaCardType.amusementIc.name)));
    final AmusementIcArchiveIdentity? amusementIc;
    if (!isAmusementIc) {
      amusementIc = null;
    } else if (capture.snapshotJson != null) {
      // Only the original checkpoint can identify this read. In particular a
      // damaged code must not be repaired from the wallet or a loose summary.
      final projection = capturedHistory == null || fallback == null
          ? null
          : projectAmusementIcArchive(capturedHistory, pending: fallback);
      amusementIc = AmusementIcArchiveIdentity.fromCapturedData(
        projection?.data,
      );
    } else {
      // A partial read has no archive. Preserve a confirmed issuer on its own.
      amusementIc = AmusementIcArchiveIdentity.fromRead(
        decoded is Map
            ? AmusementIcData.fromJson(decoded['amusementIc'])
            : null,
      );
    }
    // Apply the current display option to the captured TU wallet, never to
    // the CU companion, a separate observation or a previously adjusted text.
    final display = ShanghaiBalanceDisplay.forCard(
      includeShanghaiOverdraft: app.includeShanghaiOverdraft,
      parserId: context?.systemId,
      applicationId: context?.applicationId,
      cardType: context?.displayCardType ?? capturedType,
      currencyCode: currency,
    );
    // The TU account status can say "unread" when a CU or local wallet did
    // return the primary balance. Require that same capture's currency, scale
    // and observation before displaying its amount instead of the TU status.
    final parser = context?.systemId;
    final localOrCu =
        parser == CardParserIds.cityUnion ||
        CardParserIds.isLocalWalletPrimary(parser) ||
        parser == CardParserIds.shenzhenTunion ||
        parser == CardParserIds.lingnanTunion;
    final walletBalance =
        context != null &&
            context.currencyCode == 'CNY' &&
            currency == 'CNY' &&
            context.minorUnitDigits == 2 &&
            !context.extensions.containsKey('balanceInterpretation') &&
            (display.offsetFen != 0 ||
                (localOrCu && context.observedFields['balanceFen'] == true))
        ? display.formatBalance(balanceFen)
        : null;
    final card = _liveCard(
      id: sameSavedRead
          ? saved.card.id
          : (fingerprint == null ? 'live-recovery' : 'live:$fingerprint'),
      saved: sameSavedRead,
      amusementIc: amusementIc,
      customName: sameSavedRead ? saved.saved.customName : null,
      name: sameSavedRead
          ? saved.card.name
          : officialCardDisplayName(
                  tuReaderText(summary['cardType']) ??
                      capture.pending?.identity.cardType ??
                      '',
                  tuReaderText(summary['cardName']) ??
                      tuReaderText(fallback?.identity.officialName),
                ) ??
                saved?.card.name ??
                '上次读取的交通卡',
      cardNumber: cardNumber,
      applicationNumbers: _observedApplicationNumbers(evidence),
      evidence: evidence,
      balance:
          walletBalance ??
          rawBalance ??
          (balanceFen == null
              ? '余额未知'
              : (currency == 'JPY'
                    ? formatJpyAmount(balanceFen)
                    : '${currency ?? ''} ${(balanceFen / 100).toStringAsFixed(2)}')),
      currencyCode: countWallet != null
          ? null
          : currency ?? (sameSavedRead ? saved.card.currencyCode : null),
      octopusInclusiveBalanceMinor:
          purse?.includingReserveMinor ??
          switch (balanceSummary['octopusInclusiveBalanceMinor']) {
            final int minor when !rejectedPurse => minor,
            _ => null,
          },
      city: saved?.card.city ?? tuReaderText(identity?.cityName) ?? '未知',
      type:
          saved?.card.type ??
          switch (capturedType) {
            null => '交通卡',
            // Cash-only reads have a parser id and no archive card type.
            CardParserIds.tunionCash => transitTypeLabel(capturedType),
            _ => cardTypeLabel(capturedType),
          },
      valid: expiryDate != null
          ? expertDate(expiryDate)
          : saved?.card.valid ?? '未知',
      readAt: readAt,
      count: records.length,
      applications: applications.isEmpty && !isFelica
          ? saved?.card.applications ?? const []
          : applications,
    );
    if (!sameSavedRead && saved != null) {
      _faceSources[card] = saved.card.id;
    }
    return _LiveReadCard(
      card: card,
      fingerprint: fingerprint,
      expiryDate: expiryDate,
      history: history,
      records: records,
      applications: evidence,
      recoveredSnapshot: capturedHistory?.latestCapture?.snapshot,
      newerArchiveCard: sameSavedRead ? saved.newerHeader(readAt) : null,
      relatedArchiveId: imported?.saved.lastReadAt == null
          ? imported?.saved.id
          : null,
    );
  }

  @override
  Future<({String message, bool succeeded})?> save(
    String name, {
    Future<ArchiveConflictPolicy?> Function()? resolveConflict,
  }) async {
    if (_closing) return null;
    final recovery = app.recoveredCapture;
    final pending = recovery?.pending ?? app.pendingCardSave;
    if (pending == null) return null;
    final origin = navigation.navigationStack.last;
    bool ownsPrompt() =>
        !_disposed &&
        navigation.page == origin.page &&
        navigation.navigationStack.last.id == origin.id &&
        (app.recoveredCapture?.pending ?? app.completedCardCapture)
                ?.pendingSaveId ==
            pending.pendingSaveId;

    Future<ArchiveSaveResult> saveWith(
      ArchiveConflictPolicy policy, {
      String? expectedCardId,
    }) async {
      if (!identical(recovery, app.recoveredCapture)) {
        return ArchiveSaveResult.stale;
      }
      return recovery == null
          ? app.savePendingCard(
              pending.pendingSaveId,
              conflictPolicy: policy,
              initialCustomName: name,
              expectedCardId: expectedCardId,
            )
          : app.saveRecoveredCapture(
              conflictPolicy: policy,
              initialCustomName: name,
              expectedCardId: expectedCardId,
            );
    }

    var result = await saveWith(app.archiveConflictPolicy);
    if (!ownsPrompt()) return null;
    if (result == ArchiveSaveResult.needsConfirmation) {
      final target = app.archive.matchedCard?.id;
      final chosen = await resolveConflict?.call();
      if (!ownsPrompt()) return null;
      if (chosen == null) return (message: '已取消保存', succeeded: false);
      result = target == null
          ? ArchiveSaveResult.stale
          : await saveWith(chosen, expectedCardId: target);
      if (!ownsPrompt()) return null;
      if (result == ArchiveSaveResult.stale) {
        return (message: '原卡片已变化，请重新确认保存', succeeded: false);
      }
    }
    final message = result == ArchiveSaveResult.skipped
        ? '已跳过已存在的记录'
        : result.succeeded
        ? '已保存到卡包'
        : '卡片保存失败';
    if (origin.overlay == GalleryOverlay.save &&
        result != ArchiveSaveResult.failed) {
      navigation.back();
    }
    _syncController(publish: true);
    notifyListeners();
    return (message: message, succeeded: result.succeeded);
  }

  @override
  Future<bool> rename(String name) async {
    final trimmed = name.trim();
    final route = navigation.navigationStack.last;
    // The selected card may fall back to the last scan when a wallet row
    // disappears. A pending edit only belongs to the card that opened it.
    if (trimmed.isEmpty ||
        route.overlay != GalleryOverlay.rename ||
        !navigation.cards.any(
          (card) => card.id == route.cardId && card.saved,
        )) {
      return false;
    }
    await app.cardRepository.renameCard(route.cardId, trimmed);
    if (_disposed || navigation.navigationStack.last.id != route.id) {
      return false;
    }
    navigation.back();
    return true;
  }

  @override
  Future<void> setAutoSaveEnabled(bool value) => app.setAutoSaveEnabled(value);

  @override
  Future<void> setIncludeOverdraft(bool value) async {
    final write = app.setIncludeShanghaiOverdraft(value);
    navigation.includeOverdraft = value;
    _syncController();
    await write;
  }

  @override
  Future<void> setIncludeOctopusOverdraft(bool value) =>
      app.setIncludeOctopusOverdraft(value);

  @override
  Future<void> setLogs(bool value) async {
    final write = app.setLoggingEnabled(value);
    navigation.logsEnabled = value;
    _syncController();
    await write;
  }

  @override
  Future<void> setHaptic(bool value) async {
    // publishes before awaiting storage, so this notification already syncs
    // the Gallery flag; _syncController publishes only when it changed.
    final write = app.setHapticEnabled(value);
    navigation.hapticEnabled = value;
    _syncController();
    await write;
  }

  @override
  Future<void> setMonet(bool value) => app.setMonetEnabled(value);

  @override
  Future<void> setThemeMode(ThemeMode value) =>
      app.settings.setThemeMode(value);

  @override
  Future<void> setManualPalette(String value) =>
      app.settings.setManualPalette(value);

  @override
  Future<void> setDockedNavigation(bool value) =>
      app.settings.setDockedNavigation(value);

  Future<bool> openQr() async {
    if (_disposed || openingQr || app.qrAcquiring || !_homeVisible) return true;
    _qrOpenInterrupted = false;
    openingQr = true;
    notifyListeners();
    try {
      if (_closing) {
        await app.stop();
      } else if (!app.finishingReadLocally && !_deciding && _conflict == null) {
        // A local save prompt owns no NFC session. Cancelling it here would
        // record a skip even though the user only opened the QR page.
        await cancel();
      }
      if (_disposed || _qrOpenInterrupted || !_homeVisible) return true;
      if (app.nfcReleaseFailed) return false;
      navigation.navigate(GalleryPage.qr);
      return true;
    } finally {
      openingQr = false;
      if (!_disposed) notifyListeners();
      _scheduleListening();
    }
  }

  void selectExpertTab(ExpertReadTab tab) {
    expertTab = tab;
    notifyListeners();
  }

  @override
  Future<void> start() async {
    if (_disposed ||
        busy ||
        _attempt != null ||
        _holds > 0 ||
        _presentingUpdate ||
        app.nfcUnavailableMessage != null ||
        _closing ||
        openingQr ||
        app.qrAcquiring ||
        navigation.page != GalleryPage.home) {
      return;
    }
    if (app.foregroundSupported) {
      if (app.nfcReleaseFailed) {
        // Retry the same retirement first. A fresh passive wait must not
        // consume the previous card's evidence before a tag is promoted.
        final guide = _guideRevision;
        await cancel();
        if (_disposed ||
            guide != _guideRevision ||
            app.nfcReleaseFailed ||
            !_homeRetryVisible) {
          return;
        }
      }
      // Foreground discovery waits for startup recovery. Claim only the page
      // now, leaving the previous capture and QR intact until a tag arrives.
      app.claimStartupNavigation();
      _endGuide();
      _guideRevision++;
      _guideRetried = false;
      _guiding = true;
      promptStage = _ReadPromptStage.waiting;
      // Waiting can end without a tap. Only _readCard starts a new attempt
      // and supersedes the previous result and its failure status.
      _syncController();
      notifyListeners();
      _scheduleListening();
      return;
    }
    await _readCard();
  }

  @override
  Future<void> cancel() async {
    if (_disposed || _closing) return;
    _endGuide();
    final token = _attempt;
    final context = _host;
    if (token != null && context != null && context.mounted) {
      GalleryFeedbackHost.readStatus(context, token, null);
    }
    // Once a tag is promoted, the old ledger is no longer current. Retain
    // its Home summary when navigation or a pause interrupts acquisition.
    if (_needsNfcSession && app.lastResult != null) {
      _error = _ReadFailure.interrupted;
    }
    _attempt = null;
    _closing = true;
    _declineConflict();
    try {
      await app.stop();
    } finally {
      _closing = false;
      if (!_disposed) {
        _deciding = false;
        _scheduleListening();
        _syncController();
        notifyListeners();
      }
    }
  }

  @override
  void didChangeMetrics() {
    if (!_watchingWallet) return;
    // A split-screen resize can reveal cached sliver children without any
    // scrolling or new mounts. Recheck only after the viewport is laid out.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _walletPreload.schedule(),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground && openingQr) _qrOpenInterrupted = true;
    if (!_foreground && _guiding && _guideRetried) {
      _endGuide();
      _refreshReadUi();
    }
    if (!_foreground && _hasPendingWait) {
      unawaited(_stopWaiting());
    }
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        _needsNfcSession) {
      unawaited(cancel());
    }
    _scheduleListening();
    if (state == AppLifecycleState.resumed) {
      _indexer.schedule();
      _walletPreload.schedule();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _endArchivePress();
      _walletPreload.clear();
    }
  }

  @override
  void didHaveMemoryPressure() {
    _endArchivePress();
    _indexer.pause();
    if (app.recoveredCapture case final capture?) _rawEvidence[capture] = null;
    _lastDetail = null;
    _walletPreload.clear(suspend: true);
    _walletPreparation.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _endArchivePress();
    _lastDetail = null;
    _disposed = true;
    _indexer.dispose();
    _annual.dispose();
    _retry?.cancel();
    _reconnectWindow?.cancel();
    _declineConflict();
    _host = null;
    if (!app.disposed && app.scan.listening) unawaited(app.stopListening());
    _walletPreload.clear();
    _firstReadArchive?.cancel();
    _walletPreparation.dispose();
    _homePreparation.dispose();
    for (final timer in _facePending.values) {
      timer.cancel();
    }
    _facePending.clear();
    _midnight?.cancel();
    unawaited(_walletSubscription?.cancel());
    unawaited(_detailSubscription?.cancel());
    unawaited(_archiveSubscription?.cancel());
    app.removeListener(_appChanged);
    navigation.removeListener(_navigationChanged);
    super.dispose();
  }
}

typedef _ReadLedgerInput = ({
  String json,
  String id,
  DateTime readAt,
  bool overdraft,
  ArchiveHistoryResult? imported,
});
typedef _ReadLedger = ({
  ArchiveHistoryResult? history,
  List<GalleryRecord> records,
});

_ReadLedger _projectReadLedger(_ReadLedgerInput input) {
  final captured = _historyFromSnapshot(
    input.json,
    id: input.id,
    readAt: input.readAt,
  );
  final history = input.imported == null
      ? captured
      : _includeTuReaderHistory(captured, input.imported!);
  return (
    history: history,
    records: history == null
        ? const []
        : _galleryRecords(history, input.overdraft),
  );
}

int? _recoveredPendingBalance(
  PendingCardSave? pending,
  CardSessionSnapshot? snapshot,
  String? currency,
) {
  if (pending == null || snapshot == null) return null;
  final context = snapshot.context;
  if (context.observedFields['balanceFen'] != true ||
      context.extensions.containsKey('balanceInterpretation') ||
      currency != context.currencyCode ||
      currency != pending.currencyCode) {
    return null;
  }
  // Older Macau Pass captures stored card units, not MOP minor units.
  if (currency == 'MOP') {
    final purse = snapshot.extensions['macauPass'];
    if (purse is! Map || purse['version'] != 2) return null;
  }
  return switch ((currency, context.minorUnitDigits)) {
    ('JPY', 0) || ('CNY' || 'HKD' || 'MOP', 2) => pending.balanceFen,
    _ => null,
  };
}

String _recoveredMacauBalance(Map wallet, ApplicationEvidence? application) {
  final stored = wallet['balance'];
  final minor =
      application?.balanceFen ??
      (stored is int
          ? MacauPassCard.capturedBalanceMinor(stored, wallet['macauVersion'])
          : null);
  return minor == null
      ? '余额未知'
      : const ArchiveContext(
          currencyCode: 'MOP',
          minorUnitDigits: 2,
        ).formatAmount(minor);
}

String? _readStamp(AppDependencies app) {
  final result = app.lastResult;
  if (result == null) return null;
  return '${result.sessionId}|${result.uid}|${result.timestamp.microsecondsSinceEpoch}';
}

class _LiveCardSummary {
  const _LiveCardSummary({
    required this.name,
    required this.balance,
    required this.cardNumber,
    required this.city,
    required this.type,
    required this.currencyCode,
    required this.applications,
    required this.valid,
  });

  factory _LiveCardSummary.fromRead(AppDependencies app) {
    final parsed = app.parsedCard;
    final felica = app.felicaResult;
    final name = felica != null && parsed == null
        ? felica.displayName
        : transitDisplayName(
            parserId: parsed?.parserId,
            identifiedName: app.lastIdentified?.displayName,
            localName: parsed?.localCard?.info.cardKindLabel,
          );
    final String? balance;
    final String? currencyCode;
    if (app.isOctopusCard) {
      final result = app.currentOctopusResult;
      balance = switch (result?.balanceMinor) {
        final minor? => GalleryCurrency.hkd.format(minor),
        null when result != null => '港币净余额未知（卡类未确认）',
        null => '港币余额未读取',
      };
      currencyCode = 'HKD';
    } else if (felica != null && parsed == null) {
      balance = felica.cardProductType == FelicaCardType.amusementIc
          ? null
          : felica.wallets.length == 1
          ? felica.wallets.single.balanceText ?? '余额未知'
          : null;
      currencyCode = felica.wallets.length == 1
          ? felica.wallets.single.currency
          : null;
    } else if (parsed != null) {
      final parserId = parsed.parserId;
      final local = parsed.localCard?.info;
      if (parserId == CardParserIds.tunionCash ||
          parserId == CardParserIds.motBmac) {
        balance = null;
        currencyCode = null;
      } else if (local?.isCika == true && parserId == CardParserIds.localCard) {
        balance = local!.observedRemainingTrips == null
            ? '剩余次数未知'
            : '剩余 ${local.observedRemainingTrips} 次';
        currencyCode = null;
      } else if (CardParserIds.isTUnionFamily(parserId) ||
          parserId == CardParserIds.cityUnion) {
        final observedBalance =
            GalleryBalancePresentation.observedCardBalanceMinor(parsed);
        final direct =
            parserId == CardParserIds.cityUnion ||
            BalanceInterpretation.fromParsedCard(parsed).semantics ==
                BalanceSemantics.direct;
        balance = direct
            ? app.balanceDisplay.formatBalance(
                    observedBalance,
                    symbol: app.cardCurrency.symbol,
                  ) ??
                  '余额未知'
            : '账户余额未知';
        currencyCode = direct ? app.cardCurrency.code : null;
      } else if (GalleryBalancePresentation.observedCardBalanceMinor(parsed)
          case final observedBalance?) {
        balance = local?.isMacauPass == true
            ? const ArchiveContext(
                currencyCode: 'MOP',
                minorUnitDigits: 2,
              ).formatAmount(observedBalance)
            : '${app.cardCurrency.symbol}'
                  '${(observedBalance / 100).toStringAsFixed(2)}';
        currencyCode = local?.currencyCode ?? app.cardCurrency.code;
      } else {
        balance = '余额未知';
        currencyCode = local?.currencyCode;
      }
    } else {
      balance = null;
      currencyCode = null;
    }
    final identified = app.lastIdentified;
    final city =
        identified?.identity.cityName ??
        (app.cityUnionDetected
            ? app.cuCityNameOf(app.cardCityCode)
            : app.cityNameOf(app.cardCityCode)) ??
        (parsed?.localCard?.info.isMacauPass == true ? '澳门' : '未知');
    final cardType = identified?.identity.cardType;
    final type = cardType == null
        ? felica?.displayName ?? transitTypeLabel(parsed?.parserId)
        : cardTypeLabel(cardType);
    final confirmedApplications = {
      for (final application in app.applications)
        if (application.confirmed) application.appId,
    };
    final applications = <String>[
      if (felica?.cardProductType == FelicaCardType.suica) 'suica',
      if (app.isOctopusCard && felica?.cardProductType != FelicaCardType.suica)
        'octopus',
      if ((parsed != null && CardParserIds.isTUnionFamily(parsed.parserId)) ||
          confirmedApplications.contains('tu'))
        'tu',
      if (confirmedApplications.contains('cu') ||
          parsed?.dualApplication == true ||
          parsed?.parserId == CardParserIds.cityUnion)
        'cu',
      ..._regionalApplications(
        parsed,
        confirmedApplications: confirmedApplications,
      ),
    ];
    return _LiveCardSummary(
      name: name,
      balance: balance,
      cardNumber:
          identified?.cardNumber ?? parsed?.localCard?.info.displayCardNumber,
      city: city,
      type: type,
      currencyCode: currencyCode,
      applications: applications,
      valid: expertDate(parsed?.expiryDate),
    );
  }

  final String name;
  final String? balance;
  final String? cardNumber;
  final String city;
  final String type;
  final String? currencyCode;
  final List<String> applications;
  final String valid;
}

class _LiveReadCard {
  _LiveReadCard({
    required this.card,
    required this.fingerprint,
    required this.expiryDate,
    required this.history,
    required this.records,
    required this.applications,
    this.recoveredSnapshot,
    this.newerArchiveCard,
    this.relatedArchiveId,
  });

  final GalleryCard card;
  final GalleryCard? newerArchiveCard;
  final String? fingerprint;
  final DateTime? expiryDate;
  final String? relatedArchiveId;
  final ArchiveHistoryResult? history;
  // The ledger may include a newer saved read of this card. Expert fields
  // still belong to the exact checkpoint that was restored.
  final CardSessionSnapshot? recoveredSnapshot;
  final List<GalleryRecord> records;
  final List<ApplicationEvidence> applications;

  // Only this read's verified 0x0B purchases belong here. An archive may
  // contain other observations of the same slots or a newer read of this card.
  late final List<GalleryRecord> tripPageRecords = _withCashPurchases(
    records,
    applications,
  );
}

List<GalleryRecord> _withCashPurchases(
  List<GalleryRecord> ledger,
  List<ApplicationEvidence> applications,
) {
  final cash = applications
      .where(
        (app) =>
            app.appId == 'tuCash' &&
            app.probed &&
            app.confirmed &&
            (app.state == ApplicationProbeState.readSucceeded ||
                app.state == ApplicationProbeState.partial),
      )
      .singleOrNull
      ?.payload;
  if (cash is! TUnionCashLog || !cash.confirmed) return ledger;
  final purchases = cash.records
      .where((row) => row.time != null && (row.amountFen ?? 0) > 0)
      .toList();
  if (purchases.isEmpty) return ledger;
  mergeSort(purchases, compare: (a, b) => b.time!.compareTo(a.time!));
  const source = '交通联合电子现金 · 0x0B';
  const cny = ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2);
  final rows = <GalleryRecord>[
    for (final row in purchases)
      {
        'kind': 'other',
        'title': '交通联合电子现金消费',
        'sub': '此笔消费不计入钱包统计',
        'mode': '其他',
        'source': source,
        'isoDate': _tripIsoDay(row.time!),
        'time': row.time!.toIso8601String().substring(11, 19),
        'amount': '-${cny.formatAmount(row.amountFen!)}',
        'applicationEvidence': [
          ('记录槽位', '${row.recordNumber}'),
          ('交易原码', row.rawHex),
        ],
      },
  ];
  // Preserve the ledger's order, including day-only Suica entries. Wallet
  // observations win ties and the combined list never feeds accounting.
  final combined = <GalleryRecord>[];
  var next = 0;
  for (final item in ledger) {
    if (next < rows.length) {
      final key = _tripSortKey(item);
      while (next < rows.length &&
          _tripSortKey(rows[next]).compareTo(key) > 0) {
        combined.add(rows[next++]);
      }
    }
    combined.add(item);
  }
  combined.addAll(rows.skip(next));
  return List.unmodifiable(combined);
}

/// Index rows allow scrolling and navigation immediately. Only mounted wallet
/// rows request their capture's balance interpretation and imported brands.
class _WalletIndexCard extends GalleryCard {
  static String _indexName(SavedCard row) =>
      row.cardType == CardTypes.amusementIc
      ? tuReaderText(row.customName) ?? cardTypeLabel(row.cardType)
      : row.displayName;

  _WalletIndexCard(SavedCard row)
    : _fingerprint = row.cardFingerprint,
      _updatedAt = row.updatedAt,
      _lastReadAt = row.lastReadAt,
      super.live(
        id: row.id,
        saved: true,
        name: _indexName(row),
        amusementIc: row.cardType == CardTypes.amusementIc
            ? AmusementIcArchiveIdentity.fromCapturedData(null)
            : null,
        pan: row.cardNumber ?? '未提供',
        tail: '——',
        rawBalance: '——',
        currencyCode: null,
        city: row.cityName ?? '未知',
        type: cardTypeLabel(row.cardType),
        valid: '未知',
        when: '日期未记录',
        count: '未加载',
        applications: const [],
        face: 'blue',
      );

  final String _fingerprint;
  final int _updatedAt;

  bool matchesIndexRow(SavedCard row) =>
      row.id == id &&
      row.cardFingerprint == _fingerprint &&
      row.updatedAt == _updatedAt &&
      row.lastReadAt == _lastReadAt &&
      _indexName(row) == name &&
      (row.cityName ?? '未知') == city &&
      cardTypeLabel(row.cardType) == type &&
      (row.cardNumber ?? '未提供') == pan;

  // Keep only the raw index values. A mounted row or a direct preview is
  // the first consumer of these labels, even when the whole index refreshes.
  final int? _lastReadAt;
  late final _tailLabel = _tail(pan);
  late final _timeLabel = _lastReadAt == null
      ? super.when
      : _readTime(DateTime.fromMillisecondsSinceEpoch(_lastReadAt));

  @override
  String get tail => _tailLabel;

  @override
  String get when => _timeLabel;
}

class _WalletCardPreview extends StatefulWidget {
  const _WalletCardPreview({
    super.key,
    required this.card,
    required this.pinnedHeight,
    required this.builder,
  });

  final GalleryCard card;
  final double pinnedHeight;
  final Widget Function(GalleryCard) builder;

  @override
  State<_WalletCardPreview> createState() => _WalletCardPreviewState();
}

class _WalletCardPreviewState extends State<_WalletCardPreview> {
  Future<GalleryCard?>? _future;
  GalleryCard? _placeholder;
  (AppDependencies, GalleryCard, bool)? _input;
  _WalletDetailPreloader? _preloader;

  // A sliver also mounts rows outside the viewport as a scroll buffer.
  // Check geometry at idle, after layout, instead of on every scroll tick.
  double? get visibleTop {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final RenderObject? viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final bottom = top + box.size.height - _GalleryWalletItem.bottomGap;
    if (!top.isFinite ||
        bottom <= widget.pinnedHeight ||
        top >= viewport.size.height) {
      return null;
    }
    return top;
  }

  @override
  void dispose() {
    _preloader?.detach(this);
    super.dispose();
  }

  Future<GalleryCard?> _load(AppDependencies app, String id) async {
    final repo = app.cardRepository;
    try {
      // The display index has no validated AIC identity. Only a mounted row
      // needs to check one card's batches, including a possible older capture.
      final header = widget.card.amusementIc == null
          ? await repo.displayIndex.header(id)
          : null;
      if (header != null) {
        return _ArchiveDisplayCodec.readHeader(
          id,
          jsonDecode(header) as GalleryRecord,
          app.includeShanghaiOverdraft,
        );
      }
    } on Object {
      // A bad derived header must not prevent a wallet preview.
    }
    final row = await repo.walletPreview(id);
    if (row == null) return null;
    final saved = row.card;
    final scalar = saved.sessionDataJson;
    final latest = scalar == null
        ? null
        : CardSessionSnapshot.decodeResult(scalar);
    // A partial capture may rely on an older observed balance. Resolve the
    // original source for this visible card using the same archive rules.
    final needsEarlierBalance =
        saved.balanceFen != null &&
        latest?.snapshot?.context.observedFields['balanceFen'] != true;
    if (needsEarlierBalance || saved.cardType == CardTypes.amusementIc) {
      final payload = await repo.readArchivePayload(id);
      final input = (payload, saved, app.includeShanghaiOverdraft);
      if (payload == null || payload.length <= 8 * 1024) {
        return _retainedHeader(input);
      }
      return compute(
        _retainedHeader,
        input,
        debugLabel: 'TrafArch wallet header',
      );
    }
    final history = ArchiveHistoryResult(
      card: saved,
      latestCapture: latest,
      cardExtensions: row.extensions,
    );
    return _LiveArchiveCard.header(
      app.includeShanghaiOverdraft,
      saved,
      history,
      null,
    );
  }

  static GalleryCard _retainedHeader((String?, SavedCard, bool) input) {
    final (payload, saved, includeOverdraft) = input;
    final document = payload == null
        ? null
        : CardArchiveDocument.decode(payload);
    final history = ArchiveHistory.project(
      ArchiveRows.fromDocument(document),
      includeRecords: false,
    );
    return _LiveArchiveCard.header(
      includeOverdraft,
      history.card ?? saved,
      history,
      null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final live = _GalleryLiveScope.of(context);
    final card = widget.card;
    if (live == null || card is! _WalletIndexCard) {
      return widget.builder(card);
    }
    final input = (live.app, card, live.app.includeShanghaiOverdraft);
    if (_input != input) {
      _preloader?.detach(this);
      // A slow header is still a visible row. Register the mounted card
      // before fetching it so the first viewport keeps its startup result.
      final position = Scrollable.maybeOf(context)?.position;
      if (position != null) {
        _preloader = live._walletPreload;
        _preloader!.attach(this, position);
      }
      _input = input;
      final placeholder = GalleryCard.preview(card);
      _placeholder = placeholder;
      _future = _load(live.app, card.id).then((header) {
        // The face can arrive before the balance and brands. Keep it on
        // the very first header frame, including inside the drag overlay.
        if (header != null && placeholder.image != null) {
          header
            ..face = placeholder.face
            ..image = placeholder.image
            ..imageSize = placeholder.imageSize
            ..listCrop = placeholder.listCrop
            ..detailCrop = placeholder.detailCrop;
        }
        return header;
      });
    }
    return FutureBuilder<GalleryCard?>(
      key: ObjectKey(_future),
      future: _future,
      builder: (context, result) =>
          widget.builder(result.data ?? _placeholder!),
    );
  }
}

/// A detached single-card projection. Only the most recently opened card
/// and the bounded visible rows can be retained in a wallet session.
/// A new subscription checks SQLite before returning the same row object.
/// Extra imports can change matching and always require a new projection.
class _WalletDetailCache {
  _WalletDetailCache(
    this.id,
    this.includeOverdraft, {
    ArchiveDetailCache? input,
  }) : input = input ?? ArchiveDetailCache();
  final String id;
  final bool includeOverdraft;
  final ArchiveDetailCache input;
  ArchiveRows? _row;
  _LiveArchiveCard? _result;

  Future<List<_LiveArchiveCard>> project(List<ArchiveRows> rows) async {
    final row = rows.singleOrNull;
    if (row == null || row.card?.id != id || row.documentReadIssue != null) {
      _row = null;
      _result = null;
      return _GalleryLiveRead._projectArchives(rows, includeOverdraft);
    }
    var item = _result;
    if (item == null || !identical(_row, row)) {
      final archive = await _GalleryLiveRead._projectArchives(
        rows,
        includeOverdraft,
      );
      item = archive.singleOrNull;
      _row = row;
      _result = item;
      if (item == null) return archive;
    }
    // The UI can rename a card and restore or edit its artwork. Each route
    // gets a fresh header, never a previous route's mutable card or crop.
    return [
      _LiveArchiveCard(
        saved: item.saved,
        history: item.history,
        card: GalleryCard.preview(item.card),
        records: item.records,
        tuReaderArchiveId: item.tuReaderArchiveId,
        importedFingerprints: item.importedFingerprints,
      ),
    ];
  }
}

class _LiveArchiveCard extends _WalletCardView {
  const _LiveArchiveCard({
    required super.saved,
    required this.history,
    required super.card,
    required super.records,
    required this.tuReaderArchiveId,
    required this.importedFingerprints,
  });

  factory _LiveArchiveCard.fromArchive(
    bool includeOverdraft,
    SavedCard saved,
    ArchiveRows row,
    _PreparedCaptures? prepared,
  ) {
    final slots = prepared?.slots ?? ArchiveBatchRecords();
    final history = ArchiveHistory.project(row, batchRecords: slots);
    final records = _galleryRecords(
      history,
      includeOverdraft,
      batchRecords: slots,
      prepared: prepared?.bySlots,
    );
    final count = ArchiveRecordCount.fromHistory(history);
    final card = header(
      includeOverdraft,
      saved,
      history,
      count.savedRecordCount ?? records.length,
    );
    return _LiveArchiveCard(
      saved: saved,
      history: history,
      card: card,
      records: records,
      tuReaderArchiveId: history.cardExtensions['tuReaderDatabase'] is Map
          ? saved.id
          : null,
      importedFingerprints: tuReaderCardFingerprints(history.cardExtensions),
    );
  }

  static GalleryCard header(
    bool includeOverdraft,
    SavedCard saved,
    ArchiveHistoryResult history,
    int? count,
  ) {
    if (saved.cardType == CardTypes.amusementIc) {
      final projection = projectAmusementIcArchive(history);
      return _amusementIcCard(
        id: saved.id,
        saved: true,
        identity: AmusementIcArchiveIdentity.fromCapturedData(projection.data),
        customName: saved.customName,
        readAt: projection.readAt,
      );
    }
    final raw =
        history.latestCapture?.snapshot?.extensions['applicationEvidence'];
    final evidence = ApplicationEvidence.parseList(raw);
    final confirmedApplications = raw is List && raw.isNotEmpty
        ? {
            for (final app in evidence)
              if (app.confirmed) app.appId,
          }
        : null;
    final observedNumbers = _observedApplicationNumbers([
      ...evidence,
      for (final batch in history.batches)
        ..._snapshotApplications(batch.decoded),
    ]);
    final parsedApps = tuReaderMatchedApplications(history.cardExtensions);
    final importedApps = saved.identificationSource == 'tu_reader'
        ? parsedApps
        : const <Map<String, dynamic>>[];
    final importedNumbers = _importedApplicationNumbers(parsedApps);
    final capturedNumber =
        tuReaderText(saved.cardNumber) ?? observedNumbers.values.firstOrNull;
    final applicationNumbers = {
      // When the archive has only an unlabeled captured number, use that
      // number directly rather than replacing it with a secondary app.
      if (capturedNumber == null || observedNumbers.isNotEmpty)
        ...importedNumbers,
      ...observedNumbers,
    };
    final importedName = importedApps
        .map((app) => tuReaderText(app['officialName']))
        .nonNulls
        .toSet()
        .singleOrNull;
    final importedCity = importedApps
        .map((app) => tuReaderText(app['cityName']))
        .nonNulls
        .toSet()
        .singleOrNull;
    final balanceSnapshot = history.balanceSnapshot;
    final capturedBalance = archiveCardBalanceText(
      saved,
      includeShanghaiOverdraft: includeOverdraft,
      balanceSnapshot: balanceSnapshot,
      capturedText: history.balanceText,
    );
    final importedBalance = capturedBalance == null
        ? tuReaderWalletBalanceFen(history.cardExtensions)
        : null;
    final balance = importedBalance == null
        ? capturedBalance ?? '余额未知'
        : GalleryCurrency.cny.format(importedBalance);
    final octopusInclusive = archivedOctopusInclusiveBalanceMinor(
      saved,
      history.latestCapture?.snapshot ?? balanceSnapshot,
    );
    return _liveCard(
      id: saved.id,
      saved: true,
      name: tuReaderText(saved.customName) ?? importedName ?? saved.displayName,
      cardNumber: capturedNumber ?? importedNumbers.values.firstOrNull,
      evidence: evidence,
      applicationNumbers: Map.unmodifiable({
        for (final protocol in ['TU', 'CU'])
          protocol: ?applicationNumbers[protocol],
        for (final entry in applicationNumbers.entries)
          if (entry.key != 'TU' && entry.key != 'CU') entry.key: entry.value,
      }),
      balance: balance,
      octopusInclusiveBalanceMinor: octopusInclusive,
      currencyCode: importedBalance != null
          ? 'CNY'
          : saved.cardType == CardTypes.octopus ||
                isOctopusArchiveCard(saved) ||
                capturedBalance?.startsWith(r'HK$') == true
          ? 'HKD'
          : saved.currencyCode ??
                history.latestCapture?.snapshot?.context.currencyCode,
      city: saved.cityName ?? importedCity ?? '未知',
      type: cardTypeLabel(saved.cardType),
      valid: expertDate(history.expiryDate),
      readAt: saved.lastReadAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(saved.lastReadAt!),
      count: count,
      applications: {
        if (confirmedApplications == null)
          ..._applicationsForCardType(
            saved.cardType,
            officialName: saved.officialName,
          )
        else
          for (final brand in const ['tu', 'cu', 'lingnan', 'shenzhen'])
            if (confirmedApplications.contains(brand)) brand,
        // Without a downloaded registry the dual card can be archived as
        // generic TU. Only a verified purse establishes the second account.
        if (saved.cardType == CardTypes.octopusTunion ||
            saved.cardType == CardTypes.octopus ||
            octopusInclusive != null)
          'octopus',
        ...tuReaderApplicationBrands(history.cardExtensions),
      }.toList(),
    );
  }

  @override
  final ArchiveHistoryResult history;
  @override
  final String? tuReaderArchiveId;
  final Set<String> importedFingerprints;

  _LiveArchiveCard withHistory(
    ArchiveHistoryResult combined,
    List<GalleryRecord> combinedRecords,
    String sourceArchiveId,
  ) => _LiveArchiveCard(
    saved: saved,
    history: combined,
    card: card,
    records: combinedRecords,
    tuReaderArchiveId: sourceArchiveId,
    importedFingerprints: importedFingerprints,
  );

  // A newer imported or retained capture may share this scan's saved ID.
  // Keep the latest archive header in the wallet and this scan on Home.
  GalleryCard? newerHeader(DateTime readAt) {
    final latest = saved.lastReadAt;
    return latest != null && latest > readAt.millisecondsSinceEpoch
        ? card
        : null;
  }

  @override
  SuicaManualNumber? get suicaManualNumber =>
      SuicaManualNumber.fromJson(history.cardExtensions['suicaManualNumber']);

  @override
  String? get suicaManualNumberEditIssue => _suicaEditingIssue(saved, history);
}

String? _suicaEditingIssue(SavedCard saved, ArchiveHistoryResult history) {
  if (history.cardExtensions.containsKey('suicaManualNumber') &&
      !SuicaManualNumber.isSupportedJson(
        history.cardExtensions['suicaManualNumber'],
      )) {
    return '卡面编号格式暂不支持，原始资料已保留。';
  }
  final fingerprintIdentity = SuicaArchiveIdentity.resolve(
    cardType: saved.cardType,
    fingerprint: saved.cardFingerprint,
  );
  if (history.documentReadIssue != null ||
      fingerprintIdentity.idm == null ||
      SuicaArchiveIdentity.resolve(
        cardType: saved.cardType,
        fingerprint: saved.cardFingerprint,
        snapshots: history.batches
            .map((batch) => batch.decoded.snapshot)
            .nonNulls,
      ).hasConflict) {
    return '无法确认档案身份，暂不能编辑卡面编号。';
  }
  return null;
}

GalleryCard _amusementIcCard({
  required String id,
  required bool saved,
  required AmusementIcArchiveIdentity identity,
  required String? customName,
  required DateTime? readAt,
  String? face,
}) => GalleryCard.live(
  id: id,
  saved: saved,
  name: tuReaderText(customName) ?? identity.displayName,
  amusementIc: identity,
  tail: _tail(identity.accessCode),
  pan: '未提供',
  rawBalance: '——',
  currencyCode: null,
  city: '未知',
  type: cardTypeLabel(CardTypes.amusementIc),
  valid: '未知',
  when: _readTime(readAt),
  count: '——',
  face: face ?? _AicBrand.presetId,
  applications: const [],
);

GalleryCard _liveCard({
  required String id,
  required bool saved,
  required String name,
  AmusementIcArchiveIdentity? amusementIc,
  String? customName,
  required String? cardNumber,
  Map<String, String> applicationNumbers = const {},
  required List<ApplicationEvidence> evidence,
  required String balance,
  int? octopusInclusiveBalanceMinor,
  required String? currencyCode,
  required String city,
  required String type,
  required String valid,
  required DateTime? readAt,
  required int? count,
  required List<String> applications,
  String? face,
}) => amusementIc != null
    ? _amusementIcCard(
        id: id,
        saved: saved,
        identity: amusementIc,
        customName: customName,
        readAt: readAt,
        face: face,
      )
    : GalleryCard.live(
        id: id,
        saved: saved,
        name: name,
        tail: _tail(cardNumber),
        pan: cardNumber ?? '未提供',
        applicationNumbers: applicationNumbers,
        rawBalance: balance,
        octopusInclusiveBalanceMinor: octopusInclusiveBalanceMinor,
        tftBalances:
            (currencyCode == null || currencyCode == 'CNY') &&
                !applications.contains('octopus')
            ? TftBalances.fromApplications(evidence, readAt)
            : null,
        city: city.isEmpty ? '未知' : city,
        type: type,
        valid: valid,
        when: _readTime(readAt),
        count: count == null ? '未加载' : '$count 条',
        face: face ?? _faceFor(type, applications),
        applications: applications,
        currencyCode: currencyCode,
      );

String _tail(String? number) {
  final digits = number?.replaceAll(RegExp(r'[^0-9A-Za-z]'), '') ?? '';
  if (digits.length <= 4) return digits.isEmpty ? '——' : digits;
  return digits.substring(digits.length - 4);
}

String _readTime(DateTime? date) {
  if (date == null) return '日期未记录';
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

String _faceFor(String type, List<String> applications) {
  if (applications.contains('suica')) return 'teal';
  if (applications.contains('octopus')) return 'amber';
  if (applications.contains('cu') && applications.contains('tu')) return 'blue';
  if (applications.contains('cu')) return 'graphite';
  if (type.contains('一卡通')) return 'graphite';
  return 'blue';
}

List<String> _regionalApplications(
  ParsedCard? parsed, {
  required Set<String> confirmedApplications,
}) {
  final local = parsed?.localCard?.info;
  return [
    if (parsed?.parserId == CardParserIds.lingnanTong ||
        parsed?.parserId == CardParserIds.lingnanTunion ||
        local?.isLNT == true ||
        confirmedApplications.contains('lingnan'))
      'lingnan',
    if (parsed?.parserId == CardParserIds.shenzhenTunion ||
        local?.isSZT == true ||
        confirmedApplications.contains('shenzhen'))
      'shenzhen',
  ];
}

Iterable<ApplicationEvidence> _snapshotApplications(
  SnapshotDecodeResult? capture,
) sync* {
  final raw = capture?.snapshot?.extensions['applicationEvidence'];
  if (raw is! List) return;
  for (final item in raw) {
    if (ApplicationEvidence.tryParse(item) case final application?) {
      yield application;
    }
  }
}

Map<String, String> _observedApplicationNumbers(
  Iterable<ApplicationEvidence> evidence,
) {
  final byApp = <String, ApplicationEvidence>{};
  for (final app in evidence) {
    final number = app.cardNumber?.trim();
    if (number == null || number.isEmpty || number == '未知' || number == '未提供') {
      continue;
    }
    byApp.putIfAbsent(app.appId, () => app);
  }
  return Map.unmodifiable({
    if (byApp['tu'] case final app?) 'TU': app.cardNumber!.trim(),
    if (byApp['cu'] case final app?) 'CU': app.cardNumber!.trim(),
    for (final app in byApp.values)
      if (app.appId != 'tu' && app.appId != 'cu')
        app.displayName: app.cardNumber!.trim(),
  });
}

Map<String, String> _importedApplicationNumbers(
  Iterable<Map<String, dynamic>> applications,
) {
  final numbers = <String, Set<String>>{};
  for (final app in applications) {
    final protocol = app['protocol'];
    final number = tuReaderText(app['cardNumber']);
    if (protocol is String && number != null) {
      (numbers[protocol] ??= {}).add(number);
    }
  }
  return {
    for (final protocol in ['TU', 'CU', '岭南通'])
      protocol: ?numbers[protocol]?.singleOrNull,
  };
}

List<String> _applicationsForCardType(
  String cardType, {
  String? officialName,
}) => switch (cardType) {
  CardTypes.suica => const ['suica'],
  CardTypes.octopus || CardTypes.octopusTunion => const ['octopus'],
  CardTypes.amusementIc => const [],
  CardTypes.cityUnion => const ['cu'],
  CardTypes.shanghaiTransitUnion ||
  CardTypes.harbinTransitUnion => const ['tu', 'cu'],
  CardTypes.lingnanTong => const ['lingnan'],
  CardTypes.lingnanTunion => const ['tu', 'lingnan'],
  CardTypes.shenzhenTunion => const ['tu', 'shenzhen'],
  CardTypes.chinaTunion => const ['tu'],
  CardTypes.localCard when officialName?.contains('深圳通') == true => const [
    'shenzhen',
  ],
  CardTypes.localCard when officialName?.contains('岭南通') == true => const [
    'lingnan',
  ],
  _ => const [],
};

ArchiveHistoryResult? _currentApplicationHistory(
  List<ApplicationEvidence> applications,
  DateTime readAt,
) {
  if (!applications.any((a) => a.payload != null && a.recordCount > 0)) {
    return null;
  }
  final snapshot = CardSessionSnapshot(
    extensions: {
      'applicationEvidence': [
        for (final application in applications) application.toJson(),
      ],
    },
  );
  return _historyFromSnapshot(snapshot.encode(), id: 'current', readAt: readAt);
}

ArchiveHistoryResult? _historyFromSnapshot(
  String json, {
  required String id,
  required DateTime readAt,
}) {
  final decoded = CardSessionSnapshot.decodeResult(json);
  final snapshot = decoded.snapshot;
  if (snapshot == null) return null;
  final batch = ArchiveBatchEvidence(
    id: id,
    readAt: readAt.millisecondsSinceEpoch,
    storedParseVersion: snapshot.parseVersion,
    origin: 'live_gallery',
    timeSource: 'captured',
    decoded: decoded,
    issues: decoded.issues,
  );
  return ArchiveHistoryResult(
    card: null,
    batches: [batch],
    records: ArchiveHistory.projectRecords([batch]),
    localCardRecords: ArchiveHistory.projectLocalCardRecords([batch]),
    latestCapture: decoded,
  );
}

ArchiveHistoryResult _includeTuReaderHistory(
  ArchiveHistoryResult? native,
  ArchiveHistoryResult imported,
) {
  if (native == null) return imported;
  final shared = identical(native.importedRecords, imported.importedRecords);
  final offset = imported.fieldOffset;
  return ArchiveHistoryResult(
    card: native.card ?? imported.card,
    batches: native.batches,
    records: native.records,
    localCardRecords: native.localCardRecords,
    linkedFieldOffset:
        native.fieldOffset ??
        (offset == null || shared
            ? offset
            : native.importedRecords.length + offset),
    importedRecords: [
      ...native.importedRecords,
      if (!shared) ...imported.importedRecords,
    ],
    cardExtensions: {...imported.cardExtensions, ...native.cardExtensions},
    latestCapture: native.latestCapture,
    balanceObservedAt: native.balanceObservedAt,
    documentReadIssue: native.documentReadIssue,
  );
}

final _tripClockPattern = RegExp(r'\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?');

String _tripSortKey(GalleryRecord record) {
  final time = _tripClockPattern.stringMatch(record['time'] as String? ?? '');
  return '${record['isoDate'] ?? ''} ${time ?? ''}';
}

List<GalleryRecord> _galleryRecords(
  ArchiveHistoryResult history,
  bool includeOverdraft, {
  _AnnualLedgerCapture? annual,
  ArchiveBatchRecords? batchRecords,
  Map<List<ArchiveHistoryRecord>, ArchiveBatchJourneys>? prepared,
}) {
  final records = <GalleryRecord>[];
  final cardType = history.card?.cardType;
  final observations =
      <TripCardPresentation<ArchiveRecordKind>, ArchiveJourneyObservation>{};
  final benefits = ArchiveBenefits(history.batches);
  final tu = presentArchiveJourneys(
    history.records,
    batches: history.batches,
    batchRecords: batchRecords,
    prepared: prepared,
    includeShanghaiOverdraft: includeOverdraft,
    cardType: cardType,
    observations: observations,
  );
  final fares = tu.independentFares(history.records);
  for (final journey in tu.journeys) {
    final first = journey.events.first.payload;
    final infos = [for (final event in journey.events) event.payload.info];
    final repeated = tu.repeatedTransactionSources(journey);
    final adjustedRide = tu.adjustedRideSources(journey);
    final row = <String, dynamic>{
      ..._recordFromPresentation(
        first,
        infos: infos,
        journey: journey,
        citySystem: 'tu',
        includeWalletKeys: history.importedRecords.isNotEmpty,
      ),
      if (repeated.isNotEmpty) 'repeatedTransactionSources': repeated,
      if (adjustedRide.isNotEmpty) 'adjustedRideSources': adjustedRide,
      'independentTuFares': fares[journey] ?? const <ArchiveJourneyFare>[],
    };
    records.add(row);
    // A second capture of the same journey is evidence, not a second fare.
    benefits.tunion(row, journey, observations);
    annual?.tunion(row, journey, observations);
  }
  final suica = projectSuicaArchive(history);
  if (suica.issues.isNotEmpty) annual?.partial = true;
  final suicaRecords = <GalleryRecord>[];
  for (final record in suica.records) {
    final fields = record.presentation.entry.info.fields;
    final note = fields.where((field) => field.$1 == '余额差说明').firstOrNull;
    final row = <String, dynamic>{
      ..._recordFromPresentation(
        record.presentation.entry,
        infos: [
          for (final event in record.presentation.journey.events)
            event.payload.info,
        ],
        journey: record.presentation.journey,
      ),
      'amountLabel': '余额差',
      'balanceChangeNote': ?note?.$2,
    };
    suicaRecords.add(row);
    annual?.suica(row, record);
  }
  final cu = projectCuArchive(history);
  if (cu.issues.isNotEmpty) annual?.partial = true;
  final cuPartition = partitionShanghaiArchiveMirroredRecords(
    history: history,
    cityUnion: cu,
  );
  final independent = cuPartition.independent;
  late final repeatedCu = cu.repeatedDebits(
    history.batches,
    mirrored: cuPartition.mirrored.toSet(),
  );
  final cnyCu = cu.transactionsInCnyFen(history.batches);
  final cuEntries = describeCuTrips(independent, amountsInFen: cnyCu);
  // Keep every captured location on its ticket. Only the observations
  // retained for spending can also witness a TU-Reader wallet debit.
  final repeatedInfos = <TripEntryInfo>{
    if (history.importedRecords.isNotEmpty && repeatedCu.isNotEmpty)
      for (final (index, view) in independent.indexed)
        if (repeatedCu.contains(view)) cuEntries[index].info,
  };
  final cuJourneys = projectJourneys(
    cuEntries.map((entry) => entry.journeyEvent!.withPayload(entry)),
  );
  final cuSources = Map.fromIterables(cuEntries, independent);
  late final isRemoteCu = cu.remoteUseCheck(history.batches);
  for (final journey in cuJourneys) {
    final entry = journey.events.first.payload;
    final row = _recordFromPresentation(
      entry,
      infos: [for (final event in journey.events) event.payload.info],
      journey: journey.state == JourneyState.completed ? journey : null,
      event: entry.journeyEvent,
      citySystem: 'cu',
      includeWalletKeys: history.importedRecords.isNotEmpty,
      repeatedWalletInfos: repeatedInfos,
    );
    row['foreign'] = journey.events.every((event) {
      final source = cuSources[event.payload]!;
      return !event.payload.info.isRecharge &&
          source.qingdaoMetro == null &&
          isRemoteCu(source);
    });
    records.add(row);
    // Location variants are deduplicated for spending only. Each capture
    // still has its own auxiliary files and adjacent rides.
    benefits.cityUnion(row, journey, cu, cuSources, cnyCu);
    if (!journey.events.any(
      (event) => repeatedCu.contains(cuSources[event.payload]),
    )) {
      annual?.cityUnion(row, journey, cu, cuSources);
    }
  }
  for (final local in history.localCardRecords) {
    final profile = localTripProfileOf(local.fields, cardType: local.cardType);
    final trip = restoreLocalTripRecord(local.fields, profile: profile);
    if (trip == null) continue;
    final entry = describeLocalTrip(
      trip,
      currencySymbol: '¥',
      profile: profile,
    );
    final tft = profile == LocalTripProfile.tft;
    final row = <String, dynamic>{
      ..._recordFromPresentation(
        entry,
        infos: [entry.info],
        // TFT supplies one terminal with no entry/exit role. Its display
        // clock carries the Chengdu civil date for grouping at midnight.
        event: tft || profile == LocalTripProfile.macau
            ? null
            : entry.journeyEvent,
      ),
      if (tft && entry.mode != TripModeFilter.other) ...{
        'mode': entry.info.category,
        'entryLine': '', // The terminal identifies the mode, not a route.
      },
      if (tft && trip.terminalCarrier != null && trip.cityCode == 6100)
        'city': '成都',
      if (trip.tripDelta case final int count) ...{
        'amount': localTripCountText(count),
        if (profile == LocalTripProfile.cika) ...{
          'title': localTripKindLabel(trip, profile: profile),
          'sub': '${entry.info.sourceLabel} · 序号 ${trip.recordNumber}',
        },
      },
    };
    records.add(row);
    benefits.local(row, local, trip, profile, entry.info);
    if (annual != null &&
        !entry.info.isRecharge &&
        entry.mode != TripModeFilter.other) {
      // The presenter excludes unknown and inferred clocks, including
      // instants outside DateTime after the Chengdu offset is applied.
      final clock = entry.journeyEvent?.endpoint.time;
      annual.local(
        row,
        local,
        mode: entry.mode,
        // A signed display delta alone cannot validate an unknown wallet
        // operation. TFT has independent terminal and count-purse evidence.
        provenDebit:
            (trip.tripDelta ?? 0) < 0 ||
            (entry.info.isConsume &&
                (tft ||
                    hasLocalWalletAmount(
                      trip,
                      profile,
                      local.walletCurrencyCode,
                    ))),
        clock: tft && clock != null && clock.isUtc
            ? clock.add(const Duration(hours: 8))
            : clock,
        precision: profile == LocalTripProfile.wuhan
            ? AnnualFootprintTimePrecision.minute
            : AnnualFootprintTimePrecision.second,
        cityCode: tft && trip.cityCode == 6100 ? '6100' : null,
      );
    }
  }
  benefits.apply();
  if (history.importedRecords.isNotEmpty) {
    _appendImportedRecords(
      records,
      suicaRecords,
      history,
      mirroredCu: cuPartition.mirrored.where(
        (view) => cnyCu.contains(view) && !repeatedCu.contains(view),
      ),
      annual: annual,
    );
  }

  // Extract each clock once. Equal or absent clocks keep the existing
  // order from the card history, including at a Suica day boundary.
  if (records.length > 1) {
    final timed = [
      for (final record in records) (record, _tripSortKey(record)),
    ];
    mergeSort(timed, compare: (a, b) => b.$2.compareTo(a.$2));
    for (final (index, item) in timed.indexed) {
      records[index] = item.$1;
    }
  }
  if (suicaRecords.isNotEmpty) {
    // 090F blocks are newest first even when only some have a minute clock.
    // Across wallets the civil day is their shared ordering precision.
    records.addAll(suicaRecords);
    mergeSort(
      records,
      compare: (a, b) {
        final first = a['isoDate'] as String? ?? '';
        final second = b['isoDate'] as String? ?? '';
        return second.compareTo(first);
      },
    );
  }
  return List.unmodifiable(records);
}

GalleryRecord _fieldJsonGalleryRecord(Map<String, dynamic> fields) {
  String? text(String key) {
    final value = fields[key];
    return value is String && value.trim().isNotEmpty ? value : null;
  }

  final clock = galleryFieldRecordTime(fields);
  final datePrefix = RegExp(r'^(\d{4}-\d\d-\d\d)(?:[ T]|$)')
      .firstMatch(clock ?? '')
      ?.group(1);
  final day = galleryRecordedDate({'isoDate': datePrefix});
  final time = datePrefix == null
      ? clock
      : day == null
      ? null
      : clock!.substring(10).replaceFirst(RegExp(r'^[ T]'), '');
  final source = text('source');
  final amount = text('amount');
  final currency = text('currency');
  final count = amount == null && currency == null && text('amount_unit') == '次'
      ? int.tryParse(text('amount_raw') ?? '', radix: 10)
      : null;
  final entry = [?text('entry_line'), ?text('entry_station')].join(' · ');
  final exit = [?text('exit_line'), ?text('exit_station')].join(' · ');
  final location = [
    if (entry.isNotEmpty) '进入 $entry',
    if (exit.isNotEmpty) '离开 $exit',
    ?text('line'),
    ?text('station'),
  ].join(' · ');
  return {
    'kind': text('record_type') == '充值' ? 'recharge' : 'other',
    'title': text('record_type') ?? '导入记录',
    'sub': location.isNotEmpty ? location : source ?? '',
    'amount': count != null
        ? localTripCountText(count)
        : amount != null && currency != null && !amount.contains(currency)
        ? '$amount $currency'
        : amount ?? '未知',
    if (day != null) 'isoDate': datePrefix,
    'date': day == null ? '日期未记录' : _dateLabel(day),
    'time': time == null || time.isEmpty ? '未记录' : time,
    'source': source ?? '字段 JSON 导入',
    'fieldJson': fields,
  };
}

const _tuWalletAid = 'A000000632010105';
const _cuWalletAid = 'A00000000386980701';

void _appendImportedRecords(
  List<GalleryRecord> records,
  List<GalleryRecord> suicaRecords,
  ArchiveHistoryResult history, {
  required Iterable<CuTransactionView> mirroredCu,
  _AnnualLedgerCapture? annual,
}) {
  // A hidden CU debit still owns its wallet key. Use its own day even
  // when the visible TU ticket crosses midnight. Multiple mirrors of the
  // same bytes cannot establish a unique slot for an imported record.
  final mirrorDays = <TuReaderWalletKey, String?>{};
  for (final view in mirroredCu) {
    if (view.record.sfi != 0x18 || (view.interpretedAmountFen ?? 0) >= 0) {
      continue;
    }
    final raw = tuReaderHex(view.record.rawHex);
    if (raw == null) continue;
    mirrorDays.update(
      (_tuWalletAid, 0x18, raw),
      (_) => null,
      ifAbsent: () => view.recordedDay,
    );
  }
  final native = <(TuReaderWalletKey, String?, int)>[];
  for (final (index, row) in records.indexed) {
    final keys = row['walletRecordKeys'] as Set<(TuReaderWalletKey, String?)>?;
    if (keys == null) continue;
    for (final (key, day) in keys) {
      native.add((key, day, index));
      if (mirrorDays.containsKey(key)) {
        native.add(((_cuWalletAid, 0x18, key.$3), mirrorDays[key], index));
      }
    }
  }
  final matches = pairTuReaderWalletRows(native, history.importedRecords);
  final nativeKeys = annual == null
      ? const <TuReaderWalletKey>{}
      : {for (final (key, _, _) in native) key};
  for (final (sourceIndex, imported) in history.importedRecords.indexed) {
    if (tuReaderOriginals(imported).isEmpty) {
      if (history.isFieldRecord(sourceIndex)) {
        // The field exporter preserves the observed order within each day.
        // A shopping timestamp cannot outrank a later day-only 090F block.
        final target = imported['source'] == suicaHistorySourceLabel
            ? suicaRecords
            : records;
        target.add(_fieldJsonGalleryRecord(imported));
      }
      continue;
    }
    final row = _tuReaderGalleryRecord(imported);
    final index = matches[sourceIndex];
    if (index == null) {
      records.add(row);
      annual?.imported(row, imported, sourceIndex, nativeKeys);
      continue;
    }
    final retained = records[index];
    records[index] = {
      ...retained,
      'sources': {
        ...(retained['sources'] as List<String>),
        tuReaderLabel,
      }.toList(),
      'mergedTuReaderIndexes': [
        ...?(retained['mergedTuReaderIndexes'] as List<int>?),
        sourceIndex,
      ],
      'tuReaderDetails': [
        ...?(retained['tuReaderDetails'] as List<(String, String)>?),
        ...(row['tuReaderDetails'] as List<(String, String)>),
      ],
      'tuReaderRaw': [
        retained['tuReaderRaw'],
        row['tuReaderRaw'],
      ].whereType<String>().toSet().join('\n'),
    };
    annual?.replaceRecord(retained, records[index]);
  }
}

// A completed ticket is filed under its arrival day. Its wallet entries
// retain their own civil days, including a fare adjustment before midnight.
String? _tuWalletDay(DateTime? time, String dateText) {
  if (time != null) return _tripIsoDay(time);
  return galleryRecordedDate({'isoDate': dateText}) == null ? null : dateText;
}

TuReaderWalletKey? _walletRecordKey(TripEntryInfo info, String? system) {
  final raw = tuReaderHex(info.rawHex);
  if (raw == null) return null;
  if (system == 'tu') {
    final sfi = switch (info.sourceLabel) {
      '0x18 交易明细' when raw.length == 46 => 0x18,
      '0x1E 过程记录' when raw.length == 96 => 0x1e,
      _ => null,
    };
    return sfi == null ? null : (_tuWalletAid, sfi, raw);
  }
  if (system == 'cu' && raw.length == 46) {
    final label = RegExp(r'^CU 0x([0-9A-F]{2})(?: #\d+)?$')
        .firstMatch(info.sourceLabel);
    if (label != null) {
      return (_cuWalletAid, int.parse(label[1]!, radix: 16), raw);
    }
  }
  return null;
}

GalleryRecord _tuReaderGalleryRecord(Map<String, dynamic> row) {
  // Full backups retain scalar source fields, including older non-text values.
  // Bad display metadata must not prevent the other rows from being shown.
  final time = galleryFieldRecordTime(row);
  final prefix = tuReaderDay(time);
  final day = galleryRecordedDate({'isoDate': prefix}) == null ? null : prefix;
  final type = tuReaderText(row['record_type']);
  final location = [
    tuReaderText(row['line']),
    tuReaderText(row['station']),
  ].nonNulls.join(' · ');
  final sources = tuReaderOriginals(row);
  // 1E can repeat a fare reported by the wallet, or survive on its own.
  // Preserve both originals without implying a second wallet debit.
  final fen = row['tu_reader_amount_fen'];
  final processFare =
      row['tu_reader_wallet_transaction'] != true &&
      row['tu_reader_recharge'] != true &&
      fen is int &&
      fen < 0 &&
      sources.isNotEmpty &&
      sources.every(
        (source) =>
            tuReaderSfi(source['sfi']) == 0x1e &&
            tuReaderProtocolForAid(tuReaderHex(source['selectedAid'])) == 'TU',
      );
  final raw = sources
      .map((source) => source['hex'])
      .whereType<String>()
      .toSet()
      .join('\n');
  final fields = <(String, String)>[
    if (processFare) ('统计口径', '过程金额不另计入消费'),
    ('地点匹配', tuReaderStatusLabel(row['tu_reader_status'])),
    if (tuReaderText(row['time_basis']) case final basis?) ('时间依据', basis),
    for (final (label, key) in [
      ('TA 城市', 'tu_reader_match_city'),
      ('TA 线路', 'tu_reader_match_line'),
      ('TA 站点', 'tu_reader_match_station'),
      ('TA 规则', 'tu_reader_rule'),
      ('参考库版本', 'tu_reader_reference'),
      ('参考库 SHA256', 'tu_reader_reference_hash'),
      ('地点候选', 'tu_reader_candidates'),
    ])
      if (tuReaderText(row[key]) case final text?) (label, text),
    for (final source in sources)
      (
        '行旅录原值',
        [
          if (source['selectedAid'] case final String aid) 'AID $aid',
          if (source['sfi'] case final String sfi) 'SFI $sfi',
          if ((source['data'] as Map)['resolved_date'] case final String date)
            '归档日期 $date',
        ].join(' · '),
      ),
  ];
  return {
    'kind': type == '充值' ? 'recharge' : 'other',
    'title': processFare
        ? (type == null || type == '过程记录' ? '过程记录' : '$type · 过程记录')
        : type ?? '交易记录',
    'sub': location.isEmpty
        ? tuReaderStatusLabel(row['tu_reader_status'])
        : location,
    'mode': type ?? '其他',
    'date': day ?? '未知日期',
    'isoDate': day,
    'time': day == null || time == null || time.length < 16
        ? '未记录'
        : time.substring(11),
    'amount': tuReaderText(row['amount']) ?? '未知',
    if (processFare) 'amountLabel': '过程金额',
    'balanceAfter': tuReaderText(row['balance']),
    'city': tuReaderText(row['city']),
    'source': tuReaderLabel,
    'sources': [tuReaderLabel],
    if (tuReaderText(row['terminal']) case final terminal?)
      'terminalNumbers': <_GalleryTripTerminal>[
        (tuReaderLabel, null, terminal),
      ],
    'tuReaderDetails': fields,
    if (raw.isNotEmpty) 'tuReaderRaw': raw,
  };
}

/// Keep the original journey grouping. More specific, consistent witnesses
/// refine the icon only; contradictory endpoints cannot name the whole ride.
SceneResult? _displayScene(
  Iterable<TripEntryInfo> infos, {
  required bool completed,
}) {
  SceneResult? basic;
  SceneResult? specific;
  for (final info in infos) {
    final result = info.sceneResult;
    if (result == null || result.scene == TransactionScene.unknown) continue;
    if (completed && result.scene == TransactionScene.fareAdjustment) continue;
    if (result.scene == TransactionScene.bus ||
        result.scene == TransactionScene.metro) {
      basic ??= result;
    } else {
      if (specific != null && specific.scene != result.scene) return null;
      specific ??= result;
    }
  }
  return specific ?? basic;
}

GalleryRecord _recordFromPresentation<T extends Enum>(
  TripCardPresentation<T> entry, {
  required List<TripEntryInfo> infos,
  JourneyPresentation<TripCardPresentation<T>>? journey,
  JourneyEvent<TripEntryInfo>? event,
  String? citySystem,
  bool includeWalletKeys = false,
  Set<TripEntryInfo> repeatedWalletInfos = const {},
}) {
  final info = entry.info;
  final storedEvents = journey?.events ?? const [];
  final events = _displayedTripEvents(storedEvents, entry.mode);
  final visibleInfos = journey == null
      ? infos
      : [for (final item in events) item.payload.info];
  final facility =
      info.facility ??
      visibleInfos.map((item) => item.facility).nonNulls.firstOrNull;
  final start =
      journey?.start ?? (event == null ? null : _singleEndpoint(event));
  final end = journey?.end;
  // A standalone observation may identify the stop without establishing a direction.
  final observed = start == null && end == null
      ? events.firstOrNull?.endpoint
      : null;
  final sourceLabels = <String>{
    if (journey == null || events.isEmpty) info.sourceLabel,
    for (final item in events) item.payload.info.sourceLabel,
    if (journey == null)
      for (final item in visibleInfos) item.sourceLabel,
  };
  // A standalone operation has an event clock even without ride endpoints.
  final clock = _clockFor(
    start: start ?? observed,
    end: end,
    info: info,
    dateText: entry.dateText,
    allowTextFallback: entry.source is! ArchiveRecordKind,
  );
  final kind = info.isRecharge
      ? 'recharge'
      : switch (entry.mode) {
          TripModeFilter.rail => 'rail',
          TripModeFilter.bus => 'bus',
          TripModeFilter.other => 'other',
        };
  final ride = kind == 'rail' || kind == 'bus';
  final completed = journey?.state == JourneyState.completed;
  final scene = facility == null
      ? _displayScene(visibleInfos, completed: completed)
      : null;
  // A completed ticket shows the exit clock, not the boarding period.
  final period = completed && citySystem != null
      ? transactionTimePeriod(end?.time)
      : info.timePeriod;
  final startDay = completed && start?.time != null
      ? _tripIsoDay(start!.time!)
      : null;
  final endDay = end?.time == null ? null : clock.isoDate;
  final adjustment =
      journey?.startsWithFareAdjustment == true ||
      (!completed &&
          (events.firstOrNull?.role ?? event?.role) ==
              JourneyEventRole.fareAdjustment);
  final entryOnly =
      ride &&
      (journey == null
          ? event?.role == JourneyEventRole.entry
          : journey.state == JourneyState.inProgress);
  final line = start?.line ?? observed?.line ?? info.line ?? end?.line;
  // A completed journey uses the charged exit. Prefer the actual station
  // map over the issuing city. A missing city is common on older cards.
  bool businessSeat() {
    if (kind != 'rail' || entryOnly || (!completed && adjustment)) return false;
    final seat = journey == null ? event?.seatLabel : journey.seatLabel;
    if (seat != daxingBusinessSeat) return false;
    final charged = storedEvents
        .where(
          (item) =>
              item.seatLabel == seat && item.role != JourneyEventRole.entry,
        )
        .lastOrNull;
    final code = mappedJourneyCityCode(
      charged?.displayCityCode ?? event?.displayCityCode,
    );
    final city = journeyCityLabel(
      journeyText(charged?.displayCityLabel ?? event?.displayCityLabel),
    );
    if (code != null) return code == '1000';
    return city == null || city == '北京';
  }

  final title = switch (kind) {
    'recharge' => '充值',
    'bus' when facility != null => facility.nameLabel,
    'rail' when line != null && line.trim().isNotEmpty => '地铁 ${line.trim()}',
    'bus' when line != null && line.trim().isNotEmpty => '公交 ${line.trim()}',
    'rail' when completed => '地铁',
    _ => info.title,
  };
  final entryStation = start?.station;
  final exitStation = end?.station;
  final sub = completed || (entryStation != null && exitStation != null)
      ? '${entryStation ?? '站点未记录'} → ${exitStation ?? '站点未记录'}'
      : observed?.station ??
            entryStation ??
            exitStation ??
            info.subText ??
            title;
  // The first event of a completed ride is the entry or fare adjustment.
  // Its amount cannot fill in a missing exit fare.
  final amount =
      journey?.amountText ?? (completed ? null : info.amountText) ?? '—';
  final balanceAfter = journey?.balanceAfterText ?? event?.balanceAfterText;
  final city =
      journey?.cityLabel ??
      info.remoteCityText ??
      events
          .map((item) => item.payload.journeyEvent?.cityLabel)
          .nonNulls
          .firstOrNull ??
      event?.cityLabel ??
      '';
  final oneWay = start == null || end == null;
  final firstEndpoint = start ?? end ?? observed;
  final entryLineEndpoint = kind == 'rail' || _isBrtLine(firstEndpoint?.line)
      ? firstEndpoint
      : start;
  JourneyEvent<Object?>? sideEvidence(JourneyEndpoint? endpoint) =>
      journey == null
      ? event
      : events.where((side) => identical(side.endpoint, endpoint)).firstOrNull;

  JourneyRailVisualEndpoint? railVisualFor(JourneyEndpoint? endpoint) {
    if (endpoint == null) return null;
    if (journey == null) return endpoint.railVisual;
    final selected = storedEvents
        .where((side) => identical(side.endpoint, endpoint))
        .firstOrNull;
    final role =
        selected?.role ??
        (identical(endpoint, start)
            ? adjustment
                  ? JourneyEventRole.fareAdjustment
                  : JourneyEventRole.entry
            : identical(endpoint, end)
            ? JourneyEventRole.exit
            : null);
    if (role == null) return null;
    // Archive projections can retain multiple confirmed witnesses for the
    // same physical side. A conflicting raw key vetoes that side; a display
    // name, POS-only wallet annotation, or the opposite end cannot fill it.
    return journey.railVisualForRole(role);
  }

  String acceptingCities() {
    final from = sideEvidence(start)?.displayCityLabel;
    final to = sideEvidence(end)?.displayCityLabel;
    if (from == null && to == null) return '跨城';
    return '${from ?? '未记录'} → ${to ?? '未记录'}';
  }

  Map<String, String>? lineCity(JourneyEndpoint? endpoint) {
    if (citySystem == null || endpoint?.line == null) return null;
    final evidence = sideEvidence(endpoint);
    final code = evidence?.displayCityCode;
    final name = evidence?.displayCityLabel;
    if (code == null && name == null) return null;
    return {'system': citySystem, 'code': ?code, 'name': ?name};
  }

  final terminals = <_GalleryTripTerminal>{
    if (events.isEmpty)
      ?_capturedTripTerminal(info, event?.role, entry.mode)
    else
      for (final item in events)
        if (item.payload.info.sourceLabel != '0x1A 轨道记录')
          ?_capturedTripTerminal(item.payload.info, item.role, item.mode),
  };
  final processEvidence = <_GalleryTripProcessSide>[
    if (events.isEmpty)
      ?_capturedProcessSide(info, event?.role, event?.mode ?? entry.mode)
    else
      for (final item in events)
        ?_capturedProcessSide(item.payload.info, item.role, item.mode),
  ];
  final applicationEvidence = _capturedRailApplicationEvidence(
    events: [
      if (events.isEmpty && event != null)
        (
          info: event.payload,
          role: event.role,
          station: event.endpoint.station,
          line: event.endpoint.line,
        )
      else
        for (final item in events)
          (
            info: item.payload.info,
            role: item.role,
            station: item.endpoint.station,
            line: item.endpoint.line,
          ),
    ],
  );

  return <String, dynamic>{
    'kind': kind,
    'facility': ?facility,
    'scene': ?scene?.scene.name,
    'sceneEvidence': ?scene?.evidence,
    'timePeriod': ?period,
    if (businessSeat()) 'seatLabel': daxingBusinessSeat,
    'date': clock.date,
    'isoDate': ?clock.isoDate,
    if (startDay != null && endDay != null && startDay != endDay)
      'dateRange': '$startDay 至 $endDay',
    'time': clock.exitTime ?? clock.entryTime ?? info.timeText ?? '未记录',
    if (ride) ...{
      'entryTime': ?clock.entryTime,
      'exitTime': ?clock.exitTime,
      'entryStation': ?entryStation,
      'exitStation': ?exitStation,
      if (completed || entryLineEndpoint?.line != null)
        'entryLine': entryLineEndpoint?.line ?? '',
      if (completed || end?.line != null) 'exitLine': end?.line ?? '',
      if (kind == 'rail' || _isBrtLine(entryLineEndpoint?.line))
        'entryLineCity': lineCity(entryLineEndpoint),
      if (kind == 'rail' || _isBrtLine(end?.line))
        'exitLineCity': lineCity(end),
      if (kind == 'rail')
        'railVisualEndpoints': List<JourneyRailVisualEndpoint>.unmodifiable([
          ?railVisualFor(firstEndpoint),
          if (!oneWay) ?railVisualFor(end),
        ]),
      'oneWay': oneWay,
      'transferKnown': true,
    },
    'title': title,
    'sub': sub,
    if (adjustment) ...{
      'fareAdjustment': true,
      'amountLabel': completed ? '出站金额' : '补票金额',
      if (completed) 'fareAdjustmentAmount': journey?.fareAdjustmentAmountText,
    },
    if (entryOnly)
      'entryOnly': true
    else ...{
      'amount': amount,
      'balanceAfter': ?balanceAfter,
    },
    'source': _orderedTripSources(sourceLabels).first,
    'sources': _orderedTripSources(sourceLabels),
    'mode': switch (kind) {
      'rail' => '城市轨道交通',
      'bus' => '公共汽电车',
      'recharge' => '充值',
      _ => '其他',
    },
    if (journey?.isCrossCity == true) ...{
      'isCrossCity': true,
      'acceptingCities': acceptingCities(),
    } else if (city.isNotEmpty)
      'city': city,
    'foreign': info.remoteCityText != null,
    'rawHex': info.rawHex,
    if (includeWalletKeys && citySystem == 'tu')
      'walletRecordKeys': {
        for (final item in storedEvents)
          if (_walletRecordKey(item.payload.info, citySystem) case final key?)
            (key, _tuWalletDay(item.endpoint.time, item.payload.dateText)),
      }
    else if (includeWalletKeys && citySystem == 'cu')
      'walletRecordKeys': {
        for (final item in infos)
          if (!repeatedWalletInfos.contains(item))
            if (_walletRecordKey(item, citySystem) case final key?)
              (key, clock.isoDate),
      },
    if (terminals.isNotEmpty)
      'terminalNumbers': List<_GalleryTripTerminal>.unmodifiable(terminals),
    if (processEvidence.isNotEmpty)
      'processEvidence': List<_GalleryTripProcessSide>.unmodifiable(
        processEvidence,
      ),
    if (applicationEvidence.isNotEmpty)
      'applicationEvidence': List<(String, String)>.unmodifiable(
        applicationEvidence,
      ),
    'infoFields': [
      for (final field in info.fields) [field.$1, field.$2],
    ],
    'events': [
      for (final item in visibleInfos)
        {
          'title': item.title,
          'source': item.sourceLabel,
          'time': item.timeText,
          'amount': item.amountText,
          'fields': [
            for (final field in item.fields) [field.$1, field.$2],
          ],
        },
    ],
  };
}

/// City-rail cards keep 1E and hide 1A when that ride already has a process
/// side. Accounting still uses the full journey events.
List<JourneyEvent<TripCardPresentation<T>>> _displayedTripEvents<
  T extends Enum
>(List<JourneyEvent<TripCardPresentation<T>>> events, TripModeFilter mode) {
  if (mode != TripModeFilter.rail) return events;
  if (!events.any((event) => event.payload.info.sourceLabel == '0x1E 过程记录')) {
    return events;
  }
  if (events.any(
    (event) => event.railAppTypeCode == 0x0A || event.railAppTypeCode == 0x0E,
  )) {
    return events;
  }
  return [
    for (final event in events)
      if (event.payload.info.sourceLabel != '0x1A 轨道记录') event,
  ];
}

typedef _GalleryTripTerminal = (
  String source,
  String? operation,
  String number,
);

typedef _GalleryTripProcessSide = (
  String source,
  String? operation,
  String type,
  String? line,
  String? station,
);

String? _tripInfoField(TripEntryInfo info, String label) {
  for (final (name, value) in info.fields) {
    if (name == label && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}

String? _tripSideOperation(JourneyEventRole? role, TripModeFilter mode) =>
    switch (role) {
      JourneyEventRole.entry => mode == TripModeFilter.bus ? '上车' : '进站',
      JourneyEventRole.exit => mode == TripModeFilter.bus ? '下车' : '出站',
      JourneyEventRole.fareAdjustment => '补票',
      _ => null,
    };

typedef _GalleryRailSideView = ({
  TripEntryInfo info,
  JourneyEventRole? role,
  String? station,
  String? line,
});

_GalleryTripProcessSide? _capturedProcessSide(
  TripEntryInfo info,
  JourneyEventRole? role,
  TripModeFilter mode,
) {
  if (info.sourceLabel != '0x1E 过程记录') return null;
  final raw = _tripInfoField(info, '线路站点字段（原始）');
  // Follow TUnionTripRecord's fixed-width fields without resolving names or
  // converting to integers, which would discard leading zeroes.
  final complete = raw != null && raw.length >= 12;
  return (
    info.sourceLabel,
    _tripSideOperation(role, mode),
    _tripInfoField(info, '过程类型') ?? info.title.split(' · ').first,
    complete ? raw.substring(0, 4) : null,
    complete ? raw.substring(4, 8) : null,
  );
}

List<(String, String)> _capturedRailApplicationEvidence({
  required List<_GalleryRailSideView> events,
}) {
  final rails = [
    for (final item in events)
      if (item.info.sourceLabel == '0x1A 轨道记录') item,
  ];
  if (rails.isEmpty) return const [];

  // Prefer a side's own records. An opposite-side record may repeat its
  // explicit 0x1A fields, but its inferred endpoint belongs to the other side.
  String? pick(
    JourneyEventRole role,
    List<String> labels, {
    bool line = false,
  }) {
    for (final sameSide in const [true, false]) {
      for (final item in rails) {
        if ((item.role == role) != sameSide) continue;
        for (final label in labels) {
          final value = _tripInfoField(item.info, label);
          if (value != null) return value;
        }
        if (sameSide) {
          final fallback = (line ? item.line : item.station)?.trim();
          if (fallback != null && fallback.isNotEmpty) return fallback;
        }
      }
    }
    return null;
  }

  const entry = JourneyEventRole.entry;
  const exit = JourneyEventRole.exit;
  return [
    if (pick(entry, const ['进入站点', '进闸站点（原始）']) case final value?)
      ('进闸站点', value),
    if (pick(exit, const ['离开站点', '出闸站点（原始）']) case final value?)
      ('出闸站点', value),
    if (pick(entry, const ['进入线路（原始）'], line: true) case final value?)
      ('入站线路号', value),
    if (pick(exit, const ['离开线路（原始）'], line: true) case final value?)
      ('出站线路号', value),
  ];
}

_GalleryTripTerminal? _capturedTripTerminal(
  TripEntryInfo info,
  JourneyEventRole? role,
  TripModeFilter mode,
) {
  final sideField = switch (role) {
    JourneyEventRole.entry => '进入终端',
    JourneyEventRole.exit => '离开终端',
    _ => null,
  };
  for (final (label, value) in info.fields) {
    // TU 0x18/0x1E name the terminal directly, while 0x1A carries both
    // sides in each payload. CU and local wallets already expose the raw field.
    if (label != '终端编号' &&
        label != '终端原始编码' &&
        label != '终端 HEX' &&
        label != sideField) {
      continue;
    }
    if (!_isRecordedTripTerminal(value)) continue;
    return (info.sourceLabel, _tripSideOperation(role, mode), value);
  }
  return null;
}

bool _isRecordedTripTerminal(String value) {
  final checked = value.trim();
  return checked.isNotEmpty &&
      !const {'未知', '未记录', '—'}.contains(checked) &&
      !RegExp(r'^(?:0+|[Ff]+)$').hasMatch(checked);
}

List<String> _orderedTripSources(Iterable<String> labels) {
  int rank(String label) {
    if (label.startsWith('0x18')) return 0;
    if (label.startsWith('0x1E')) return 1;
    if (label.startsWith('0x1A')) return 2;
    return 3;
  }

  final ordered = labels.toList();
  final indexed = ordered.indexed.toList()
    ..sort((left, right) {
      final ranked = rank(left.$2).compareTo(rank(right.$2));
      return ranked != 0 ? ranked : left.$1.compareTo(right.$1);
    });
  return [for (final item in indexed) item.$2];
}

JourneyEndpoint _singleEndpoint(JourneyEvent<TripEntryInfo> event) =>
    JourneyEndpoint(
      line: event.endpoint.line,
      station:
          event.endpoint.station ??
          event.payload.fields
              .where((field) => field.$1 == '地点')
              .map((field) => field.$2)
              .firstOrNull,
      time: event.endpoint.time,
      timeText: event.endpoint.timeText ?? event.payload.timeText,
      locationCityCode: event.endpoint.locationCityCode,
      locationCityLabel: event.endpoint.locationCityLabel,
      railVisual: event.endpoint.railVisual,
    );

({String date, String? isoDate, String? entryTime, String? exitTime})
_clockFor({
  required JourneyEndpoint? start,
  required JourneyEndpoint? end,
  required TripEntryInfo info,
  required String dateText,
  required bool allowTextFallback,
}) {
  final source = end ?? start;
  final text = source?.timeText ?? info.timeText;
  DateTime? date = source?.time;
  if (date == null && !allowTextFallback) {
    // The archive presenter has already rejected this clock. The original
    // stays in event details. Only a separately valid day may group the row.
    final day = galleryRecordedDate({'isoDate': dateText});
    final missing = day == null ? '未记录' : '时刻未记录';
    return (
      date: day == null ? '日期未记录' : _dateLabel(day),
      isoDate: day == null ? null : dateText,
      entryTime: start?.time != null
          ? start!.timeText ?? _hhmm(start.time!)
          : end == null
          ? missing
          : null,
      exitTime: end == null ? null : missing,
    );
  }
  if (date == null && text != null) {
    for (final pattern in [
      RegExp(r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})'),
      RegExp(r'^(\d{4})-(\d{2})-(\d{2})'),
      RegExp(r'^(\d{4})年(\d{1,2})月(\d{1,2})日'),
    ]) {
      final match = pattern.firstMatch(text);
      if (match == null) continue;
      // Some archive endpoints retain a rejected clock as display text.
      // Do not let calendar overflow or the device's DST rules move it to
      // another day. UTC here is only a coordinate for the printed fields.
      final year = int.parse(match[1]!);
      final month = int.parse(match[2]!);
      final day = int.parse(match[3]!);
      final hour = match.groupCount >= 5 ? int.parse(match[4]!) : 0;
      final minute = match.groupCount >= 5 ? int.parse(match[5]!) : 0;
      final parsed = DateTime.utc(year, month, day, hour, minute);
      if (parsed.year == year &&
          parsed.month == month &&
          parsed.day == day &&
          parsed.hour == hour &&
          parsed.minute == minute) {
        date = parsed;
      }
      break;
    }
  }
  final parsedClock = date != null && text != null && _looksTime(text)
      ? _hhmm(date)
      : null;
  // The presentation can retain a civil date after a card clock fails validation.
  date ??= galleryRecordedDate({'isoDate': dateText});
  final entryText =
      start?.timeText ?? (start?.time == null ? null : _hhmm(start!.time!));
  final exitText =
      end?.timeText ?? (end?.time == null ? null : _hhmm(end!.time!));
  return (
    date: date == null ? '日期未记录' : _dateLabel(date),
    isoDate: date == null ? null : _tripIsoDay(date),
    entryTime: entryText ?? (text != null && _looksTime(text) ? text : null),
    exitTime: exitText ?? (end == null ? null : parsedClock),
  );
}

String _tripIsoDay(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

bool _looksTime(String text) => RegExp(r'\d{2}:\d{2}').hasMatch(text);

String _dateLabel(DateTime date) => galleryTripDateLabel(date, DateTime.now());

String _hhmm(DateTime date) =>
    '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';

typedef _ExpertRows = List<List<String>>;
typedef _ExpertCuSection = ({
  ExpertCuFileHeader header,
  _ExpertRows Function() buildRows,
});

extension _GalleryLivePages on _GalleryViewState {
  Widget _liveExpert(_GalleryLiveRead live) {
    if (!live.hasFreshCurrent) {
      return _list([
        _empty(
          live.busy ? '正在读取卡片' : '暂无本次读取结果',
          '读取卡片后展示解析字段与原始数据',
          icon: Icons.science_outlined,
          action: _goHomeButton(),
        ),
      ]);
    }
    final tabs = [
      ExpertReadTab.information,
      if (c.current.amusementIc == null) ExpertReadTab.transit,
      if (CardParserIds.isTUnionFamily(live.app.parsedCard?.parserId))
        ExpertReadTab.compliance,
      ExpertReadTab.raw,
    ];
    final tab = tabs.contains(live.expertTab) ? live.expertTab : tabs.first;
    return _list([
      _tabs(
        [for (final item in tabs) item.label],
        tabs.indexOf(tab),
        (index) => live.selectExpertTab(tabs[index]),
        scroll: true,
        id: 'expert-live-tabs',
      ),
      _gap(16),
      _fade(
        tab,
        _stretchColumn(switch (tab) {
          ExpertReadTab.information || ExpertReadTab.transit => [
            for (final section in _liveExpertSections(live, tab))
              _expandLazy(
                'live-expert:${tab.name}:${section['title']}',
                section['title'] as String,
                () => _liveExpertSectionChildren(section),
                initiallyOpen: section['open'] == true,
                collapsible: section['fixedOpen'] != true,
              ),
            if (tab == ExpertReadTab.information) ...[
              ApplicationEvidencePanel(applications: live.currentApplications),
              ..._felicaSystemPanels(live),
            ],
            _gap(),
            _caption('以上为本次读取保存在内存中的字段，未捕获内容保持未知。'),
          ],
          ExpertReadTab.compliance => [
            _panel(
              _stretchColumn([
                for (final row in _liveComplianceRows(live.app))
                  _kv(row.$1, row.$2),
              ]),
            ),
            _gap(),
            _caption('此处仅汇总本次已读取文件；未读取项不推断为通过。'),
          ],
          ExpertReadTab.raw => _liveRawSections(live),
        }),
      ),
    ], positionId: tab.storageKey);
  }

  List<Widget> _liveExpertSectionChildren(GalleryRecord section) {
    final children = <Widget>[];
    final buildGroups =
        section['buildGroups'] as List<GalleryRecord> Function()?;
    if (buildGroups != null) {
      for (final (index, group) in buildGroups().indexed) {
        children.add(
          _liveExpertGroupHeader(group['title'] as String, first: index == 0),
        );
        for (final row in group['rows'] as _ExpertRows) {
          children.add(_kv(row[0], row[1]));
        }
      }
    }
    final buildRows = section['buildRows'] as _ExpertRows Function()?;
    final rows = buildRows?.call() ?? section['rows'] as _ExpertRows?;
    if (rows != null) {
      for (final row in rows) {
        children.add(_kv(row[0], row[1]));
      }
    }
    if (section['amusementIc'] case final AmusementIcArchiveIdentity identity) {
      children.addAll(_amusementIcFields(identity));
    }
    return children;
  }

  List<Widget> _amusementIcFields(AmusementIcArchiveIdentity identity) => [
    _kv('发行品牌', identity.issuer),
    _kv('Access Code', identity.formattedAccessCode ?? '未读取', mono: true),
    if (identity.accessCode case final code?) ...[
      _gap(12),
      _copyAccessCode(code),
    ],
  ];

  Widget _liveExpertGroupHeader(String title, {required bool first}) => Padding(
    padding: EdgeInsets.only(top: first ? 0 : 18, bottom: 6),
    child: _stretchColumn([
      _text(title, role: GalleryTypography.label, weight: FontWeight.w600),
      _gap(6),
      Divider(height: 1, color: t.line),
    ]),
  );

  String _expertCurrency(AppDependencies app) =>
      _balanceCurrency(c.current) ??
      c.current.currencyCode ??
      (app.recoveredCapture != null ||
              app.felicaResult?.cardProductType == FelicaCardType.unknown ||
              app.parsedCard?.parserId == CardParserIds.tunionCash
          ? '未知'
          : app.accountCurrency.code);

  List<GalleryRecord> _liveExpertSections(
    _GalleryLiveRead live,
    ExpertReadTab tab,
  ) {
    final app = live.app;
    final parsed = app.parsedCard;
    final felica = app.felicaResult;
    final local = app.localReadResult;
    final identified = app.lastIdentified;
    if (tab == ExpertReadTab.information) {
      final capture = app.recoveredCapture;
      final decoded = live.recoveredDecoded;
      if (c.current.amusementIc case final identity?) {
        final systems =
            felica?.systemCodes ??
            switch (decoded?['systemCodes']) {
              final List codes =>
                codes
                    .whereType<int>()
                    .where((code) => code >= 0 && code <= 0xFFFF)
                    .toList(),
              _ => const <int>[],
            };
        final data =
            felica?.amusementIc ??
            AmusementIcData.fromJson(decoded?['amusementIc']);
        return [
          {
            'title': '卡片识别',
            'open': true,
            'rows': <List<String>>[
              ['卡片名称', c.current.name],
              ['协议', 'FeliCa'],
              ['IDm', felica?.idm ?? tuReaderText(decoded?['idm']) ?? '未知'],
              if (systems.isNotEmpty)
                ['系统码', FelicaHex.systemCodeText(systems)],
              if (data?.dataFormatCode case final dfc?)
                ['数据格式码', FelicaHex.wordCode(dfc)],
              if (data?.note case final note?) ['说明', note],
              [
                '识别状态',
                felica?.stateText ??
                    tuReaderText(decoded?['stateText']) ??
                    '未知',
              ],
              ['读取时间', c.current.when],
            ],
            'amusementIc': identity,
          },
        ];
      }
      final parser =
          parsed?.parserName ??
          felica?.displayName ??
          tuReaderText(decoded?['parserName']) ??
          tuReaderText(capture?.summary['parserName']) ??
          tuReaderText(decoded?['displayName']);
      final aid =
          parsed?.selectedAidHex ??
          tuReaderText(decoded?['selectedAidHex']) ??
          tuReaderText(capture?.summary['selectedAid']);
      final source =
          identified?.identity.identificationSource ??
          capture?.pending?.identity.identificationSource ??
          tuReaderText(capture?.summary['identificationState']);
      return [
        {
          'title': '卡片识别',
          'open': true,
          'rows': <List<String>>[
            ['卡片名称', c.current.name],
            ['解析器', parser ?? '未知'],
            ['选中 AID', aid ?? '未提供'],
            ['识别状态', source ?? '未提供'],
            if (c.current.applicationNumbers.isEmpty)
              ['卡号', identified?.cardNumber ?? c.current.pan]
            else
              for (final entry in c.current.applicationNumbers.entries)
                ['${entry.key} 卡号', entry.value],
            ['识别城市', identified?.identity.cityName ?? c.current.city],
            ['卡种', identified?.identity.cardType ?? c.current.type],
            if (local?.info.isCika != true &&
                live.recoveredCountWallet == null &&
                c.tftSourceFor(c.current) != TftBalanceSource.busPass)
              ['货币', _expertCurrency(app)],
            ['读取时间', c.current.when],
          ],
        },
        if (app.lastResult != null)
          {
            'title': '机构信息',
            'open': true,
            'rows': <List<String>>[
              ['芯片提供机构', app.cardProviders?.chip.displayText ?? '未提供'],
              ['IC卡提供机构', app.cardProviders?.icCard.displayText ?? '未提供'],
            ],
          },
        if (_expertFelicaRows(live) case final rows?)
          {'title': 'FeliCa', 'open': true, 'rows': rows},
        if (local != null && app.applications.isEmpty)
          {
            'title': '本地卡应用',
            'open': true,
            'rows': <List<String>>[
              ['卡型', local.info.cardKindLabel],
              [
                '卡号',
                local.info.cardNumber.isEmpty ? '未知' : local.info.cardNumber,
              ],
              [
                '钱包余额',
                local.info.observedBalance == null
                    ? '未知'
                    : '${local.info.observedBalance}',
              ],
              ['交易记录', '${local.trips.length} 条'],
            ],
          },
      ];
    }
    return _liveTransitSections(live);
  }

  _ExpertRows? _expertFelicaRows(_GalleryLiveRead live) {
    if (live.app.felicaResult case final card?) {
      return [
        ['产品', card.displayName],
        ['IDm', card.idm ?? '未知'],
        ['系统码', card.systemCodeText],
        ['识别状态', card.stateText],
        if (card.transitCapability case final capability?) ['交通功能', capability],
      ];
    }
    // A single-system Suica has no per-system panel. Its identity is frozen
    // in the capture, while the human-readable status lives in its summary.
    final snapshot = live.recoveredSnapshot;
    final decoded = live.recoveredDecoded;
    final isSuica = decoded?['productType'] == FelicaCardType.suica.name;
    if (snapshot?.extensions['felicaSystems'] != null ||
        decoded?['systemResults'] != null) {
      return null;
    }
    final fields = switch (snapshot?.extensions['suica']) {
      final Map section
          when section['version'] == 1 &&
              snapshot?.context.systemId == 'felica_suica' =>
        section,
      null when snapshot == null && isSuica => decoded,
      _ => null,
    };
    final codes = fields?['systemCodes'];
    if (codes is! List ||
        codes.isEmpty ||
        !codes.every((code) => code is int && code == 0x0003)) {
      return null;
    }
    final idm = SuicaArchiveIdentity.normalizeIdm(tuReaderText(fields?['idm']));
    final matches =
        isSuica &&
        idm != null &&
        SuicaArchiveIdentity.normalizeIdm(tuReaderText(decoded?['idm'])) == idm;
    final summary = matches ? decoded : null;
    return [
      ['产品', tuReaderText(summary?['displayName']) ?? '未知'],
      ['IDm', idm ?? '未知'],
      ['系统码', FelicaHex.systemCodeText(codes.cast<int>())],
      ['识别状态', tuReaderText(summary?['stateText']) ?? '未知'],
    ];
  }

  List<Widget> _felicaSystemPanels(_GalleryLiveRead live) => [
    if (live.currentFelicaSystems case final Map systems)
      for (final entry in systems.entries)
        if (entry.value case final Map fields)
          _expandLazy(
            'felica-system-${entry.key}',
            'FeliCa ${entry.key} · ${fields['displayName'] ?? '未知系统'}',
            () => [
              _kv('IDm', fields['idm']?.toString() ?? '未知'),
              _kv('识别状态', fields['stateText']?.toString() ?? '未知'),
              // A secondary 88B4 result belongs to its own system. Never
              // promote it over the primary transit card or fill its PAN.
              if (entry.key == '88B4' &&
                  c.current.amusementIc == null &&
                  fields['productType'] == FelicaCardType.amusementIc.name)
                ..._amusementIcFields(
                  AmusementIcArchiveIdentity.fromRead(
                    AmusementIcData.fromJson(fields['amusementIc']),
                  ),
                ),
              if (fields['wallets'] case final List wallets)
                for (final wallet in wallets.whereType<Map>())
                  _kv(
                    [
                      wallet['name'] ?? '钱包',
                      if (wallet['currency'] case final String code
                          when code.isNotEmpty)
                        code,
                    ].join(' · '),
                    entry.key == '8008' &&
                            wallet['kind'] == 'octopusHkd' &&
                            wallet['currency'] == 'HKD'
                        ? _octopusWalletText(live, fields, wallet)
                        : (wallet['balanceText'] ??
                                  wallet['errorMessage'] ??
                                  wallet['note'] ??
                                  '余额未知')
                              .toString(),
                  ),
            ],
          ),
  ];

  String _octopusWalletText(_GalleryLiveRead live, Map system, Map wallet) {
    const unread = '港币余额未读取';
    if (wallet['readState'] != 'success') {
      return tuReaderText(wallet['errorMessage']) ??
          tuReaderText(wallet['note']) ??
          unread;
    }
    final idm = system['idm'];
    if (idm is! String || !OctopusBalanceReader.isValidIdm(idm)) return unread;
    final OctopusPurseValue? purse;
    final snapshot = live.recoveredSnapshot;
    if (live.app.recoveredCapture == null) {
      final result = live.app.currentOctopusResult;
      purse = result?.idmHex == idm ? result?.purseValue : null;
    } else if (snapshot?.extensions['octopusPurse'] case final entry?) {
      purse = entry is Map && entry['idm'] == idm
          ? capturedOctopusPurse(snapshot)
          : null;
    } else {
      // A Suica capture keeps the secondary purse only in its 8008 group.
      // Its primary balance and IDm belong to the JPY wallet.
      if (live.recoveredDecoded
          case {'systemResults': {'8008': {'idm': final String capturedIdm}}}
          when capturedIdm != idm) {
        return unread;
      }
      final frozen = wallet['octopusPurse'];
      if (frozen is! Map) return unread;
      final raw = frozen['raw'];
      final type = OctopusIssueType.values
          .where((type) => type.name == frozen['issueType'])
          .singleOrNull;
      if (raw is! int ||
          raw < 0 ||
          raw > 0xFFFFFFFF ||
          type == null ||
          hasBlankOctopusBalanceBlock(system, idm: idm, raw: raw)) {
        return unread;
      }
      purse = OctopusPurseValue(raw, issueType: type);
      if (purse.includingReserveMinor != frozen['includingReserveMinor'] ||
          purse.reserveMinor != frozen['reserveMinor'] ||
          purse.balanceMinor != wallet['balanceMinorUnits']) {
        return unread;
      }
    }
    if (purse == null) return unread;
    final amount = c.includeOctopusOverdraft
        ? purse.includingReserveMinor
        : purse.balanceMinor;
    return amount == null
        ? '港币净余额未知（卡类未确认）'
        : GalleryCurrency.hkd.format(amount);
  }

  List<GalleryRecord> _liveTransitSections(_GalleryLiveRead live) {
    final app = live.app;
    final octopusPurse = app.recoveredCapture == null
        ? app.currentOctopusResult?.purseValue
        : RecoveryCapture.hasConflictingOctopusIds(live.recoveredSnapshot)
        ? null
        : capturedOctopusPurse(live.recoveredSnapshot);
    final parsed = app.parsedCard;
    final info = parsed?.info ?? live.recoveredApplicationInfo;
    final parserId =
        parsed?.parserId ??
        tuReaderText(live.recoveredDecoded?['parserId']) ??
        tuReaderText(app.recoveredCapture?.summary['parserId']) ??
        tuReaderText(live.recoveredSnapshot?.recordProvenance['parserId']) ??
        live.recoveredSnapshot?.context.systemId;
    final capturedContext = live.recoveredSnapshot?.context;
    final isCityUnionBalance = app.recoveredCapture == null
        ? app.balanceDisplay.isCityUnionBalance
        : ShanghaiBalanceDisplay.usesCityUnionWallet(
            parserId: capturedContext?.systemId ?? parserId,
            applicationId:
                capturedContext?.applicationId ??
                tuReaderText(live.recoveredDecoded?['selectedAidHex']),
          );
    final analysis = app.analysis;
    final daysRemaining = cardExpiryDaysRemaining(
      live._current?.expiryDate,
      live._today!,
    );
    final trips = analysis?.trips ?? const <TransitTrip>[];
    final balance = parsed != null
        ? BalanceInterpretation.fromParsedCard(parsed)
        : CardParserIds.isTUnionFamily(parserId)
        ? live.recoveredTuBalance
        : null;
    final tftSource = c.tftSourceFor(c.current);
    final isCountWallet =
        tftSource == TftBalanceSource.busPass ||
        live.recoveredCountWallet != null ||
        (parsed?.parserId == CardParserIds.localCard &&
            app.localReadResult?.info.isCika == true);
    final sections = <GalleryRecord>[
      {
        'title': '交通应用信息',
        'open': true,
        'fixedOpen': true,
        'rows': <List<String>>[
          [isCountWallet ? '剩余次数' : '余额', c.balanceFor(c.current)],
          if (!isCountWallet) ['币种', _expertCurrency(app)],
          if (octopusPurse case final purse?) ...[
            ['八达通卡类', purse.issueType.label],
            [
              '可透支额度',
              purse.reserveMinor == null
                  ? '未知'
                  : '${GalleryCurrency.hkd.format(purse.reserveMinor!)}（按卡类）',
            ],
          ],
          if (!isCountWallet)
            [
              '余额语义',
              tftSource?.label ?? (isCityUnionBalance ? '城市一卡通钱包' : '读取结果'),
            ],
          ['卡种', info?.cardKind ?? '未知'],
          ['发卡机构', info?.issuerId ?? '未知'],
          ['剩余有效天数', daysRemainingText(daysRemaining)],
          if (balance != null &&
              balance.semantics != BalanceSemantics.direct &&
              !isCityUnionBalance &&
              balance.observedBalanceText != null)
            [balance.observationLabel, balance.observedBalanceText!],
          if (CardParserIds.isTUnionFamily(parserId)) ...[
            ['逻辑卡号', expertValue(info?.displayCardNumber)],
            ['应用类型标识', expertValue(info?.appTypeId)],
            ['应用版本', expertValue(info?.appVersion)],
            ['生效日期', expertDate(info?.effectiveDate)],
            ['失效日期', expertDate(info?.expireDate)],
            ['发卡机构 FCI', expertValue(info?.issuerFci)],
            ['国际代码', expertValue(info?.countryCode)],
            ['省级代码', expertValue(info?.provinceCode)],
            ['城市代码', expertValue(info?.cityCode)],
            ['互通卡种', expertValue(info?.interopCardType)],
            ['卡种类型', expertValue(info?.cardKind)],
          ],
        ],
      },
    ];
    if (CardParserIds.isTUnionFamily(parserId)) {
      if (parsed != null) {
        sections.addAll(
          _liveProcessSections(
            app.railTransitRecord,
            app.transitProcessRecords,
            ExpertValues(
              currency: app.cardCurrency,
              balanceDisplay: app.balanceDisplay,
              cityNameOf: app.cityNameOf,
            ),
          ),
        );
      } else if (app.recoveredCapture != null) {
        final evidence = recoveredProcessEvidence(
          live.recoveredSnapshot,
          live.recoveredDecoded,
          includeShanghaiOverdraft: app.includeShanghaiOverdraft,
        );
        if (evidence.records.isNotEmpty) {
          sections.addAll(
            _liveProcessSections(null, evidence.records, evidence.values),
          );
        }
      }
      final restored = app.recoveredCapture != null;
      final snapshot = live.recoveredSnapshot;
      final decoded = live.recoveredDecoded;
      late final transactions = !restored
          ? [for (final trip in trips) expertTransaction(trip)]
          : recoveredExpertTransactions(snapshot, decoded);
      // A decoded-only checkpoint can contain malformed rows. In that case
      // keep validating them before offering the transaction section.
      if (!restored
          ? trips.isNotEmpty
          : snapshot?.trips.isNotEmpty == true || transactions.isNotEmpty) {
        sections.add(_liveTransactionsSection(() => transactions));
      }
    }
    if (app.recoveredCapture != null) {
      final cu = recoveredCityUnionEvidence(
        live.recoveredSnapshot,
        live.recoveredDecoded,
      );
      if (cu.files.isNotEmpty) {
        sections.addAll(
          _liveCityUnionSections([
            for (final file in cu.files)
              (header: file, buildRows: () => file.rows),
          ], cu.balanceFen),
        );
      }
    } else if (app.cityUnionFiles.isNotEmpty) {
      final files = <_ExpertCuSection>[
        for (final file in app.cityUnionFiles)
          (
            header: ExpertCuFileHeader.live(file),
            buildRows: () =>
                ExpertCuFile.liveRows(file, _liveCuStationName(app, file)),
          ),
      ];
      sections.addAll(
        _liveCityUnionSections(files, parsed?.cityUnionBalanceFen),
      );
    }
    return sections;
  }

  GalleryRecord _liveTransactionsSection(
    List<ExpertTransaction> Function() transactions,
  ) => {
    'title': '交易明细',
    'open': false,
    'buildGroups': () => <GalleryRecord>[
      for (final (index, trip) in transactions().indexed)
        {
          'title': '交易 ${index + 1} · ${trip.time}',
          'rows': _liveTransactionRows(trip),
        },
    ],
  };

  List<List<String>> _liveTransactionRows(ExpertTransaction trip) => [
    ['时间', trip.time],
    ['交易金额', trip.amount],
    ['交易类型', trip.type],
    ['交易序号', trip.sequence],
    ['终端编号', trip.terminal],
    ['终端解码', trip.location],
    if (trip.scene case final result?) ..._expertSceneRows(result),
    if (trip.raw case final raw? when raw.isNotEmpty) ['原始数据', raw],
  ];

  List<List<String>> _expertSceneRows(SceneResult result) => [
    ['展示分类', '${result.scene.label}（${result.scene.carrierCode}）'],
    ['识别依据', result.evidence],
  ];

  List<GalleryRecord> _liveProcessSections(
    TransitRecord? fallback,
    List<TUnionProcessRecord> process,
    ExpertValues values,
  ) {
    if (process.isEmpty) {
      return [
        {
          'title': '过程记录 · 0x1A / 0x1E',
          'open': false,
          'rows': <List<String>>[
            ['说明', '未读取到过程记录（卡片未实现该文件、记录为空或读取条件不满足）'],
          ],
        },
      ];
    }
    final varRecords = process.where((record) => record.sfi == 0x1A).toList();
    TUnionProcessRecord? railRecord;
    TUnionProcessRecord? busRecord;
    TUnionProcessRecord? wholeVarBlob;
    for (final record in varRecords) {
      switch (record.recordNumber) {
        case 1:
          railRecord = record;
          break;
        case 2:
          busRecord = record;
          break;
        case 0:
          wholeVarBlob = record;
          break;
      }
    }
    final railView = railRecord ?? wholeVarBlob;
    final railFallback = railRecord == null ? fallback : null;
    final rail = railView?.railTransit ?? railFallback;
    final unsplit = rail == null && railView?.recordNumber == 0;
    final cycleRecords = process.where((record) => record.sfi == 0x1E).toList();
    final sections = <GalleryRecord>[
      {
        'title': unsplit
            ? '0x1A · ${railView!.recordName}'
            : '0x1A · 城市轨道应用信息记录',
        'open': false,
        'buildRows': () => _liveRailRows(railView, rail, values),
      },
      if (wholeVarBlob == null || busRecord != null)
        {
          'title': '0x1A · 公共汽电车应用信息记录',
          'open': false,
          'buildRows': () =>
              _liveBusRows(busRecord, busRecord?.busTransit, values),
        },
    ];
    if (cycleRecords.isNotEmpty) {
      sections.add({
        'title': '0x1E · 循环记录（${cycleRecords.length} 条）',
        'open': false,
        'buildGroups': () => <GalleryRecord>[
          for (final record in cycleRecords)
            {
              'title':
                  '${expertCycleLabel(record)}'
                  ' · ${values.processRecordSubtitle(record)}',
              'rows': record.trip == null
                  ? <List<String>>[
                      ['字节数', '${record.raw.length} 字节'],
                      ['说明', '记录未写入或长度不足，未能解码为字段'],
                      ['原始数据', record.rawHex],
                    ]
                  : _liveCycleRows(record.trip!, values),
            },
        ],
      });
    }
    return sections;
  }

  List<List<String>> _unparsedApplicationRows(
    TUnionProcessRecord? record,
    int number,
  ) {
    if (record != null) {
      return [
        ['数据长度', '${record.raw.length} 字节'],
        ['原始数据', record.rawHex],
        ['说明', '记录长度不足或字段布局不符，未做推测解析，按原始数据展示'],
      ];
    }
    return [
      ['说明', '本次未读取到该记录（0x1A 记录 $number）'],
    ];
  }

  List<List<String>> _liveRailRows(
    TUnionProcessRecord? record,
    TransitRecord? transit,
    ExpertValues values,
  ) {
    if (transit != null) {
      return [
        if (record != null && record.recordNumber == 0)
          ['记录来源', record.recordName],
        ['交易状态', codeName(transit.statusCode, transit.statusName)],
        ['进闸城市代码', values.cityCell(transit.entryCityCode)],
        ['出闸城市代码', values.cityCell(transit.exitCityCode)],
        ['进闸机构标识', hexLower(transit.entryAgencyId)],
        ['出闸机构标识', hexLower(transit.exitAgencyId)],
        ['进闸站点', hexLower(transit.entryStationId)],
        ['出闸站点', hexLower(transit.exitStationId)],
        ['进闸终端编号', hexLower(transit.entryTerminalId)],
        ['出闸终端编号', hexLower(transit.exitTerminalId)],
        [
          '进站时间',
          values.endpointTime(
            transit,
            'entryTime',
            transit.entryTime,
            transit.entryTimeBcd,
          ),
        ],
        [
          '出站时间',
          values.endpointTime(
            transit,
            'exitTime',
            transit.exitTime,
            transit.exitTimeBcd,
          ),
        ],
        ['标注金额', values.amountCell(transit.annotateAmountFen)],
        ['入站线路号', hexByteCell(transit.entryLineCode)],
        ['出站线路号', hexByteCell(transit.exitLineCode)],
        ['进站交易金额', values.amountCell(transit.entryAmountFen)],
        ['进站钱包余额', values.balanceCell(transit.entryBalanceFen)],
        ['出闸交易金额', values.amountCell(transit.exitAmountFen)],
        if (transit.issuerCustom != null)
          ['发卡机构自定义', hexLower(transit.issuerCustom)],
      ];
    }
    return _unparsedApplicationRows(record, 1);
  }

  List<List<String>> _liveBusRows(
    TUnionProcessRecord? record,
    BusTransitRecord? transit,
    ExpertValues values,
  ) {
    if (transit != null) {
      return [
        ['交易状态', codeName(transit.statusCode, transit.statusName)],
        ['上车城市代码', values.cityCell(transit.entryCityCode)],
        ['上车机构标识', hexLower(transit.entryAgencyId)],
        ['上车运营商代码', hexLower(transit.entryOperatorCode)],
        ['上车线路号', hexLower(transit.entryLineCode)],
        ['上车站点', hexLower(transit.entryStationCode)],
        ['上车车辆号', hexLower(transit.entryVehicleId)],
        ['上车终端编号', hexLower(transit.entryTerminalId)],
        [
          '上车时间',
          values.endpointTime(
            transit,
            'entryTime',
            transit.entryTime,
            transit.entryTimeBcd,
          ),
        ],
        ['标注金额', values.amountCell(transit.annotateAmountFen)],
        ['方向标识', transit.directionName],
        ['下车城市代码', values.cityCell(transit.exitCityCode)],
        ['下车机构标识', hexLower(transit.exitAgencyId)],
        ['下车运营商代码', hexLower(transit.exitOperatorCode)],
        ['下车线路号', hexLower(transit.exitLineCode)],
        ['下车站点', hexLower(transit.exitStationCode)],
        ['下车车辆号', hexLower(transit.exitVehicleId)],
        ['下车终端编号', hexLower(transit.exitTerminalId)],
        [
          '下车时间',
          values.endpointTime(
            transit,
            'exitTime',
            transit.exitTime,
            transit.exitTimeBcd,
          ),
        ],
        ['交易金额', values.amountCell(transit.transactionAmountFen)],
        ['乘车里程', intHexCell(transit.mileage)],
        if (transit.hasIssuerCustomData)
          ['发卡机构自定义', hexLower(transit.issuerCustomHex)],
      ];
    }
    return _unparsedApplicationRows(record, 2);
  }

  List<List<String>> _liveCycleRows(
    TUnionTripRecord trip,
    ExpertValues values,
  ) => [
    ['交易类型', codeName(trip.typeCode, trip.typeName)],
    ['终端编号', trip.terminalId],
    ['应用分类码', codeName(trip.appTypeCode, trip.appTypeName)],
    if (resolveTuCycleScene(trip) case final result?)
      ..._expertSceneRows(result),
    ['线路', expertValue(trip.lineCode)],
    ['站点', expertValue(trip.stationCode)],
    ['运营代码', expertValue(trip.operatorCode)],
    ['交易金额', values.amountCell(trip.amountFen)],
    ['记录余额', values.balanceCell(trip.balanceFen)],
    ['交易日期时间', values.cycleTime(trip)],
    ['受理方城市代码', values.cityCell(trip.cityCode)],
    ['受理方机构标识', hexLower(trip.acquirerId)],
  ];

  List<GalleryRecord> _liveCityUnionSections(
    List<_ExpertCuSection> files,
    int? walletFen,
  ) {
    final public = files.where((file) => file.header.sfi == 0x15);
    List<_ExpertCuSection> recordsOf(CityUnionTransactionKind? kind) => files
        .where((file) => file.header.sfi != 0x15 && file.header.kind == kind)
        .toList();
    final local = recordsOf(CityUnionTransactionKind.consumption);
    final recharge = recordsOf(CityUnionTransactionKind.recharge);
    final foreign = recordsOf(CityUnionTransactionKind.foreignConsumption);
    final unparsed = recordsOf(null);
    final sections = <GalleryRecord>[
      {
        'title': '城市一卡通应用',
        'open': false,
        'rows': <List<String>>[
          if (walletFen != null)
            ['城市一卡通钱包余额', '${(walletFen / 100).toStringAsFixed(2)} 元'],
          ['已读取文件视图', '${files.length} 项'],
        ],
      },
    ];
    final publicView = public.firstOrNull;
    sections.add({
      'title': '0x15 · 公共应用基本信息文件',
      'open': false,
      'buildRows':
          publicView?.buildRows ??
          () => <List<String>>[
            ['说明', '未读取到公共应用基本信息文件（文件不存在或读取被拒）'],
          ],
    });
    void addRecords(
      String title,
      List<_ExpertCuSection> records, {
      String? emptyHint,
    }) {
      if (records.isEmpty) {
        if (emptyHint != null) {
          sections.add({
            'title': title,
            'open': false,
            'rows': <List<String>>[
              ['说明', emptyHint],
            ],
          });
        }
        return;
      }
      for (var index = 0; index < records.length; index++) {
        final record = records[index];
        sections.add({
          'title': '$title · ${record.header.source(index + 1)}',
          'open': false,
          'buildRows': record.buildRows,
        });
      }
    }

    addRecords('电子钱包本地消费交易明细', local, emptyHint: '未读取到本地消费交易明细（文件不存在或记录未写入）');
    addRecords('电子钱包充值交易明细', recharge, emptyHint: '未读取到充值交易明细（文件不存在或记录未写入）');
    addRecords('电子钱包异地消费交易明细', foreign, emptyHint: '未读取到异地消费交易明细（文件不存在或记录未写入）');
    addRecords('未解析记录', unparsed);
    return sections;
  }

  String? _liveCuStationName(AppDependencies app, CityUnionFileView record) {
    if (record is! CityUnionWalletTransaction ||
        record.kind == CityUnionTransactionKind.recharge) {
      return null;
    }
    final identity = CityUnionLookupRules.identifyTerminal(record.terminalHex);
    if (identity == null) return null;
    return app.resolveCuStationName(
      identity.terminal,
      cityCode: identity.regionCode,
      decodedCarrierType: identity.carrier,
      transactionTime: CityUnionLookupRules.transactionTime(
        record.transactionDate,
        record.transactionTime,
      ),
    );
  }

  List<(String, String)> _liveComplianceRows(AppDependencies app) {
    final parsed = app.parsedCard;
    if (parsed == null) {
      return const [('应用选择', '未发现受支持的交通应用')];
    }
    return [
      (
        '应用选择',
        parsed.selectedAidHex.isEmpty ? '未提供 AID' : parsed.selectedAidHex,
      ),
      ('解析器', parsed.parserName),
      (
        '余额读取',
        GalleryBalancePresentation.observedCardBalanceMinor(parsed) == null
            ? '未读到余额'
            : '已读取',
      ),
      ('交易文件', '${app.transactions.length} 条'),
      ('应用证据', '${app.applications.length} 项'),
      ('城市一卡通文件', '${app.cityUnionFiles.length} 个'),
      (
        '日期一致性',
        parsed.info.expireDate == null
            ? '未读取有效期'
            : '有效期 ${parsed.info.expireDate!.year}-${parsed.info.expireDate!.month}',
      ),
    ];
  }

  List<Widget> _liveRawSections(_GalleryLiveRead live) {
    final recovery = live.recoveredRaw;
    final log = recovery?.log ?? live.app.apduLog;
    final records =
        recovery?.records ??
        live.app.transitProcessRecords.map(
          (record) => expertRawProcessRecord(
            sfi: record.sfi,
            number: record.recordNumber,
            rawHex: record.rawHex,
            name: record.recordName,
            reliable: record.recordNumberIsReliable,
          ),
        );
    return [
      _caption('以下为本次会话保留的原始命令、响应和应用记录。'),
      _gap(12),
      _expandLazy(
        'live-expert:raw:apdu',
        'APDU 命令 / 响应（${log.length} 项）',
        () => [_hexBox(log.isEmpty ? '本次读取未保留 APDU 详细日志。' : log.join('\n'))],
        initiallyOpen: true,
      ),
      _gap(10),
      _expandLazy(
        'live-expert:raw:process',
        '0x1A / 0x1E 原始记录（${records.length} 条）',
        () => [
          if (records.isEmpty)
            _text('本次读取未保留过程记录。', color: t.muted)
          else
            for (final record in records)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _hexBox(record),
              ),
        ],
        initiallyOpen: true,
      ),
    ];
  }

  Future<void> _selectLiveConflictPolicy(AppDependencies app) async {
    final selected = await showGalleryDialog<ArchiveConflictPolicy>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('已存在的记录'),
        children: [
          RadioGroup<ArchiveConflictPolicy>(
            groupValue: app.settings.configuredArchiveConflictPolicy,
            onChanged: (value) => Navigator.pop(dialogContext, value),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final policy in ArchiveConflictPolicy.values)
                  RadioListTile(value: policy, title: Text(policy.label)),
              ],
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (mounted && selected != null) {
      await app.setArchiveConflictPolicy(selected);
    }
  }
}
