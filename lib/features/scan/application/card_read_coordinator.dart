import '../../../platform/nfc/nfc_models.dart';
import '../../../platform/nfc/transport_failure_mapper.dart';
import '../../../protocols/felica/felica.dart';
import '../../../protocols/octopus/octopus_balance.dart';
import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../domain/card_read_outcome.dart';
import 'local_card_parser.dart';
import 'local_card_reader.dart' show IsoDepScan;

/// All application probes share one user-initiated read. Android may discover
/// NFC-F and ISO-DEP as separate tags even while the same card stays in place.
class CardReadCoordinator {
  const CardReadCoordinator();

  Future<CardReadOutcome> read(
    NfcScanResult tag, {
    required Future<List<int>> Function(List<int>) apdu,
    required Future<List<int>> Function(List<int>) felica,
    required void Function(String) onStage,
    required void Function(int) onProgress,
    Future<NfcScanResult?> Function(NfcProbeRadio)? selectRadio,
  }) async {
    if (mapNfcConnectionFailure(tag) case final failure?) throw failure;

    Future<FelicaScanResult> readF(
      NfcScanResult active, {
      bool companion = false,
    }) {
      final system = _discoverySystem(active);
      onStage(companion || system == 0x8008 ? '八达通 FeliCa' : 'FeliCa');
      return FelicaReader(
        felica,
        onStage: onStage,
        onProgress: onProgress,
      ).read(preferredSystemCode: companion ? 0x8008 : system);
    }

    Future<IsoDepScan> readA() =>
        LocalCardParser(apdu, onStage: onStage, onProgress: onProgress).scan();

    FelicaScanResult? fCard;
    IsoDepScan? aScan;
    // Check the starting side before changing radios. We can only use
    // a second result when both sides satisfy these same binding rules.
    final sameDiscovery = tag.isoDepConnected && tag.felicaConnected;
    late final canBindA = _canBindIsoDep(aScan);
    // A lost tag can be reacquired after a purse failure. Cancellation or a
    // stale session ends the attempt, including any pending UID recheck.
    late final stoppedF = _endsAttempt(
      fCard?.frames.lastOrNull?.transportFailure,
    );
    late final canBindF =
        !stoppedF && _canBindFelica(fCard, sameDiscovery: sameDiscovery);
    late final firstIdentity = _radioIdentity(tag);
    if (tag.felicaConnected) {
      fCard = await readF(tag);
      if (tag.isoDepConnected && !stoppedF) {
        aScan = await readA();
      } else if (selectRadio != null && canBindF && firstIdentity != null) {
        onStage('探测 ISO-DEP 应用');
        if ((await selectRadio(NfcProbeRadio.isoDep))?.isoDepConnected ==
            true) {
          aScan = await readA();
        }
      }
    } else if (tag.isoDepConnected) {
      // Read the first live connection before switching so a random UID, card
      // removal or absent second interface cannot erase the first result.
      aScan = await readA();
      if (selectRadio != null &&
          aScan.terminalError == null &&
          canBindA &&
          firstIdentity != null) {
        onStage('八达通 FeliCa');
        final next = await selectRadio(NfcProbeRadio.nfcF);
        if (next?.felicaConnected == true) {
          fCard = await readF(next!, companion: true);
        }
      }
    }
    var octopus = _octopusEvidence(fCard);
    final transit = aScan?.result;
    var paired = canBindF && canBindA;
    if (paired && selectRadio != null && !sameDiscovery) {
      // A Type F IDm and a Type A UID are different identifiers. Compare only
      // like with like after re-discovering the starting interface. A partial
      // ISO-DEP result can carry a valid serial even after cancellation.
      paired =
          !_endsAttempt(aScan?.result?.readResult.transportFailure) &&
          firstIdentity != null &&
          firstIdentity ==
              _radioIdentity(await selectRadio(firstIdentity.radio));
    }
    if (paired) {
      octopus = _octopusEvidence(
        fCard,
        binding: sameDiscovery
            ? '同一次标签发现提供 NFC-F 和 ISO-DEP 接口'
            : '双方产品档案均匹配全国通，首个接口（${tag.felicaConnected ? "NFC-F" : "ISO-DEP"}）再次发现时标识一致',
      );
    }
    if (fCard != null &&
        tag.felicaConnected &&
        !paired &&
        (!tag.isoDepConnected || transit == null)) {
      return FelicaReadOutcome(fCard, applications: [octopus]);
    }
    final apps = [
      // A failed directed probe can include a different card's IDm in its
      // error text. Keep the probe status, but only log its original frames.
      if (!paired && octopus.probed && (!sameDiscovery || octopus.confirmed))
        ApplicationEvidence(
          appId: 'octopus',
          displayName: '八达通 FeliCa',
          probed: true,
          state: octopus.confirmed
              ? ApplicationProbeState.partial
              : octopus.state,
          notes: const ['跨接口身份未确认'],
        )
      else
        octopus,
      ...?aScan?.applications,
    ];
    return transit == null
        ? UnsupportedReadOutcome(applications: apps)
        : TransitReadOutcome(
            transit.parsedCard,
            felica: paired ? fCard : null,
            applications: apps,
          );
  }

