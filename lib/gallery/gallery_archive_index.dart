part of 'gallery_app.dart';

_WalletCardView? _indexedDetail((ArchiveDisplayEntry, bool, int) request) {
  final (entry, overdraft, format) = request;
  final view = _ArchiveDisplayCodec.detail(entry, overdraft: overdraft);
  if (format < 12) {
    // A rejected time could also discard a valid debit day. Mixed or
    // overflowing totals do not have an aggregate undated count.
    final spending = view.spending;
    if (spending != null &&
        (spending.undatedCount > 0 ||
            spending.currency == null && spending.debitGroups.isNotEmpty)) {
      return null;
    }
  }
  if (format < 7) {
    // Older indexes could include a padding-only rail slot. Undated rows
    // sort last. Inspect just that tail on the detail worker, without
    // reading all captures or expanding the intervening ticket pages.
    final rows = view.records;
    for (var i = rows.length - 1; i >= 0; i--) {
      final row = rows[i];
      if (row['isoDate'] != null) break;
      if (isEmptyArchiveRail(row['rawHex'])) return null;
    }
  }
  return view;
}

/// One physical press only. The tap owns this read if it is confirmed.
/// The same revision check is still required even if the finger was held.
class _WalletOpen {
  _WalletOpen(
    ArchiveDisplayIndex index,
    this.id,
    this.overdraft, {
    bool pressed = false,
  }) {
    if (pressed) _gesture = Completer<bool>();
    _entry = index.readWithFormat(id, confirmLegacy: _gesture?.future).then((
      stored,
    ) {
      if (stored == null) return null;
      final (:entry, :format) = stored;
      rebuilding = format < ArchiveDisplayIndex.format;
      if (!_cancelled) {
        view = compute(
          _indexedDetail,
          (entry, overdraft, format),
          debugLabel: 'TrafArch saved trips',
        ).then<_WalletCardView?>((v) => v, onError: (Object _) => null);
      }
      return entry;
    });
    // A cancelled gesture has no consumer. A confirmed tap awaits the
    // original future and receives any database error normally.
    _entry.ignore();
  }

  final String id;
  final bool overdraft;
  late final Future<ArchiveDisplayEntry?> _entry;
  Future<_WalletCardView?>? view;
  bool rebuilding = false;
  bool _cancelled = false;
  Completer<bool>? _gesture;

  Future<ArchiveDisplayEntry?> confirm() {
    _gesture?.complete(true);
    _gesture = null;
    return _entry;
  }

  void cancel() {
    _cancelled = true;
    _gesture?.complete(false);
    _gesture = null;
  }
}

/// Observe the pointer without entering the gesture arena. InkWell still
/// controls navigation, tap feedback, keyboard activation and semantics.
class _ArchivePressTarget extends StatelessWidget {
  const _ArchivePressTarget({super.key, this.cardId, required this.child});
  final String? cardId;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final live = context
        .getInheritedWidgetOfExactType<_GalleryLiveScope>()
        ?.notifier;
    if (live == null) return child;
    return Listener(
      onPointerDown: (event) {
        if (event.buttons == kPrimaryButton) {
          live._beginArchivePress(event, cardId);
        }
      },
      onPointerMove: (event) {
        final down = live._press;
        if (down?.pointer == event.pointer &&
            (event.position - down!.position).distance > kTouchSlop) {
          live._endArchivePress(event.pointer);
        }
      },
      onPointerCancel: (event) => live._endArchivePress(event.pointer),
      onPointerUp: (event) {
        // The recognizer resolves the arena synchronously after hit testing.
        scheduleMicrotask(() => live._endArchivePress(event.pointer));
      },
      child: child,
    );
  }
}

/// Process one committed revision at a time. No transaction, database handle
/// or controller crosses into the projection isolate. Closing the app mid-job
/// leaves a pending ID for the next launch, never a partial display.
class _GalleryArchiveIndexer {
  _GalleryArchiveIndexer(this.live)
    : index = live.app.cardRepository.displayIndex;

  final _GalleryLiveRead live;
  final ArchiveDisplayIndex index;
  StreamSubscription<void>? _changes;
  bool _dirty = true;
  bool _running = false;
  bool _paused = false;
  bool _started = false;

