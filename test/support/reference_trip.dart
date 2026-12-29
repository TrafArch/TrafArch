import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

/// Synthetic 0x18 paired with at most one independently supplied process record.
ParsedCard referenceCard(
  String parser,
  DateTime time, {
  TUnionCardInfo info = const TUnionCardInfo(cityCode: '3910'),
  String terminal = '000000000001',
  int amountFen = 100,
  TUnionProcessRecord? process,
}) => ParsedCard(
  parserName: parser,
  selectedAidHex: 'A000000632010105',
  info: info,
  transactions: [
    TUnionTransaction(
      sequence: 1,
      overdraftLimitFen: 0,
      amountFen: amountFen,
      rawType: 9,
      terminalId: terminal,
      time: time,
    ),
  ],
  transitProcessRecords: process == null ? const [] : [process],
);

/// The acquiring city and full process terminal can differ from the wallet data.
ParsedCard referenceCycle(
  String parser,
  DateTime time, {
  required String city,
  required String field,
  required int app,
  String terminal = '0000000000000001',
  String walletTerminal = '000000000001',
  String recordName = 'synthetic 1E',
  TUnionCardInfo info = const TUnionCardInfo(cityCode: '3910'),
}) => referenceCard(
  parser,
  time,
  info: info,
  terminal: walletTerminal,
  process: TUnionProcessRecord(
    sfi: 0x1E,
    recordNumber: 1,
    recordName: recordName,
    raw: const [],
    trip: TUnionTripRecord(
      typeCode: 6,
      terminalId: terminal,
      appTypeCode: app,
      lineStationCode: field,
      amountFen: 100,
      balanceFen: 10000,
      time: time,
      cityCode: city,
    ),
  ),
);
