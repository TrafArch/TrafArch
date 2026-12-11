import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/felica/felica.dart';
import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../../../protocols/transit/local/cards/shanghai_transit_union_models.dart';

sealed class CardReadOutcome {
  const CardReadOutcome();
}

final class TransitReadOutcome extends CardReadOutcome {
  const TransitReadOutcome(
    this.card, {
    this.shanghai,
    this.felica,
    this.applications = const [],
  });
  final ParsedCard card;
  final FelicaScanResult? felica;
  final ShanghaiTransitUnionResult? shanghai;

  /// 本次会话逐应用探测证据（TU/CU/地方钱包等并列）。
  final List<ApplicationEvidence> applications;
}

final class FelicaReadOutcome extends CardReadOutcome {
  const FelicaReadOutcome(this.card, {this.applications = const []});
  final List<ApplicationEvidence> applications;
  final FelicaScanResult card;
}

final class UnsupportedReadOutcome extends CardReadOutcome {
  const UnsupportedReadOutcome({this.applications = const []});
  final List<ApplicationEvidence> applications;
}
