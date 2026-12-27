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

/// Only watch the full archive while the report stack is open. Session and
/// revision guards keep delayed projections from repopulating a closed page
/// or publishing older results after an archive change.
class _GalleryAnnualState {
  _GalleryAnnualState(this._repository, this._notify);

  final CardRepository _repository;
  final VoidCallback _notify;
  StreamSubscription<List<ArchiveRows>>? _subscription;
  _AnnualArchiveProjection? result;
  bool loading = false;
  bool failed = false;
  bool _open = false;
  bool _projecting = false;
  int _revision = 0;
  int _session = 0;
  ({List<ArchiveRows> rows, int session, int revision})? _pending;

  void setOpen(bool value) {
    if (_open == value) return;
    _open = value;
    if (_open) {
      _start();
    } else {
      _stop();
      result = null;
      loading = false;
      failed = false;
    }
  }

  void retry() {
    if (!_open || loading) return;
    _start();
    _notify();
  }

  void _start() {
    _stop();
    loading = true;
    failed = false;
    final session = _session;
    _subscription = _repository.watchAllArchiveRows().listen(
      (rows) {
        if (session != _session) return;
        _pending = (rows: rows, session: session, revision: ++_revision);
        if (!_projecting) unawaited(_project());
      },
      onError: (Object _) {
        if (session != _session) return;
        ++_revision;
        _pending = null;
        _onError();
      },
    );
  }

  Future<void> _project() async {
    _projecting = true;
    try {
      while (true) {
        final input = _pending;
        if (input == null) break;
        _pending = null;
        bool current() =>
            input.session == _session && input.revision == _revision;
        final _AnnualArchiveProjection next;
        try {
          next = await _projectAnnualArchives(input.rows);
        } catch (_) {
          if (current()) _onError();
          continue;
        }
        if (!current()) continue;
        result = next;
        loading = false;
        failed = false;
        _notify();
      }
    } finally {
      _projecting = false;
    }
  }

  void _onError() {
    loading = false;
    failed = true;
    _notify();
  }

  void _stop() {
    ++_session;
    _pending = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void dispose() => setOpen(false);
}
