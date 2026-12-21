import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

void main() {
  test('有效天数按卡面日期和本地日历计算，闰日当天剩余零天', () {
    final info = TUnionCardInfo(expireDate: DateTime.utc(2028, 2, 29));
    for (final (now, days) in [
      (DateTime(2028, 2, 28, 23, 59), 1),
      (DateTime(2028, 2, 29, 14), 0),
      (DateTime(2028, 3, 1, 1), -1),
    ]) {
      final summary = WalletSummary.of(info, now);
      expect(summary.daysRemaining, days, reason: '$now');
      expect(summary.expired, days < 0, reason: '$now');
    }
    final unknown = WalletSummary.of(const TUnionCardInfo(), DateTime(2028));
    expect(unknown.daysRemaining, isNull);
    expect(unknown.expired, isFalse);
  });
}
