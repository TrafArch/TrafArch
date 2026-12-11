import '../../../protocols/felica/models/felica_capture.dart';
import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/local/local_card_models.dart';
import '../domain/card_read_outcome.dart';
import 'macau_diagnostic_fields.dart';

/// Freeze the parser's final result at read time. These records also cover
/// fields which have no unique physical response (summaries and partial reads).
Iterable<Map<String, Object?>> captureParserRecords(
  CardReadOutcome outcome,
) sync* {
  switch (outcome) {
    case TransitReadOutcome(:final card, :final applications, :final felica):
      if (felica != null) {
        yield* captureParserRecords(FelicaReadOutcome(felica));
      }
      final parser = card.parserId;
      yield _record(parser, 'identity', {
        'parserName': card.parserName,
        'selectedAid': card.selectedAidHex,
        'cardNumber': CardParserIds.isTUnionFamily(card.parserId)
            ? card.info.displayCardNumber
            : card.localCard?.info.displayCardNumber ??
                  card.localCard?.info.cardNumber ??
                  card.info.displayCardNumber,
        'applicationSerialRaw': card.info.applicationSerial,
        'issuerId': card.info.issuerId,
        'cardTypeId': card.info.cardTypeId,
        'cityCode': card.info.cityCode,
        'effectiveDate': card.info.effectiveDate?.toIso8601String(),
        'expireDate': card.info.expireDate?.toIso8601String(),
        'dualApplication': card.dualApplication,
      });
      yield _record(parser, 'balance', {
        'balanceFen': card.info.balanceFen,
        'overdraftQueryRawHex': card.info.overdraftQueryRawHex,
        'transactionFileObserved': card.transactionFileObserved,
      });
      for (final tx in card.transactions) {
        yield _record(parser, 'transactions', {
          'recordNumber': tx.recordNumber,
          'sequence': tx.sequence,
          'amountFen': tx.amountFen,
          'overdraftLimitFen': tx.overdraftLimitFen,
          'typeCode': tx.rawType,
          'typeName': tx.typeName,
          'terminalId': tx.terminalId,
          'time': tx.time.toIso8601String(),
          'rawHex': tx.rawHex,
        });
      }
      final macauEvidence = applications
          .where((app) => app.appId == 'macau' && app.confirmed)
          .firstOrNull
          ?.payload;
      final macau = macauEvidence is ReadResult
          ? macauEvidence
          : applications.isEmpty && card.localCard?.info.isMacauPass == true
          ? card.localCard
          : null;
      if (macau != null) {
        yield _record('macau', 'localCardInfo', macauInfoFields(macau));
        yield _record('macau', 'balance', macauBalanceFields(macau));
        for (final row in macau.records) {
          yield _record('macau', 'localRecords', macauTransactionFields(row));
        }
      }
      if (card.localCard case final local? when !local.info.isMacauPass) {
        yield _record(parser, 'localCardInfo', {
          'issuerCode': local.info.issuerCode,
          'issuerCode2': local.info.issuerCode2,
          'cityCode': local.info.cityCode,
          'cardKind': local.info.cardKindLabel,
          'cardTypeCode': local.info.cardTypeCode,
          'subtypeCode': local.info.subtypeCode,
          'issueDate': local.info.issueDate?.toIso8601String(),
          'startDate': ?local.info.startDate?.toIso8601String(),
          'expiryDate': local.info.expiryDate?.toIso8601String(),
          'rawInfo': local.info.rawInfo,
          'displayCardNumber': ?local.info.displayCardNumber,
          'remainingTrips': ?local.info.observedRemainingTrips,
        });
        yield _record(parser, 'balance', {
          'balanceMinorUnits': local.info.observedBalance,
          'currency': local.info.currencyCode,
        });
        for (final r in local.records) {
          yield _record(parser, 'localRecords', {
            'commandHex': r.commandHex,
            'recordNumber': r.recordNumber,
            'fileSelector': r.fileSelector,
            'directory': ?r.directory,
            'type': r.type,
            'typeCode': r.posType,
            if (r.tripDelta == null && r.type == 2)
              'balanceDelta': r.balanceDelta,
            'tripDelta': ?r.tripDelta,
            if (!local.info.isSuzhou && !local.info.isTFT)
              'balanceAfter': ?r.observedBalanceAfter,
            'terminalHex': r.terminalHex,
            'time': r.timestamp.millisecondsSinceEpoch == 0
                ? null
                : r.timestamp.toIso8601String(),
            'cityCode': r.cityCode,
            'raw': r.rawBody ?? r.response,
            'hasError': r.hasError,
          });
        }
      }
      // A dual-application card has a separate CU parser and wallet.
      if (parser != CardParserIds.cityUnion &&
          (card.cityUnionFiles.isNotEmpty || card.dualApplication)) {
        yield _record(CardParserIds.cityUnion, 'balance', {
          'balanceFen': card.cityUnionBalanceFen,
          'selectedAid': 'A00000000386980701',
        });
      }
      for (final file in card.cityUnionFiles) {
        yield _record(CardParserIds.cityUnion, 'files', file.toJson());
      }
    case FelicaReadOutcome(:final card):
      final parser = 'felica.${card.cardProductType.name}';
      for (final entry in card.systemResults.entries) {
        yield _record(
          'felica.${entry.value.cardProductType.name}',
          'systemResult',
          {
            'systemCode': entry.key,
            ...captureFelicaResult(entry.value, includeFrames: true),
          },
        );
      }
      yield _record(parser, 'identity', {
        'cardType': card.cardType,
        'displayName': card.displayName,
        'idm': card.idm,
        'systemCodes': card.systemCodes,
        'state': card.state.name,
        'transitCapability': card.transitCapability,
      });
      if (card.amusementIc case final data?) {
        yield _record(parser, 'amusementIc', data.toJson());
      }
      for (final wallet in card.wallets) {
        yield _record(parser, 'wallets', {
          'walletId': wallet.walletId,
          'kind': wallet.kind.name,
          'name': wallet.name,
          'balanceMinorUnits': wallet.balanceVerified
              ? wallet.balanceMinorUnits
              : null,
          'currency': wallet.currency,
          'fractionDigits': wallet.fractionDigits,
          'readState': wallet.readState.name,
          'note': wallet.note,
          'errorMessage': wallet.errorMessage,
        });
      }
      for (final tx in card.transactions) {
        yield _record(parser, 'transactions', {
          'sequence': tx.sequence,
          'time': tx.time?.toIso8601String(),
          'amountMinorUnits': tx.amountMinorUnits,
          'currency': tx.currency,
          'walletKind': tx.walletKind.name,
          'type': tx.type,
          'locationCode': tx.locationCode,
          'rawHex': tx.rawHex,
          'decoded': tx.decoded,
          'amountIsBalance': tx.amountIsBalance,
          if (tx.suica != null) 'suica': tx.suica!.toJson(),
          'crossBorder': tx.crossBorder,
          'note': tx.note,
        });
      }
      for (final status in card.statuses) {
        yield _record(parser, 'readStatus', {
          'stage': status.stage,
          'state': status.state.name,
          'message': status.message,
          'rawResponse': status.rawResponse,
        });
      }
      for (final block in card.rawBlocks) {
        yield _record(parser, 'rawBlocks', {
          'label': block.label,
          'raw': block.bytes,
          'error': block.error,
        });
      }
    case UnsupportedReadOutcome():
      break;
  }
}

Map<String, Object?> _record(
  String parserId,
  String category,
  Map<String, Object?> fields,
) => {'parserId': parserId, 'fieldCategory': category, 'fields': fields};
