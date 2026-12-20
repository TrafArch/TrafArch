import '../../../protocols/octopus/octopus_balance.dart';
import '../../../protocols/octopus/octopus_balance_reader.dart';
import '../../transit_analysis/tunion_analysis_engine.dart';
import '../../transit_analysis/downloaded_bus_cycle_lookup.dart';
import '../../transit_analysis/cu_transaction_analysis.dart';
import '../../transit_analysis/tunion_analysis_models.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../../../platform/nfc/nfc_models.dart';
import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../../reference_data/data/tunion_knowledge_base.dart';
import '../../reference_data/data/tunion_bus_location.dart';
import '../../reference_data/domain/city_union_knowledge_base.dart';
import '../../reference_data/application/card_provider_resolver.dart';
import '../../../protocols/felica/felica.dart';
import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/local/local_card_models.dart';
import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_process_parser.dart';
import 'card_read_outcome.dart';
import '../../../shared/domain/remote_card_use.dart';
import '../../trips/suica_trip_presenter.dart';
import '../../archive/domain/card_types.dart';
import '../../trips/shanghai_mirrored_records.dart';

/// Immutable display projection, rebuilt once when an attempt completes.
/// Original protocol data remains available independently of derived trips.
class ScanPresentation {
  ScanPresentation(
    this.outcome,
    KnowledgeBase knowledge, {
    NfcScanResult? tag,
    this.busSupplements = const {},
    this.busSupplementIdentity,
  }) : knowledge = knowledge,
       parsedCard = outcome is TransitReadOutcome ? outcome.card : null,
       cardProviders = CardProviderResolver(knowledge.cardProviders)
           .resolve(tag) {
    final card = parsedCard;
    cityUnionTransactions = analyzeCuTransactions(
      card?.cityUnionFiles ?? const [],
      knowledge,
    );
    if (card != null && CardParserIds.isTUnionFamily(card.parserId)) {
      final engine = AnalysisEngine(knowledge, busSupplements: busSupplements);
      final identity = engine.identifier.identify(card.info);
      final mirrors = partitionShanghaiMirroredRecords(
        wallet: MirroredWallet.identify(
          parserId: card.parserId,
          applicationId: card.selectedAidHex,
          issuerCityCode: identity.cityCode ?? card.info.cityCode,
          displayCardType: CardTypes.regionalTunionType(
            card.info.applicationSerial,
          ),
        ),
        tunionTransactions: card.transactions,
        cityUnionTransactions: cityUnionTransactions,
      );
      analysis = engine.analyze(
        card,
        identity: identity,
        walletMirrors: mirrors.walletMirrors,
      );
    } else {
      analysis = null;
    }
    railTransitRecord = _deriveRail();
    busTransitRecord = _deriveBus();
    suicaTrips = List.unmodifiable(
      felicaResult?.cardProductType == FelicaCardType.suica
          ? presentSuicaTrips(
              felicaResult!.transactions,
              stations: knowledge.suicaStations,
            )
          : const <SuicaTripPresentation>[],
    );
  }
  final CardReadOutcome outcome;
  final KnowledgeBase knowledge;
  final Map<TUnionTripRecord, TunionBusLocation> busSupplements;
  final DownloadedBusCaptureIdentity? busSupplementIdentity;
  final ParsedCard? parsedCard;
  final CardProviderInfo cardProviders;
  late final CardAnalysisResult? analysis;
  late final List<CuTransactionView> cityUnionTransactions;
  late final TransitRecord? railTransitRecord;
  late final BusTransitRecord? busTransitRecord;
  late final List<SuicaTripPresentation> suicaTrips;
  TUnionCardInfo? get cardInfo => parsedCard?.info;
  List<TUnionTransaction> get transactions =>
      parsedCard?.transactions ?? const [];
  List<TUnionProcessRecord> get transitProcessRecords =>
      parsedCard?.transitProcessRecords ?? const [];
  List<TUnionTripRecord> get cycleProcessTrips => [
    for (final r in transitProcessRecords)
      if (r.sfi == 0x1E && !r.isBlank && r.trip != null) r.trip!,
  ];
  bool get tunionDetected => CardParserIds.isTUnionFamily(parsedCard?.parserId);
  bool get cityUnionDetected => parsedCard?.parserId == CardParserIds.cityUnion;
  bool get dualApplicationDetected => parsedCard?.dualApplication ?? false;
  List<CityUnionFileView> get cityUnionFiles =>
      parsedCard?.cityUnionFiles ?? const [];
  ReadResult? get localReadResult => parsedCard?.localCard;
  FelicaScanResult? get felicaResult => switch (outcome) {
    FelicaReadOutcome(:final card) => card,
    TransitReadOutcome(:final felica) => felica,
    _ => null,
  };

