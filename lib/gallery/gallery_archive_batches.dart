part of 'gallery_app.dart';

typedef _PairedCapture = (ArchivePreparedBatch, ArchiveBatchJourneys);

/// Only the unindexed fallback uses this path. Divide the expensive capture
/// work, never the identity or fare decisions that require the complete card.
class _PreparedCaptures {
  final slots = ArchiveBatchRecords();
  final bySlots =
      Map<List<ArchiveHistoryRecord>, ArchiveBatchJourneys>.identity();

  Future<void> prepare(List<ArchiveRows> rows, bool overdraft) async {
    for (final row in rows) {
      final card = row.card;
      final batches = row.batches;
      if (card == null || batches.length < 4) continue;
      final size = batches.fold<int>(0, (n, b) => n + b.payloadJson.length);
      // Bound both concurrent work and the peak live object graph. Large
      // one-time rebuilds still have the serial, streaming-by-batch path.
      if (size < 256 * 1024 || size > 8 * 1024 * 1024) continue;
      final count = math.min(
        4,
        math.min(batches.length, Platform.numberOfProcessors),
      );
      if (count < 2) continue;
      final width = (batches.length + count - 1) ~/ count;
      try {
        final lanes = await Future.wait([
          for (var start = 0; start < batches.length; start += width)
            compute(_pairCaptures, (
              batches.sublist(start, math.min(start + width, batches.length)),
              overdraft,
              card.cardType,
            ), debugLabel: 'TrafArch archived captures'),
        ]);
        var i = 0;
        for (final (decoded, paired) in lanes.expand((part) => part)) {
          slots.attach(batches[i++], decoded);
          bySlots[decoded.records] = paired;
        }
      } on Object {
        // No partial display is emitted. The standard projection handles
        // missing work, including every legacy and partial-capture diagnostic.
        continue;
      }
    }
  }
}

List<_PairedCapture> _pairCaptures((List<CardReadBatch>, bool, String) input) {
  final (batches, overdraft, cardType) = input;
  return [for (final b in batches) _pairCapture(b, overdraft, cardType)];
}

_PairedCapture _pairCapture(
  CardReadBatch row,
  bool overdraft,
  String cardType,
) {
  final batch = ArchivePreparedBatch.decode(row);
  return (batch, ArchiveBatchJourneys(batch.records, overdraft, cardType));
}
