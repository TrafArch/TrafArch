part of 'gallery_app.dart';

@visibleForTesting
int debugPreparedWalletDetails(GalleryController controller) =>
    (controller.live as _GalleryLiveRead)._walletPreload._prepared.values
        .whereType<_WalletDetailCache>()
        .length;

/// The first idle home page and the visible wallet share one work queue.
/// Keep projections private until the repository verifies them on selection.
class _WalletDetailPreloader {
  _WalletDetailPreloader(this.live);

  final _GalleryLiveRead live;
  static const _startupLimit = 3;
  static const _limit = 4;
  bool _startup = true;
  bool _homeBuilt = false;
  bool _homeScrolling = false;
  List<String>? _homeIds;
  final _rows = <_WalletCardPreviewState>{};
  // A reserved slot is null until its query returns. A tap can take an
  // active computation or a finished projection, but never waits for the
  // speculative query. A skipped or failed slot is not retried in a loop.
  final _prepared = <String, FutureOr<_WalletDetailCache?>>{};
  Timer? _idle;
  bool _running = false;
  bool _suspended = false;
  bool? _overdraft;
  ScrollPosition? _scroll;

  bool get _onHome => _startup && live.navigation.page == GalleryPage.home;

  bool get _active {
    final state = WidgetsBinding.instance.lifecycleState;
    if (live._disposed ||
        _suspended ||
        live.busy ||
        live.closing ||
        live.openingQr ||
        live.app.qrAcquiring ||
        live.navigation.overlay != null ||
        (state != null && state != AppLifecycleState.resumed)) {
      return false;
    }
    if (_onHome) return _homeBuilt && !_homeScrolling;
    return live._watchingWallet &&
        !live._walletLoading &&
        live._walletIssue == null &&
        live.navigation.page == GalleryPage.cards &&
        _rows.isNotEmpty &&
        !(_scroll?.isScrollingNotifier.value ?? false);
  }

  void homeBuilt() {
    if (!_startup || _homeBuilt) return;
    _homeBuilt = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => schedule());
  }

  void homeScroll(bool scrolling) {
    if (!_onHome || _homeScrolling == scrolling) return;
    _homeScrolling = scrolling;
    schedule();
  }

  // Hand off both finished cards and in-flight projections to the wallet.
  // Never hold the first list frame for the optional startup work.
  void enterWallet() {
    _startup = false;
    _homeIds = null;
    _cancelIdle();
  }

  void acceptFirstIndex(List<SavedCard> rows) {
    final first = rows.take(_limit).map((row) => row.id).toSet();
    _prepared.removeWhere((id, _) => !first.contains(id));
  }

  void _cancelIdle() {
    _idle?.cancel();
    _idle = null;
  }

  void attach(_WalletCardPreviewState row, ScrollPosition position) {
    if (live._disposed || !live._watchingWallet) return;
    _rows.add(row);
    if (!identical(position, _scroll)) {
      _scroll?.isScrollingNotifier.removeListener(schedule);
      _scroll = position;
      position.isScrollingNotifier.addListener(schedule);
    }
    schedule();
  }

  void detach(_WalletCardPreviewState row) {
    _rows.remove(row);
    if (_rows.isEmpty) {
      _cancelIdle();
      _detachScroll();
    }
  }

  void _detachScroll() {
    _scroll?.isScrollingNotifier.removeListener(schedule);
    _scroll = null;
  }

  void clear({bool suspend = false}) {
    _cancelIdle();
    if (suspend) _startup = false;
    _homeScrolling = false;
    _prepared.clear();
    _suspended = live._watchingWallet && (_suspended || suspend);
    if (!live._watchingWallet || live._disposed) {
      _detachScroll();
      _rows.clear();
    }
  }

  FutureOr<_WalletDetailCache?> take(String id, bool overdraft) =>
      _overdraft == overdraft ? _prepared.remove(id) : null;

  void schedule() {
    if (live._disposed) return;
    if (!_onHome) _homeScrolling = false;
    if (_overdraft != live.app.includeShanghaiOverdraft) {
      _overdraft = live.app.includeShanghaiOverdraft;
      _prepared.clear();
    }
    if (!_active ||
        (_onHome && _homeIds?.every(_prepared.containsKey) == true)) {
      _cancelIdle();
      return;
    }
    if (_running) return;
    // Coalesce row arrivals, and yield to scrolling and route animations
    // between cards without polling the event loop on every animation tick.
    _idle ??= Timer(
      _onHome ? GalleryMotion.fast : GalleryMotion.instant,
      _next,
    );
  }

  void _next() {
    _idle = null;
    if (!_active) return;
    if (WidgetsBinding.instance.transientCallbackCount > 0) {
      schedule();
      return;
    }
    if (_onHome && _homeIds == null) {
      // Reserve the lookup before yielding. A delayed ID query must not
      // block the visible rows if the user immediately opens the wallet.
      _homeIds = const [];
      unawaited(_findFirstCards());
      return;
    }
    final ids = _onHome ? _homeIds! : _visibleIds();
    _prepared.removeWhere((id, _) => !ids.contains(id));
    for (final id in ids) {
      if (_prepared.containsKey(id) ||
          (live._lastDetail?.id == id &&
              live._lastDetail?.includeOverdraft == _overdraft)) {
        continue;
      }
      _running = true;
      _prepared[id] = null;
      unawaited(_load(id, live.app.includeShanghaiOverdraft));
      return;
    }
  }

  Future<void> _findFirstCards() async {
    try {
      final ids = await live.app.cardRepository.walletDetailCandidates(
        limit: _startupLimit,
      );
      if (!_startup || live._disposed) return;
      _homeIds = ids;
      if (_onHome) _next();
    } catch (_) {
      // The normal wallet query can still load and report its own errors.
    }
  }

  List<String> _visibleIds() {
    final candidates = <(double, String)>[
      for (final row in _rows)
        if (row.visibleTop case final top?) (top, row.widget.card.id),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return candidates.take(_limit).map((item) => item.$2).toList();
  }

  Future<void> _load(String id, bool overdraft) async {
    try {
      final input = await live.app.cardRepository.walletDetailInput(id);
      if (input == null || !_prepared.containsKey(id)) return;
      // A fast scroll can finish before the database worker returns.
      if (!_active || (!_onHome && !_visibleIds().contains(id))) {
        _prepared.remove(id);
        return;
      }
      // Decode the JSON and pair the journeys on one worker. A tap can join
      // this same future without starting another expensive projection.
      final projection = compute(_prepareWalletDetail, (
        input,
        overdraft,
      ), debugLabel: 'TrafArch wallet journeys').catchError((Object _) => null);
      _prepared[id] = projection;
      final result = await projection;
      if (_prepared.containsKey(id)) _prepared[id] = result;
    } catch (_) {
      // Speculation has no user-facing error. Tapping still performs the
      // regular checked read and reports any real archive issue there.
    } finally {
      _running = false;
      schedule();
    }
  }
}

_WalletDetailCache? _prepareWalletDetail((WalletDetailInput, bool) input) {
  final (source, overdraft) = input;
  final cache = ArchiveDetailCache();
  final row = source.decodeInto(cache);
  if (row.documentReadIssue != null || row.card == null) return null;
  final result = _GalleryLiveRead._projectArchiveRows(([row], overdraft));
  if (result.length != 1) return null;
  return _WalletDetailCache(row.card!.id, overdraft, input: cache)
    .._row = row
    .._result = result.single;
}
