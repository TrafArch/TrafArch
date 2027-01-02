part of 'gallery_app.dart';

extension _GalleryAnnualRead on _GalleryLiveRead {
  AnnualFootprints? get annualReport => _annual.result?.report;
  Map<String, GalleryRecord> get annualRecords =>
      _annual.result?.recordsById ?? const {};
  Map<String, GalleryCard> get annualCards =>
      _annual.result?.cardsById ?? const {};
  int get annualSavedCardCount => _annual.result?.savedCardCount ?? 0;
  int get annualUnresolvedCardCount =>
      _annual.result?.unresolvedCardIds.length ?? 0;
  bool get annualLoading => _annual.loading;
  bool get annualFailed => _annual.failed;
  DateTime get annualToday => _today ?? galleryCalendarDay(_now().toLocal());

  void retryAnnual() => _annual.retry();
}

/// Start on a press or direct navigation and stop on cancellation or exit. Session and
/// revision guards keep delayed projections from repopulating a closed page
/// or publishing older results after an archive change.
class _GalleryAnnualState {
  _GalleryAnnualState(
    this._repository,
    this._discard,
    this._includeOverdraft,
    this._notify,
  );

  final CardRepository _repository;
  final Future<void> Function(ArchiveDisplayKey) _discard;
  final bool Function() _includeOverdraft;
  final VoidCallback _notify;
  StreamSubscription<ArchiveReportInput>? _subscription;
  _AnnualArchiveProjection? result;
  bool loading = false;
  bool failed = false;
  bool _open = false;
  bool _pressed = false;
  bool? _overdraft;
  int? _projecting;
  int _revision = 0;
  int _session = 0;
  ({ArchiveReportInput rows, int session, int revision})? _pending;

  void press() {
    if (_open || _pressed) return;
    _pressed = true;
    _start();
  }

  bool cancelPress() {
    if (!_pressed) return false;
    _pressed = false;
    _clear();
    return true;
  }

  void _clear() {
    _stop();
    result = null;
    loading = false;
    failed = false;
  }

  void setOpen(bool value) {
    final changed = value && _overdraft != _includeOverdraft();
    if (_open == value && !changed) return;
    _open = value;
    if (_open) {
      if (!_pressed || failed || changed) _start();
      _pressed = false;
    } else {
      _clear();
    }
  }

  void retry() {
    if (!_open || loading) return;
    _start();
    _notify();
  }

  void _start() {
    _stop();
    final overdraft = _includeOverdraft();
    if (_overdraft != overdraft) result = null;
    _overdraft = overdraft;
    loading = true;
    failed = false;
    final session = _session;
    _subscription = _repository.watchReportInputs().listen(
      (rows) {
        if (session != _session) return;
        if (!_open) {
          result = null;
          loading = true;
          failed = false;
        }
        _pending = (rows: rows, session: session, revision: ++_revision);
        if (_projecting != session) unawaited(_project(session, overdraft));
      },
      onError: (Object _) {
        if (session != _session) return;
        ++_revision;
        _pending = null;
        _onError();
      },
    );
  }

  Future<void> _project(int session, bool overdraft) async {
    _projecting = session;
    try {
      while (session == _session) {
        final input = _pending;
        if (input == null) break;
        _pending = null;
        bool current() =>
            input.session == _session && input.revision == _revision;
        final _AnnualArchiveProjection next;
        try {
          next = await _projectAnnualArchives(
            input.rows,
            _repository,
            _discard,
            overdraft,
          );
        } catch (_) {
          if (current()) _onError();
          continue;
        }
        if (!current()) continue;
        result = next;
        loading = false;
        failed = false;
        if (_open) _notify();
      }
    } finally {
      if (_projecting == session) _projecting = null;
    }
  }

  void _onError() {
    loading = false;
    failed = true;
    if (_open) _notify();
  }

  void _stop() {
    ++_session;
    _pending = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void dispose() {
    cancelPress();
    setOpen(false);
  }
}
