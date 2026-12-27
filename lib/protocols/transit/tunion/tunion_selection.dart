import '../local/apdu_exchange.dart';

/// TU wallet and cash SELECT keep their respective continuation policies.
/// Only a rejection of SELECT itself justifies resending it without Le.
Future<ApduExchangeResult> selectTUnionFile(
  ApduExchange apdu,
  List<int> command, {
  bool walletListed = false,
  ExchangePolicy policy = const ExchangePolicy(correctContinuationLe: true),
}) async {
  final result = await apdu.exchange(command, policy: policy);
  final status = result.response?.statusWord;
  if (result.command.apduCase == ApduCase.case4Short &&
      result.frames.last.command[1] == 0xA4 &&
      (status == 0x6700 ||
          status == 0x6A86 ||
          (walletListed && status == 0x6A82))) {
    return apdu.exchange(
      command.sublist(0, command.length - 1),
      policy: policy,
    );
  }
  return result;
}
