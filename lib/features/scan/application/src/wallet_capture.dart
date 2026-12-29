import '../../../../protocols/transit/local/apdu_exchange.dart';
import '../../../../protocols/transit/local/local_card_models.dart';
import '../../../../protocols/transit/multiapp/application_evidence.dart';
import '../../../../protocols/transport/transport_failure.dart';

/// One application's scratch data. Freeze its own records and preserve both
/// the original issue and its transport cause before projecting any wallet.
class WalletCapture {
  final info = CardInfo();
  final records = <ApduRecord>[];
  final extras = CardExtras();
  Object? error;
  TransportFailure? failure;

  void fail(Exception issue) {
    error = issue;
    failure = switch (issue) {
      ApduTransportException(:final failure) => failure,
      TransportFailure() => issue,
      _ => null,
    };
  }

  ReadResult snapshot() => ReadResult(
    info: info,
    records: List.unmodifiable(records),
    extras: extras,
    readError: error,
    transportFailure: failure,
  );

  ApplicationEvidence succeeded(
    String id,
    String name, {
    required String? cardNumber,
    int? recordCount,
    Map<String, String> observations = const {},
  }) {
    final result = snapshot();
    return ApplicationEvidence.succeeded(
      id,
      name,
      cardNumber: cardNumber,
      balanceFen: info.observedBalance,
      records: result.records,
      recordCount: recordCount ?? result.trips.length,
      payload: result,
      observations: observations,
      readError: error,
      transportFailure: failure,
    );
  }
}
