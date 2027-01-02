part of 'gallery_app.dart';

typedef _GroupedTripRow = ({
  String? heading,
  GalleryRecord trip,
  GalleryRecord? previous,
  GalleryRecord? next,
  String transitionId,
});

/// A snapshot is resident in full before the view is published. The sliver
/// converts only the pages it paints into Dart maps. No per-page SQL or
/// asynchronous append can change the order or the length during a gesture.
class _IndexedLedger extends ListBase<GalleryRecord> {
  _IndexedLedger(this._records, this.dayStarts);

  final List<GalleryRecord> _records;
  final List<int>? dayStarts;

  @override
  int get length => _records.length;
  @override
  GalleryRecord operator [](int index) => _records[index];

  @override
  void operator []=(int index, GalleryRecord value) =>
      throw UnsupportedError('只读档案');
  @override
  set length(int value) => throw UnsupportedError('只读档案');

  /// Most ledgers are already in day order. If a legacy capture interleaves
  /// days or has custom undated labels, preserve the general grouping rules.
  static List<int>? groupStarts(List<GalleryRecord> rows) {
    final starts = <int>[];
    final seen = <String>{};
    String? previous;
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final iso = row['isoDate'];
      final String day;
      if (iso is String) {
        if (iso == previous) continue;
        if (galleryRecordedDate(row) == null) return null;
        day = iso;
      } else {
        final label = row['date'] ?? '日期未记录';
        if (label != '日期未记录' && label != '未知日期') return null;
        day = label as String;
      }
      if (previous == day) continue;
      if (!seen.add(day)) return null;
      starts.add(i);
      previous = day;
    }
    return starts;
  }
}

class _IndexedTripRows extends ListBase<_GroupedTripRow> {
  _IndexedTripRows(this.ledger, this.starts, this.today);
  final _IndexedLedger ledger;
  final List<int> starts;
  final DateTime today;

  @override
  int get length => ledger.length;

  @override
  _GroupedTripRow operator [](int index) {
    final row = ledger[index];
    var low = 0;
    var high = starts.length;
    while (low + 1 < high) {
      final mid = (low + high) >>> 1;
      if (starts[mid] <= index) {
        low = mid;
      } else {
        high = mid;
      }
    }
    final within = index - starts[low];
    final end = high == starts.length ? length : starts[high];
    final date = within == 0 ? galleryRecordedDate(row) : null;
    return (
      heading: within != 0
          ? null
          : date == null
          ? (row['date'] as String? ?? '日期未记录')
          : galleryTripDateLabel(date, today),
      trip: row,
      previous: within == 0 ? null : ledger[index - 1],
      next: index + 1 == end ? null : ledger[index + 1],
      transitionId: '$low-$within',
    );
  }

  @override
  void operator []=(int index, _GroupedTripRow value) =>
      throw UnsupportedError('只读档案');
  @override
  set length(int value) => throw UnsupportedError('只读档案');
}

class _ArchiveDetailPages {
  static Uint8List write({
    required GalleryRecord metadata,
    required List<GalleryRecord> records,
    required List<GalleryRecord>? excludingOverdraft,
    required GallerySpendingSummary spending,
  }) {
    final writer = ArchiveProjectionWriter();
    void tickets(String name, List<GalleryRecord> rows) {
      writer.add(
        name,
        rows.length,
        (i) => _ArchiveDisplayCodec._writeRecord(rows[i]),
      );
    }

    tickets('records', records);
    if (excludingOverdraft != null) {
      tickets('excludingOverdraft', excludingOverdraft);
    }
    final currencies = <String?>[];
    for (final group in spending.debitGroups) {
      final entries = spending.currency == null
          ? group.entries
          : spending.entries;
      writer.add('debits${currencies.length}', entries.length, (i) {
        final e = entries[i];
        return [
          e.record,
          e.date?.millisecondsSinceEpoch,
          e.amount,
          e.index,
          e.rideId,
        ];
      });
      currencies.add(group.currency?.name);
    }
    final days = spending.indexDays();
    return writer.finish({
      ...metadata,
      'dayStarts': _IndexedLedger.groupStarts(records),
      'hasExcluded': excludingOverdraft != null,
      'currencies': currencies,
      'total': spending.total,
      'datedTotal': spending.datedTotal,
      'rideCount': spending.rideCount,
      'undatedCount': spending.undatedCount,
      'amountOutOfRange': spending.amountOutOfRange,
      'daily': [
        for (final entry in spending.daily.entries)
          [entry.key.millisecondsSinceEpoch, entry.value],
      ],
      'categories': spending.categories,
      if (days != null)
        'dayGroups': [
          for (final day in days)
            [
              day.date.millisecondsSinceEpoch,
              day.start,
              day.count,
              day.rides,
              day.categories,
            ],
        ],
    });
  }

