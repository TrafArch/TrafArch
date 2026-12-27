import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/city_union/city_union_reader.dart';
import '../../../protocols/transit/local/apdu_exchange.dart';
import '../../../protocols/transit/local/local_card_models.dart';
import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../../../protocols/transit/tunion/tunion_cash_log.dart';
import '../../../protocols/transit/tunion/tunion_reader.dart';
import '../../../protocols/transport/transport_failure.dart';

/// The card, protocol records and probe status all belong to one selected AID.
class TransitWalletRead {
  TransitWalletRead._({
    required this.evidence,
    required this.card,
    required this.readResult,
  });

  final ApplicationEvidence evidence;
  final ParsedCard? card;
  final ReadResult readResult;
}

class TuCuWalletScanResult {
  const TuCuWalletScanResult({
    required this.cu,
    required this.tu,
    required this.cash,
  });
  final TransitWalletRead tu;
  final TransitWalletRead cu;
  final ApplicationEvidence cash;
}

/// A card may return its directory only on the first SELECT MF of a scan.
/// Remember public transit AIDs, never the directory or unrelated entries.
class TransitDirectoryHints {
  bool _walletListed = false;

  void observe(ApduExchangeResult result) {
    if (_walletListed || !result.isSuccess) return;
    if (result.command.bytes
        case [0, 0xA4, 0, 0, 2, 0x3F, 0] || [0, 0xA4, 0, 0, 2, 0x3F, 0, _]) {
      _walletListed = CommonUnitTu.directoryListsWallet(result.response!.data);
    }
  }
}

class TuCuWalletScan {
  TuCuWalletScan(this.apdu, {this.onStage, this.directory});

  final ApduExchange apdu;
  final void Function(String stage)? onStage;
  final TransitDirectoryHints? directory;

  Future<TuCuWalletScanResult> read() async {
    final tu = _WalletAttempt('tu', CommonUnitTu.moduleName);
    final cu = _WalletAttempt('cu', CommonUnitCu.moduleName);
    final cuReader = CommonUnitCu(apdu);
    onStage?.call(cu.name);
    cu.probed = true;
    try {
      cu.confirmed = await cuReader.select(cu.info, cu.records);
      if (cu.confirmed) {
        await cuReader.readSelectedWallet(readBalance: true);
      }
    } on Exception catch (error) {
      cu.error = error;
    }

    // Finish the wallet while its files are selected. Some chips cannot
    // return from electronic cash to MF, even when no directory was reported.
    if (cu.failure?.stopsSession != true) {
      final tuReader = CommonUnitTu(
        apdu,
        walletAdvertised:
            directory?._walletListed == true ||
            CommonUnitTu.directoryListsWallet(cuReader.directoryFci),
      );
      onStage?.call(tu.name);
      tu.probed = true;
      try {
        tu.confirmed = await tuReader.select(tu.info, tu.records);
        if (tu.confirmed) await tuReader.read(tu.info, tu.records);
      } on Exception catch (error) {
        tu.error = error;
      }
      tu.observations.addAll(tuReader.observations);
      tu.card = tuReader.parsedCard;
    }

    const cashName = '交通联合电子现金';
    var cash = const ApplicationEvidence(
      appId: 'tuCash',
      displayName: cashName,
    );
    if (tu.probed && tu.failure?.stopsSession != true) {
      onStage?.call('交通联合电子现金（消费日志）');
      final log = await TUnionCashLogReader(apdu).read();
      cash = log.confirmed
          ? ApplicationEvidence.succeeded(
              'tuCash',
              cashName,
              recordCount: log.records.length,
              readError: log.issue,
              transportFailure: log.transportFailure,
              payload: log,
            )
          : log.transportFailure != null
          ? ApplicationEvidence.failed(
              'tuCash',
              cashName,
              readError: log.issue,
              transportFailure: log.transportFailure,
            )
          : ApplicationEvidence.rejected('tuCash', cashName);
    }

    if (cu.confirmed) {
      final parsed = cuReader.resolveWallet(
        cu.info,
        cu.records,
        tuWallet: tu.card,
      );
      if (parsed != null &&
          (parsed.cityUnionFiles.isNotEmpty ||
              parsed.info.balanceFen != null)) {
        cu.card = parsed;
      }
      if (cuReader.balanceResponses.isNotEmpty) {
        cu.extras.slots['cu.balanceResponses'] = Map.of(
          cuReader.balanceResponses,
        );
        if (parsed?.info.balanceFen == null) {
          cu.notes.add(
            'CU 余额未确定，选择子原始响应：${cuReader.balanceResponses.entries.map((e) => '${e.key}=${e.value}').join('，')}',
          );
        }
      }
      if (cuReader.stalePublicFile) {
        cu.notes.add('CU 公共文件与同次 TU 身份一致，未认领钱包数据');
      }
    }
    cu.observations.addAll(cuReader.observations);
    return TuCuWalletScanResult(cu: cu.finish(), tu: tu.finish(), cash: cash);
  }
}

class _WalletAttempt {
  _WalletAttempt(this.id, this.name);

  final String id;
  final String name;
  final info = CardInfo();
  final records = <ApduRecord>[];
  final extras = CardExtras();
  final notes = <String>[];
  final observations = <String, String>{};
  bool probed = false;
  bool confirmed = false;
  ParsedCard? card;
  Object? error;

  TransportFailure? get failure => switch (error) {
    ApduTransportException(:final failure) => failure,
    TransportFailure e => e,
    _ => null,
  };

  TransitWalletRead finish() {
    if (card != null && info.observedBalance == null && notes.isEmpty) {
      notes.add('钱包余额未读取');
    }
    final state = switch ((probed, confirmed, card != null, error != null)) {
      (false, _, _, _) => ApplicationProbeState.notProbed,
      (_, false, _, false) => ApplicationProbeState.selectRejected,
      (_, _, false, true) => ApplicationProbeState.failed,
      (_, true, false, false) => ApplicationProbeState.confirmed,
      _ when error != null || notes.isNotEmpty => ApplicationProbeState.partial,
      _ => ApplicationProbeState.readSucceeded,
    };
    final read = ReadResult(
      info: info,
      records: List.unmodifiable(records),
      extras: extras,
      readError: error,
      transportFailure: failure,
    );
    return TransitWalletRead._(
      card: card,
      readResult: read,
      evidence: ApplicationEvidence(
        appId: id,
        displayName: name,
        state: state,
        probed: probed,
        confirmed: confirmed,
        readSucceeded: state == ApplicationProbeState.readSucceeded,
        cardNumber:
            card?.info.displayCardNumber ??
            (info.cardNumber.isEmpty ? null : info.cardNumber),
        balanceFen: info.observedBalance,
        records: read.records,
        recordCount: read.trips.length,
        notes: List.unmodifiable(notes),
        observations: Map.unmodifiable(observations),
        readError: error,
        transportFailure: failure,
        payload: card,
      ),
    );
  }
}
