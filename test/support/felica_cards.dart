import 'package:transit_card_analyzer/protocols/felica/felica.dart';

import 'felica_frames.dart';

FelicaCardContext felicaContext(
  List<int> systemCodes, {
  FelicaProtocol? protocol,
}) => FelicaCardContext(
  idm: '012E3A4B5C6D7E8F',
  idmBytes: sampleIdm,
  systemCodes: systemCodes,
  protocol: protocol ?? FelicaProtocol((_) async => const []),
);

FelicaTransaction parseSuicaBlock(List<int> bytes, {int block = 0}) =>
    const SuicaRecordParser()
        .parseBlock(blockNumber: block, bytes: bytes)
        .toTransaction();

/// 2025-10-20, ¥900 remaining, sequence 2. Bytes 6–9 depend on the operation.
FelicaTransaction suicaSample({
  int terminal = 0x16,
  int process = 1,
  List<int> date = const [0x33, 0x54],
  List<int> details = const [1, 1, 1, 3],
}) => parseSuicaBlock([
  terminal, process, 0, 0, // terminal and operation
  ...date, ...details,
  0x84, 3, 0, 0, 2, 0, // balance, sequence and region
]);

FelicaScanResult suicaScan([List<FelicaTransaction> transactions = const []]) =>
    FelicaScanResult(
      cardType: 'suica',
      displayName: 'Suica',
      cardProductType: FelicaCardType.suica,
      scannedAt: DateTime(2025, 10, 20),
      transactions: transactions,
    );
