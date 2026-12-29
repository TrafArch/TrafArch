import '../../../protocols/transit/card_parser.dart';
import '../../../shared/diagnostics/raw_data_category.dart';
import '../domain/card_read_outcome.dart';
import 'response_diagnostic_capture.dart';
import 'src/diagnostic_fields.dart';

/// Uses already-read fields only. NFC UID/IDm never masquerades as a card number.
Map<String, Object?> captureCardInfo(
  CardReadOutcome result, {
  bool includeApplications = true,
}) => switch (result) {
  TransitReadOutcome(:final card, :final applications) => {
    'cardNumber': diagnosticCardNumber(card),
    'applicationSerialRaw': card.info.applicationSerial,
    'cardName': card.parserName,
    'cardType': card.parserId,
    'cardKindRaw': card.info.cardKind,
    'cardTypeRaw': card.info.cardTypeId,
    'parserId': card.parserId,
    'parserName': card.parserName,
    'selectedAid': card.selectedAidHex,
    'dualApplication': card.dualApplication,
    if (includeApplications)
      'applications': [
        for (final application in applications) application.toJson(),
      ],
    'identificationState': 'parser',
  },
  FelicaReadOutcome(:final card, :final applications) => {
    if (includeApplications && applications.isNotEmpty)
      'applications': [for (final app in applications) app.toJson()],
    'cardNumber': null,
    'idm': card.idm,
    if (card.amusementIc case final data?) ...{
      'accessCode': data.accessCode,
      'issuer': data.issuer,
    },
    'cardName': card.displayName,
    'cardType': card.cardType,
    'productType': card.cardProductType.name,
    'identificationState': 'parser',
  },
  UnsupportedReadOutcome(:final applications) => {
    'cardNumber': null,
    'cardName': null,
    'cardType': null,
    'identificationState': 'unknown',
    if (includeApplications && applications.isNotEmpty)
      'applications': [for (final app in applications) app.toJson()],
  },
};

Iterable<Map<String, Object?>> captureProcessRecords(ParsedCard card) sync* {
  for (final record in card.transitProcessRecords) {
    final category = classifyProcessRecord(record.sfi, record.recordNumber);
    yield {
      'application': 'transit',
      'parserId': card.parserId,
      'selectedAid': card.selectedAidHex,
      'sfi': record.sfi,
      'sfiHex': '0x${record.sfi.toRadixString(16).toUpperCase()}',
      'recordNumber': record.recordNumber,
      'recordNumberIsReliable': record.recordNumberIsReliable,
      'recordName': record.recordName,
      'category': category.name,
      'categoryLabel': category.label,
      'raw': record.raw,
      'rawHex': record.rawHex,
      'isBlank': record.isBlank,
      'isDecoded': record.isDecoded,
      'fields': record.isDecoded ? processFields(record) : null,
    };
  }
}
