import '../../../protocols/transit/local/cards/macau_pass_card.dart';
import '../../../protocols/transit/local/local_card_models.dart';

Map<String, Object?> macauTransactionFields(ApduRecord row) => {
  'recordNumber': row.recordNumber,
  'fileSelector': row.fileSelector,
  'sequence': row.statusCode,
  'typeCode': row.posType,
  'balanceDelta': MacauPassCard.amountMinor(row),
  'currency': 'MOP',
  'terminalHex': row.terminalHex,
  'time': row.timestamp.millisecondsSinceEpoch == 0
      ? null
      : row.timestamp.toUtc().toIso8601String(),
  'raw': row.rawBody,
};

Map<String, Object?> macauBalanceFields(ReadResult wallet) => {
  'balanceMinorUnits': wallet.info.observedBalance,
  'currency': 'MOP',
  'rawHex':
      wallet.extras.slots['macau.balanceUnitsHex'] ??
      wallet.extras.slots['macau.invalidBalanceHex'],
};

Map<String, Object?> macauInfoFields(ReadResult wallet) => {
  'cardKind': wallet.info.cardKindLabel,
  if (wallet.info.issuerCode.isNotEmpty) 'issuerCode': wallet.info.issuerCode,
  'applicationVersion': wallet.extras.slots['macau.versionHex'],
  'applicationSerialRaw': wallet.extras.slots['macau.applicationSerialHex'],
  'issueDate': wallet.info.issueDate?.toIso8601String(),
  'expiryDate': wallet.info.expiryDate?.toIso8601String(),
  'rawInfo': wallet.info.rawInfo,
};