  static bool _endsAttempt(TransportFailure? failure) =>
      switch (failure?.kind) {
        TransportFailureKind.cancelled ||
        TransportFailureKind.staleSession => true,
        _ => false,
      };

  static bool _canBindIsoDep(IsoDepScan? scan) {
    final card = scan?.result?.parsedCard;
    return card != null &&
        BalanceInterpretation.fromParsedCard(card).isOctopusTunion;
  }

  static bool _canBindFelica(
    FelicaScanResult? card, {
    required bool sameDiscovery,
  }) {
    if (card == null || !card.cardProductType.isOctopusFamily) return false;
    final system = card.systemResults[FelicaKnownSystemCodes.octopus] ?? card;
    final profile = system.octopusPhysicalProfile;
    if (profile.conflictsWithChinaTUnion) return false;
    return system.cardProductType == FelicaCardType.octopusTUnion ||
        (system.cardProductType == FelicaCardType.octopus &&
            (sameDiscovery || profile == OctopusPhysicalProfile.chinaTUnion));
  }

  static int? _discoverySystem(NfcScanResult tag) {
    final raw = int.tryParse(
      tag.nfcFSystemCode?.replaceAll(' ', '') ?? '',
      radix: 16,
    );
    // A reported 08 80 is only a hint. Recognition still requires the card's
    // Polling response to confirm the requested over-the-air system 80 08.
    return raw == 0x0880 ? 0x8008 : raw;
  }

  static ({NfcProbeRadio radio, String uid})? _radioIdentity(
    NfcScanResult? tag,
  ) {
    // Directed discovery must identify exactly the starting interface.
    if (tag == null || tag.isoDepConnected == tag.felicaConnected) return null;
    final uid = tag.uid.replaceAll(' ', '').toUpperCase();
    // Repeated placeholder bytes are not evidence of the same physical tag.
    if ((tag.felicaConnected && uid.length != 16) ||
        !RegExp(r'^(?:[0-9A-F]{2})+$').hasMatch(uid) ||
        RegExp(r'^(?:0+|F+)$').hasMatch(uid)) {
      return null;
    }
    return (
      radio: tag.felicaConnected ? NfcProbeRadio.nfcF : NfcProbeRadio.isoDep,
      uid: uid,
    );
  }

  static ApplicationEvidence _octopusEvidence(
    FelicaScanResult? card, {
    String? binding,
  }) {
    const name = '八达通 FeliCa';
    final system = card != null && card.systemResults.isNotEmpty
        ? card.systemResults[FelicaKnownSystemCodes.octopus]
        : card;
    if (system == null ||
        !system.frames.any(
          (frame) => frame.pollingSystemCode == FelicaKnownSystemCodes.octopus,
        )) {
      return const ApplicationEvidence(appId: 'octopus', displayName: name);
    }
    final confirmed = system.cardProductType.isOctopusFamily;
    final wallet = system.wallets
        .where((w) => w.kind == FelicaWalletKind.octopusHkd)
        .firstOrNull;
    final read = confirmed && wallet?.octopusPurseValue != null;
    return ApplicationEvidence(
      appId: 'octopus',
      displayName: name,
      state: read
          ? ApplicationProbeState.readSucceeded
          : confirmed
          ? ApplicationProbeState.partial
          : system.state.isFailure
          ? ApplicationProbeState.failed
          : ApplicationProbeState.selectRejected,
      probed: true,
      confirmed: confirmed,
      readSucceeded: read,
      observations: {
        '跨接口核对': ?binding,
        if (confirmed) 'systemCode': '8008',
        if (read) 'currency': 'HKD',
      },
      readError: system.statuses
          .where((s) => s.state.isFailure)
          .firstOrNull
          ?.message,
    );
  }
}
