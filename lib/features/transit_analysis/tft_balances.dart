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
    final info = wallet?.info;
    final currency = info?.currencyCode;
    final localFen = local.balanceFen ?? info?.observedBalance;
    final months = wallet?.extras.slots['tft.monthlyCounts'];
    // SELECT alone is still useful probe evidence. It must not replace a
    // different wallet when nothing was observed in the TFT application.
    final hasObservation =
        localFen != null ||
        local.cardNumber?.trim().isNotEmpty == true ||
        info?.cardNumber.isNotEmpty == true ||
        info?.displayCardNumber?.isNotEmpty == true ||
        local.recordCount > 0 ||
        wallet?.records.any((record) => record.type == 2) == true ||
        (months is Map && months.isNotEmpty);
    if (!hasObservation &&
        applications.any((app) => app.confirmed && app.appId != 'tft')) {
      return null;
    }
    return TftBalances(
      kind: tu == null ? TftCardKind.standalone : TftCardKind.tunion,
      tuFen: tu?.balanceFen,
      localFen: currency == null || currency == 'CNY' ? localFen : null,
      remainingTrips: _tripsAtRead(months, readAt),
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