  void start() {
    _changes = index.changes.listen((_) {
      _dirty = true;
      _paused = false;
      schedule();
    }, onError: (Object _) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _started = true;
      schedule();
    });
  }

  bool get _active =>
      _started &&
      !_paused &&
      !live._disposed &&
      (live._foreground || WidgetsBinding.instance.lifecycleState == null) &&
      !live._detailLoading &&
      !live._annual.loading &&
      !live.busy &&
      !live.closing;

  void schedule() {
    if (!_dirty || _running || !_active) return;
    _running = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (_dirty && _active) {
        _dirty = false;
        for (final key in await index.pending()) {
          if (!_active) {
            _dirty = true;
            return;
          }
          final source = await index.source(key);
          if (source == null) continue;
          if (!_active) {
            _dirty = true;
            return;
          }
          final ArchiveDisplayData? data;
          try {
            data = await compute(
              _ArchiveDisplayCodec.build,
              source,
              debugLabel: 'TrafArch saved card index',
            );
          } on FormatException {
            // Unsupported documents keep their normal diagnostics.
            if (!live._disposed) await index.publish(key, null);
            continue;
          } on Object {
            // A transient worker failure must not disable this revision
            // forever. Leave it pending and continue with the other cards.
            continue;
          }
          if (live._disposed) return;
          await index.publish(key, data);
        }
      }
    } on Object {
      // The index is optional. Never delay a save, retry in a busy loop, or
      // convert a background storage failure into an archive read failure.
    } finally {
      _running = false;
    }
  }

  Future<void> discard(ArchiveDisplayKey key) async {
    if (live._disposed) return;
    try {
      await index.invalidate(key);
      _dirty = true;
      schedule();
    } on Object {
      // The checked read remains available even when storage is read-only.
    }
  }

  void pause() => _paused = true;

  void dispose() {
    unawaited(_changes?.cancel());
  }
}

Map<String, String> _cardCounters(ArchiveHistoryResult history) {
  final snapshot = history.latestCapture?.snapshot;
  return snapshot == null
      ? const {}
      : ArchiveDiscountEvidence(snapshot).cardCounters();
}

/// A wallet read can use the display projection without holding a decoded NFC
/// history. Operations requiring the original documents still use the repository.
class _WalletCardView {
  const _WalletCardView({
    required this.saved,
    required this.card,
    required this.records,
    this.spending,
    this.counters = const {},
    this.suicaManualNumber,
  });

  final SavedCard saved;
  final GalleryCard card;
  final List<GalleryRecord> records;
  final GallerySpendingSummary? spending;
  final Map<String, String> counters;
  final SuicaManualNumber? suicaManualNumber;
  // Only editable, identity-checked Suica documents enter this projection.
  String? get suicaManualNumberEditIssue => null;
  ArchiveHistoryResult? get history => null;
  String? get tuReaderArchiveId => null;
}

/// Stored separately from the complete archive, never exported or imported.
/// All row identities, fares and annual facts come from the regular projection.
/// Persist only the presentation after accounting and cross-source matching.
class _ArchiveDisplayCodec {
  static const _maxBytes = 16 * 1024 * 1024;
  static const _maxStoredBytes = 4 * 1024 * 1024;
  static final _codec = ZLibCodec(level: 1);
  // Decode UTF-8 JSON directly. Avoid an intermediate UTF-16 copy of every
  // card's expanded ledger while the report worker is holding all the cards.
  static final _decoder = utf8.decoder.fuse(json.decoder);

  static ArchiveDisplayData? build(ArchiveDisplaySource input) =>
      project(input.key, input.document.decode());

