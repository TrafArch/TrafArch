library;

import '../local_card_models.dart';

/// 自底向上扫描流水，识别“同一趟行程”的重复/换乘记录并打标记
class TripDeduper {
  TripDeduper({this.minGapMs = 0, this.maxGapMs = 7200000});
  final int minGapMs;
  final int maxGapMs;

  void process(CardInfo info, List<ApduRecord> records) {
    ApduRecord? previousMetro;
    for (final record in records.reversed) {
      if ((record.response?.length ?? 0) < 20) continue;
      if (previousMetro != null &&
          previousMetro.hasError &&
          (record.isMetro || record.isBus || record.isFerry) &&
          info.cityCode != 2000 &&
          record.cityCode == info.cityCode) {
        final gap = record.timestamp
            .difference(previousMetro.timestamp)
            .inMilliseconds;
        if (gap > minGapMs && gap <= maxGapMs) record.isTransfer = true;
      }
      if (record.isMetro) previousMetro = record;
    }
  }
}
