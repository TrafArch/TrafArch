import '../../../../protocols/felica/models/felica_models.dart';
import '../../../../protocols/transit/card_parser.dart';
import '../../../../protocols/transit/local/local_card_models.dart';

String? diagnosticCardNumber(ParsedCard card) =>
    CardParserIds.isTUnionFamily(card.parserId)
    ? card.info.displayCardNumber
    : card.localCard?.info.displayCardNumber ??
          card.localCard?.info.cardNumber ??
          card.info.displayCardNumber;

Map<String, Object?> localBalanceFields(ReadResult wallet) => {
  'balanceMinorUnits': wallet.info.observedBalance,
  'currency': wallet.info.currencyCode,
};

/// Only final parser records carry wallet-wide metadata. A physical response
/// exposes the fields of its matched blocks, not unrelated parser context.
Map<String, Object?> felicaTransactionFields(
  FelicaTransaction tx, {
  required bool parserRecord,
}) => {
  'sequence': tx.sequence,
  'time': tx.time?.toIso8601String(),
  'amountMinorUnits': tx.amountMinorUnits,
  'currency': tx.currency,
  if (parserRecord) 'walletKind': tx.walletKind.name,
  'type': tx.type,
  'locationCode': tx.locationCode,
  if (parserRecord) 'rawHex': tx.rawHex,
  if (parserRecord) 'decoded': tx.decoded,
  'amountIsBalance': tx.amountIsBalance,
  if (tx.suica != null) 'suica': tx.suica!.toJson(),
  if (parserRecord) 'crossBorder': tx.crossBorder,
  if (parserRecord) 'note': tx.note,
};