  static ArchiveDisplayData? project(
    ArchiveDisplayKey key,
    CardArchiveDocument doc,
  ) {
    final saved = doc.card;
    // A TU Reader source can acquire a native owner on another card. It must
    // stay in the report's matching pass. Missing or damaged evidence also
    // keeps its full diagnostics and recovery path.
    if (doc.cardExtensions['tuReaderDatabase'] is Map ||
        tuReaderCardFingerprints(doc.cardExtensions).isNotEmpty) {
      return null;
    }
    final slots = ArchiveBatchRecords();
    final history = ArchiveHistory.project(
      ArchiveRows.fromDocument(doc),
      batchRecords: slots,
    );
    if (history.batches.any(
          (b) =>
              b.decoded.snapshot == null ||
              b.decoded.status == SnapshotDecodeStatus.partial,
        ) ||
        (history.latestCapture != null &&
            history.latestCapture!.snapshot == null)) {
      return null;
    }
    if (saved.cardType == CardTypes.suica &&
        _suicaEditingIssue(saved, history) != null) {
      return null;
    }
    final capture = _AnnualLedgerCapture();
    final records = _galleryRecords(
      history,
      true,
      annual: capture,
      batchRecords: slots,
    );
    if (capture.partial || capture.unresolvedImport) return null;
    final count =
        ArchiveRecordCount.fromHistory(history).savedRecordCount ??
        records.length;
    final header = _headers(saved, history, count);
    final spending = GalleryArchiveSpendingCache().summary(
      history,
      records,
      const GallerySpendingSelection.all(),
    );
    final adjust =
        saved.cardType == CardTypes.shanghaiTransitUnion ||
        history.records.any(
          (record) =>
              record.context.systemId == CardParserIds.shanghaiTunion ||
              record.context.displayCardType == CardTypes.shanghaiTransitUnion,
        );
    final common = {'id': key.id, 'revision': key.revision, 'header': header};
    final excluded = adjust ? _AnnualLedgerCapture() : null;
    final detail = _ArchiveDetailPages.write(
      metadata: {
        ...common,
        'saved': saved.toJson()..remove('sessionDataJson'),
        if (_cardCounters(history) case final counters when counters.isNotEmpty)
          'cardCounters': counters,
        if (saved.cardType == CardTypes.suica)
          'manualNumber': ?history.cardExtensions['suicaManualNumber'],
      },
      records: records,
      excludingOverdraft: excluded != null
          ? _galleryRecords(
              history,
              false,
              annual: excluded,
              batchRecords: slots,
            )
          : null,
      spending: spending,
    );
    // Report pages use only verified rides, their ticket and drill-down
    // fields. Reuse the wallet's second pass only for differing balances.
    final annual = _AnnualPages.write(common, capture, excluded);

    // The wallet preview uses only the latest capture unless its balance
    // needs an earlier source. Do not add a brand from an older capture.
    final latest = history.latestCapture;
    final preview =
        saved.balanceFen != null &&
            latest?.snapshot?.context.observedFields['balanceFen'] != true
        ? history
        : ArchiveHistoryResult(
            card: saved,
            latestCapture: latest,
            cardExtensions: history.cardExtensions,
          );
    return ArchiveDisplayData(
      identities: {
        saved.cardFingerprint,
        ...tuReaderCuCaptureFingerprints(_snapshotApplications(latest)),
      },
      header: jsonEncode(_headers(saved, preview, null)),
      body: detail,
      annual: annual,
    );
  }

  static GalleryRecord _headers(
    SavedCard saved,
    ArchiveHistoryResult history,
    int? count,
  ) {
    final card = _LiveArchiveCard.header(true, saved, history, count);
    final excluded = _LiveArchiveCard.header(false, saved, history, count);
    return {
      'id': card.id,
      'name': card.name,
      'tail': card.tail,
      'pan': card.pan,
      'balance': card.rawBalance,
      'excluded': excluded.rawBalance,
      'octopus': card.octopusInclusiveBalanceMinor,
      if (card.tftBalances case final tft?)
        'tft': {
          'kind': tft.kind.name,
          'tuFen': tft.tuFen,
          'localFen': tft.localFen,
          'remainingTrips': tft.remainingTrips,
        },
      'currency': card.currencyCode,
      'city': card.city,
      'type': card.type,
      'valid': card.valid,
      'readAt': saved.lastReadAt,
      'count': card.count,
      'face': card.face,
      'apps': card.applications,
      'numbers': card.applicationNumbers,
    };
  }

