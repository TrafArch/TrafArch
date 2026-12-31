import '../../protocols/transit/local/cards/tft_local_card.dart';
import '../../protocols/transit/local/local_card_models.dart';
import '../../protocols/transit/multiapp/application_evidence.dart';
import '../../shared/domain/tft_balance_source.dart';

/// Independent wallet observations from a single capture, before UI choices.
class TftBalances {
  const TftBalances({
    required this.kind,
    required this.tuFen,
    required this.localFen,
    required this.remainingTrips,
  });

  final TftCardKind kind;
  final int? tuFen;
  final int? localFen;
  final int? remainingTrips;

  static TftBalances? fromApplications(
    Iterable<ApplicationEvidence> applications,
    DateTime? readAt,
  ) {
    final local = applications
        .where((app) => app.appId == 'tft' && app.confirmed)
        .singleOrNull;
    if (local == null) return null;
    final tu = applications
        .where((app) => app.appId == 'tu' && app.confirmed)
        .singleOrNull;
    final payload = local.payload;
    final wallet = payload is ReadResult ? payload : null;
    final currency = wallet?.info.currencyCode;
    return TftBalances(
      kind: tu == null ? TftCardKind.standalone : TftCardKind.tunion,
      tuFen: tu?.balanceFen,
      localFen: currency == null || currency == 'CNY'
          ? local.balanceFen ?? wallet?.info.observedBalance
          : null,
      remainingTrips: _tripsAtRead(
        wallet?.extras.slots['tft.monthlyCounts'],
        readAt,
      ),
    );
  }

  // Directory 1002 holds a separate unsigned 16-bit balance per month.
  // An archived reading must keep its Chengdu month across device time zones.
  static const _chengduOffset = Duration(hours: 8);
  static final _firstPass = DateTime.utc(TftLocalCard.firstPassYear)
      .subtract(_chengduOffset);
  static final _endPass = DateTime.utc(TftLocalCard.lastPassYear + 1)
      .subtract(_chengduOffset);

  static int? _tripsAtRead(Object? months, DateTime? readAt) {
    // Check the instant before adding the offset. An otherwise valid archive
    // timestamp may be at the upper boundary of DateTime.
    if (months is! Map ||
        readAt == null ||
        readAt.isBefore(_firstPass) ||
        !readAt.isBefore(_endPass)) {
      return null;
    }
    final local = readAt.toUtc().add(_chengduOffset);
    final key = '${local.year}-${local.month.toString().padLeft(2, '0')}';
    final count = months[key];
    return count is int && count >= 0 && count <= 0xffff ? count : null;
  }
}
