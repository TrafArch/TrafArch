import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_file_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';

/// A new CU transaction each time. The caller supplies the frozen lookup.
CuTransactionView capturedCuConsumption({
  required int sfi,
  required int recordNumber,
  required int? carrier,
  required ReferenceMatch<StationCodeEntry> location,
}) => CuTransactionView(
  record: CityUnionFileParser.parseWalletRecord(
    sfi,
    [
      0, 1, // sequence
      0, 0, 0, // reserved
      0, 0, 0, 1, // amount
      6, // transaction type
      0x20, 0, 0x11, 0x0A, 1, 0, // terminal
      0x20, 0x24, 9, 0x20, // date
      0x12, 0, 0, // time
    ],
    kind: CityUnionTransactionKind.foreignConsumption,
    recordNumber: recordNumber,
  ),
  transactionTime: DateTime.utc(2024, 9, 20, 4),
  regionCode: '2000',
  carrier: carrier,
  location: location,
);

SavedCard savedCardFixture({
  String id = 'card-1',
  String cardType = CardTypes.chinaTunion,
  String? officialName = '福路通·榕城通',
  String? customName,
  String? issuerName = '示例运营方',
  String? cityName = '福州市',
  String? cardNumber = '3105060012345678900',
  int? balanceFen,
  String? currencyCode,
  int? transactionCount,
  String? sessionDataJson,
  int? lastReadAt = 1000,
}) => SavedCard(
  id: id,
  cardFingerprint: 'tunion:1:2',
  cardType: cardType,
  officialName: officialName,
  customName: customName,
  issuerName: issuerName,
  cityName: cityName,
  identificationSource: CardIdentificationSources.cardCatalog,
  identificationConfidence: 0.85,
  cardNumber: cardNumber,
  balanceFen: balanceFen,
  currencyCode: currencyCode,
  transactionCount: transactionCount,
  sessionDataJson: sessionDataJson,
  cardImagePath: null,
  lastReadAt: lastReadAt,
  createdAt: 900,
  updatedAt: 1000,
);