  static GalleryCard readHeader(String id, GalleryRecord data, bool overdraft) {
    if (id != data['id']) throw const FormatException('卡片摘要不匹配');
    final at = data['readAt'] as int?;
    final tft = data['tft'] as GalleryRecord?;
    return GalleryCard.live(
      id: id,
      saved: true,
      name: data['name'] as String,
      tail: data['tail'] as String,
      pan: data['pan'] as String,
      rawBalance: data[overdraft ? 'balance' : 'excluded'] as String,
      octopusInclusiveBalanceMinor: data['octopus'] as int?,
      tftBalances: tft == null
          ? null
          : TftBalances(
              kind: TftCardKind.values.byName(tft['kind'] as String),
              tuFen: tft['tuFen'] as int?,
              localFen: tft['localFen'] as int?,
              remainingTrips: tft['remainingTrips'] as int?,
            ),
      currencyCode: data['currency'] as String?,
      city: data['city'] as String,
      type: data['type'] as String,
      valid: data['valid'] as String,
      when: _readTime(
        at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
      ),
      count: data['count'] as String,
      face: data['face'] as String,
      applications: List<String>.unmodifiable(data['apps'] as List),
      applicationNumbers: Map<String, String>.unmodifiable(
        data['numbers'] as Map,
      ),
    );
  }

  static GalleryRecord _writeRecord(GalleryRecord row) {
    final data = Map<String, dynamic>.of(row);
    // These evidence objects feed the debit groups above. They include
    // references to raw archive sources and do not belong to a display row.
    for (final key in const [
      'walletRecordKeys',
      'independentTuFares',
      'repeatedTransactionSources',
      'adjustedRideSources',
    ]) {
      data.remove(key);
    }
    if (row['facility'] case final TuTransitFacility facility) {
      data['facility'] = facility.name;
    }
    if (row['terminalNumbers'] case final List<_GalleryTripTerminal> items) {
      data['terminalNumbers'] = [
        for (final (a, b, c) in items) [a, b, c],
      ];
    }
    if (row['processEvidence'] case final List<_GalleryTripProcessSide> items) {
      data['processEvidence'] = [
        for (final (a, b, c, d, e) in items) [a, b, c, d, e],
      ];
    }
    for (final key in const ['applicationEvidence', 'tuReaderDetails']) {
      if (row[key] case final List<(String, String)> items) {
        data[key] = [
          for (final (a, b) in items) [a, b],
        ];
      }
    }
    return data;
  }

  static GalleryRecord _readRecord(GalleryRecord row) {
    if (row['facility'] case final String name) {
      row['facility'] = TuTransitFacility.values.byName(name);
    }
    if (row['terminalNumbers'] case final List items) {
      row['terminalNumbers'] = <_GalleryTripTerminal>[
        for (final v in items)
          (v[0] as String, v[1] as String?, v[2] as String),
      ];
    }
    if (row['processEvidence'] case final List items) {
      row['processEvidence'] = <_GalleryTripProcessSide>[
        for (final v in items)
          (
            v[0] as String,
            v[1] as String?,
            v[2] as String,
            v[3] as String?,
            v[4] as String?,
          ),
      ];
    }
    for (final key in const ['applicationEvidence', 'tuReaderDetails']) {
      if (row[key] case final List items) {
        row[key] = <(String, String)>[
          for (final v in items) (v[0] as String, v[1] as String),
        ];
      }
    }
    // The row belongs to this decode. Annual aggregation freezes it when
    // assigning the final ride ID, just like a newly projected ticket.
    return row;
  }

  // Both display index formats retain the captured clock, mode and endpoints
  // at the same positions, independently of their card or ticket references.
  static AnnualFootprintClock _readRideClock(List ride) => AnnualFootprintClock(
    DateTime.fromMillisecondsSinceEpoch(ride[2] as int, isUtc: true),
    precision: AnnualFootprintTimePrecision.values.byName(ride[3] as String),
  );

  static List<AnnualFootprintEndpoint> _readRideEndpoints(List ride) => [
    for (final point in (ride[5] as List).cast<List>())
      AnnualFootprintEndpoint(
        city: _readPlace(point[0] as List?),
        line: _readPlace(point[1] as List?),
        station: _readPlace(point[2] as List?),
      ),
  ];