  /// 本次会话逐应用探测证据（一芯多应用卡各应用并列保留）。
  List<ApplicationEvidence> get applications => switch (outcome) {
    TransitReadOutcome(:final applications) => applications,
    UnsupportedReadOutcome(:final applications) => applications,
    FelicaReadOutcome(:final applications) => applications,
  };
  CjT331PublicInfo? get cityUnionPublicInfo {
    for (final file in cityUnionFiles) {
      if (file is CjT331PublicInfo) return file;
    }
    return null;
  }

  CityUnionCardInfo? get cityUnionCard => knowledge.cityUnionCards.resolveCard(
    cityCode: cityUnionPublicInfo?.cityCode,
    rawHex: cityUnionPublicInfo?.rawHex.replaceAll(' ', ''),
  );

  /// Currency of the primary application's raw monetary observations.
  Currency get cardCurrency {
    if (parsedCard == null) {
      final product = felicaResult?.cardProductType;
      if (product?.isOctopusFamily == true) return Currency.hkd;
      if (product == FelicaCardType.suica) return Currency.jpy;
    }
    return analysis?.currency ??
        Currency.fromCode(localReadResult?.info.currencyCode);
  }

  /// The Hong Kong account and the mainland TU observation use different units.
  Currency get accountCurrency =>
      felicaResult?.cardProductType.isOctopusFamily == true ||
          balanceInterpretation?.isOctopusTunion == true
      ? Currency.hkd
      : cardCurrency;

  FelicaScanResult? get octopusSystem {
    final card = felicaResult;
    if (card == null) return null;
    final system = card.systemResults[0x8008] ?? card;
    return system.cardProductType.isOctopusFamily &&
            system.systemCodes.contains(0x8008)
        ? system
        : null;
  }

  OctopusBalanceResult? get octopusBalance {
    final system = octopusSystem;
    final idm = system?.idm?.replaceAll(' ', '').toUpperCase();
    if (system == null ||
        idm == null ||
        !OctopusBalanceReader.isValidIdm(idm)) {
      return null;
    }
    final wallet = system.wallets
        .where(
          (w) => w.kind == FelicaWalletKind.octopusHkd && w.currency == 'HKD',
        )
        .singleOrNull;
    final purse = wallet?.octopusPurseValue;
    if (purse == null) return null;
    return OctopusBalanceResult(
      purseValue:
          purse.issueType == OctopusIssueType.unknown &&
              balanceInterpretation?.isOctopusTunion == true
          ? purse.withIssueType(OctopusIssueType.sold)
          : purse,
      idmHex: idm,
      readAt: system.scannedAt,
    );
  }

  BalanceInterpretation? get balanceInterpretation => parsedCard == null
      ? null
      : BalanceInterpretation.fromParsedCard(
          parsedCard!,
          metadataCurrency: cardCurrency.code,
        );
  String? get cardCityCode => cityUnionDetected
      ? cityUnionPublicInfo?.cityCode
      : analysis?.identity.cityCode ?? parsedCard?.info.cityCode;
  bool isRemoteUse(String? code) => isRemoteCardUse(cardCityCode, code);

  TransitRecord? _deriveRail() {
    TUnionProcessRecord? whole;
    for (final r in transitProcessRecords) {
      if (r.sfi != 0x1A) continue;
      if (r.recordNumber == 1) return r.isBlank ? null : r.railTransit;
      if (r.recordNumber == 0) whole = r;
    }
    return whole == null
        ? null
        : const TUnionProcessParser().parseRailTransit(1, whole.raw);
  }

  BusTransitRecord? _deriveBus() {
    for (final r in transitProcessRecords) {
      if (r.sfi == 0x1A && r.recordNumber == 2) {
        return r.isBlank ? null : r.busTransit;
      }
    }
    return null;
  }
}