  static GallerySpendingEntry _debit(Object? value) {
    final row = value as List;
    return GallerySpendingEntry(
      row[0] as GalleryRecord,
      row[1] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(row[1] as int, isUtc: true),
      row[2] as int,
      row[3] as int,
      rideId: row[4] as int?,
    );
  }

  static GalleryRecord _record(Object? value) =>
      _ArchiveDisplayCodec._readRecord(value as GalleryRecord);

  static _WalletCardView read(ArchiveDisplayEntry entry, bool overdraft) {
    final pages = ArchiveProjectionPages.open(entry.body);
    final data = pages.metadata;
    _ArchiveDisplayCodec.checkOwner(entry, data);
    final saved = SavedCard.fromJson(data['saved'] as GalleryRecord);
    if (saved.id != entry.key.id) {
      throw const FormatException('卡片展示索引不匹配');
    }
    final rows = pages.rows(
      !overdraft && data['hasExcluded'] == true
          ? 'excludingOverdraft'
          : 'records',
      _record,
    );
    final starts = (data['dayStarts'] as List?)?.cast<int>();
    if (starts != null) {
      var previous = -1;
      for (final start in starts) {
        if (start <= previous || start >= rows.length) {
          throw const FormatException('日期分组位置无效');
        }
        previous = start;
      }
      if (rows.isNotEmpty && starts.firstOrNull != 0) {
        throw const FormatException('缺少首个日期分组');
      }
    }
    // Prime the viewport on this worker, not during a layout callback.
    if (rows.isNotEmpty) rows.first;
    final currencies = (data['currencies'] as List).cast<String?>();
    final spending = GallerySpendingSummary.fromIndexed(
      [
        for (final (index, name) in currencies.indexed)
          (
            currency: name == null ? null : GalleryCurrency.values.byName(name),
            entries: pages.rows('debits$index', _debit),
          ),
      ],
      total: data['total'] as int,
      datedTotal: data['datedTotal'] as int,
      rideCount: data['rideCount'] as int,
      undatedCount: data['undatedCount'] as int,
      amountOutOfRange: data['amountOutOfRange'] as bool,
      daily: {
        for (final d in (data['daily'] as List).cast<List>())
          DateTime.fromMillisecondsSinceEpoch(d.first as int, isUtc: true):
              d.last as int,
      },
      categories: (data['categories'] as Map).cast<String, int>(),
      dayGroups: data['dayGroups'] == null
          ? null
          : [
              for (final day in (data['dayGroups'] as List).cast<List>())
                (
                  date: DateTime.fromMillisecondsSinceEpoch(
                    day[0] as int,
                    isUtc: true,
                  ),
                  start: day[1] as int,
                  count: day[2] as int,
                  rides: day[3] as int,
                  categories: (day[4] as Map).cast<String, int>(),
                ),
            ],
    );
    return _WalletCardView(
      saved: saved,
      card: _ArchiveDisplayCodec.readHeader(
        saved.id,
        data['header'] as GalleryRecord,
        overdraft,
      ),
      records: _IndexedLedger(rows, starts),
      counters:
          (data['cardCounters'] as Map?)?.cast<String, String>() ?? const {},
      spending: spending,
      suicaManualNumber: SuicaManualNumber.fromJson(data['manualNumber']),
    );
  }
}