  static List<String?>? _writePlace(AnnualFootprintPlace? place) =>
      place == null ? null : [place.id, place.label, place.subtitle];

  static AnnualFootprintPlace? _readPlace(List? data) => data == null
      ? null
      : AnnualFootprintPlace(
          id: data[0] as String,
          label: data[1] as String,
          subtitle: data[2] as String?,
        );

  static GallerySpendingSummary _spending(List groups) {
    final dates = <String, DateTime?>{};
    DateTime? day(GalleryRecord record) {
      final iso = record['isoDate'];
      return iso is String
          ? dates.putIfAbsent(iso, () => galleryRecordedDate(record))
          : null;
    }

    return GallerySpendingSummary.fromGroups([
      for (final group in groups.cast<List>())
        (
          currency: group.first == null
              ? null
              : GalleryCurrency.values.byName(group.first as String),
          entries: [
            for (final item in group.skip(1).cast<List>())
              GallerySpendingEntry(
                item[0] as GalleryRecord,
                day(item[0] as GalleryRecord),
                item[1] as int,
                item[2] as int,
                rideId: item[3] as int?,
              ),
          ],
        ),
    ]);
  }

  static GalleryRecord _decode(ArchiveDisplayEntry entry) {
    if (entry.body.length > _maxStoredBytes) {
      throw const FormatException('展示索引超过大小限制');
    }
    final output = _BoundedDisplayBytes(_maxBytes);
    final sink = _codec.decoder.startChunkedConversion(output);
    try {
      for (var i = 0; i < entry.body.length; i += 4096) {
        sink.addSlice(
          entry.body,
          i,
          math.min(i + 4096, entry.body.length),
          false,
        );
      }
    } finally {
      sink.close();
    }
    final data = _decoder.convert(output.bytes.takeBytes()) as GalleryRecord;
    checkOwner(entry, data);
    return data;
  }

  static void checkOwner(ArchiveDisplayEntry entry, GalleryRecord data) {
    if (data['revision'] != entry.key.revision || data['id'] != entry.key.id) {
      throw const FormatException('卡片展示索引不匹配');
    }
  }

  static _WalletCardView detail(
    ArchiveDisplayEntry entry, {
    required bool overdraft,
  }) {
    if (ArchiveProjectionPages.matches(entry.body)) {
      return _ArchiveDetailPages.read(entry, overdraft);
    }
    // A verified v1 entry remains usable while it is being repacked.
    final data = _decode(entry);
    final id = entry.key.id;
    final saved = SavedCard.fromJson(data['saved'] as GalleryRecord);
    if (saved.id != id) {
      throw const FormatException('卡片展示索引不匹配');
    }
    final card = readHeader(id, data['header'] as GalleryRecord, overdraft);
    final raw =
        (!overdraft ? data['excludingOverdraft'] : null) ?? data['records'];
    return _WalletCardView(
      saved: saved,
      card: card,
      records: List.unmodifiable(
        (raw as List).cast<GalleryRecord>().map(_readRecord),
      ),
      spending: _spending(data['spending'] as List),
      suicaManualNumber: SuicaManualNumber.fromJson(data['manualNumber']),
    );
  }

  static ({GalleryCard card, _AnnualLedgerCapture capture}) annual(
    ArchiveDisplayEntry entry,
  ) {
    final data = _decode(entry);
    final card = readHeader(
      entry.key.id,
      data['header'] as GalleryRecord,
      true,
    );
    final capture = _AnnualLedgerCapture();
    for (final ride in (data['rides'] as List).cast<List>()) {
      capture.rides[_readRecord(ride[0] as GalleryRecord)] = (
        key: ride[1] as String,
        clock: _readRideClock(ride),
        mode: TripModeFilter.values.byName(ride[4] as String),
        endpoints: _readRideEndpoints(ride),
      );
    }
    return (card: card, capture: capture);
  }
}

class _BoundedDisplayBytes implements Sink<List<int>> {
  _BoundedDisplayBytes(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (chunk.length > limit - bytes.length) {
      throw const FormatException('展示索引超过大小限制');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}
