import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_trip_matcher.dart';

/// Display evidence is accepted only for a single candidate that no other
/// unambiguous source selected. Count repeated observations before deduping.
/// Wallet balances use the stricter rule that counts *all* candidates.
Map<S, T> uniqueJourneyLinks<S extends Object, T extends Object>(
  Iterable<S> sources,
  Iterable<T> Function(S) candidates,
) {
  final links = <S, T>{};
  final uses = <T, int>{};
  for (final source in sources) {
    final match = candidates(source).singleOrNull;
    if (match == null) continue;
    links[source] = match;
    uses[match] = (uses[match] ?? 0) + 1;
  }
  return links..removeWhere((_, target) => uses[target] != 1);
}

/// Always take one physical side of the application record. In particular
/// a bus fare belongs to the exit even when the entrance is the only event.
extension ApplicationSideFields on TunionApplicationSide {
  String? get cityCode => rail != null
      ? (isEntry ? rail!.entryCityCode : rail!.exitCityCode)
      : (isEntry ? bus?.entryCityCode : bus?.exitCityCode);

  int? get amountFen => rail != null
      ? (isEntry ? rail!.entryAmountFen : rail!.exitAmountFen)
      : isEntry
      ? null
      : bus?.transactionAmountFen;

  String? get railStation =>
      isEntry ? rail?.entryStationId : rail?.exitStationId;
  int? get railLine => isEntry ? rail?.entryLineCode : rail?.exitLineCode;
  String? get busStation =>
      isEntry ? bus?.entryStationCode : bus?.exitStationCode;
  String? get busLine => isEntry ? bus?.entryLineCode : bus?.exitLineCode;
  String? get busOperator =>
      isEntry ? bus?.entryOperatorCode : bus?.exitOperatorCode;

  bool matchesCycle(TUnionTripRecord cycle) => matchesTunionJourneySide(
    isEntry: isEntry,
    isRail: rail != null,
    time: time,
    cityCode: cityCode,
    terminalId: terminal,
    amountFen: amountFen,
    stationId: railStation,
    lineCode: railLine,
    agencyId: isEntry ? rail?.entryAgencyId : rail?.exitAgencyId,
    cycle: cycle,
  );
}
