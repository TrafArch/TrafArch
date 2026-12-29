import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_reader.dart';

import 'support/hex_fixture.dart';
import 'support/local_wallet_fixture.dart';

// Synthetic APDU responses exercise the production readers and exchange engine.
// Only physical I/O is substituted; no parsed result is mocked.
void main() {
  for (final failedSfi in [0x16, 0x17]) {
    test(
      'TU retains public identity when SFI $failedSfi disconnects',
      () async {
        final (link, unit, info, _) = await _interruptedTu(failedSfi);
        expect(unit.parsedCard, isNotNull);
        final partial = unit.parsedCard!;
        expect(partial.parserId, CardParserIds.tunion);
        expect(partial.info.applicationSerial, '03100000000000000001');
        expect(partial.info.issuerId, '1122334455667788');
        expect(unit.lastCardInfo!.applicationSerial, '03100000000000000001');
        expect(info.issuerCode, '1122334455667788');
        expect(info.cardNumber, isNotEmpty);
        expect(partial.info.balanceFen, isNull);
        expect(partial.transactionFileObserved, isFalse);
        expect(partial.info.cardTypeId, failedSfi == 0x17 ? '01' : isNull);
        expect(partial.selectedAidHex, 'A000000632010105');
        expect(link.callsAfterFailure, 0);
      },
    );
  }

  test(
    'TU invalid serial is not promoted after a holder-file failure',
    () async {
      final (link, unit, _, _) = await _interruptedTu(
        0x16,
        invalidSerial: true,
      );
      expect(unit.parsedCard, isNull);
      expect(link.callsAfterFailure, 0);
    },
  );

  test(
    'TU retains zero balance and decoded transactions after process failure',
    () async {
      final (link, unit, _, records) = await _interruptedTu(0x1A);
      final partial = unit.parsedCard!;
      expect(partial.info.balanceFen, 0);
      expect(partial.transactionFileObserved, isTrue);
      expect(partial.transactions.single.amountFen, 4660);
      expect(partial.transactions.single.terminalId, '123456789012');
      expect(records.single.balanceDelta, -4660);
      expect(link.callsAfterFailure, 0);
    },
  );

  for (final balance in [10000, 0]) {
    test(
      'Beijing retains observed balance $balance after extras failure',
      () async {
        final link = _beijingLink(balance: balance, failInHistory: false);
        final result = await LocalCardReader(link.call).read();
        expect(result, isNotNull);
        expect(result!.parsedCard.parserId, CardParserIds.localCard);
        expect(
          result.parsedCard.info.applicationSerial,
          '10000000000000000001',
        );
        expect(result.parsedCard.info.balanceFen, balance);
        expect(result.readResult.info.isBeijing, isTrue);
        expect(result.readResult.info.balance, balance);
        expect(result.parsedCard.localCard, same(result.readResult));
        expect(result.readResult.transportFailure, same(physicalTagLoss));
        expect(result.readResult.readError, isA<ApduTransportException>());
        expect(link.callsAfterFailure, 0);
      },
    );
  }

  test(
    'Beijing retains the observed history prefix and extras on tag loss',
    () async {
      final link = _beijingLink(balance: 10000, failInHistory: true);
      final result = await LocalCardReader(link.call).read();
      expect(result, isNotNull);
      final partial = result!.parsedCard;
      expect(partial.info.balanceFen, 10000);
      final trip = partial.localCard!.trips.single;
      expect(trip.response, _localTrip);
      expect(trip.terminalHex, '100001020304');
      expect(trip.balanceDelta, 32768); // type 02 credit, amount bytes 00 80 00
      expect(trip.recordNumber, 1);
      expect(partial.localCard!.extras.dateRaw, [0x24, 0x10]);
      expect(partial.localCard!.extras.amount, 0x123456);
      expect(
        partial.localCard!.extras.slots['displayDate'],
        DateTime(2024, 10, 21),
      );
      expect(partial.localCard!.transportFailure, same(physicalTagLoss));
      expect(partial.localCard!.readError, isA<ApduTransportException>());
      expect(link.callsAfterFailure, 0);
    },
  );

  test(
    'YCT identity survives wallet failure without inventing a zero balance',
    () async {
      final link = GuardedCardLink((command) {
        final hex = toHex(command);
        if (hex == '00A40400085041592E4150505900' ||
            hex == '00A40400085041592E5449434C00') {
          return sw9000([]);
        }
        if (hex == '00B0950046') {
          final bytes = List<int>.filled(70, 0);
          bytes.setRange(8, 18, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
          bytes.setRange(27, 31, [0x20, 0x30, 0x12, 0x31]);
          return sw9000(bytes);
        }
        if (command[1] == 0x5C) throw physicalTagLoss;
        return [0x6A, 0x82];
      });
      final result = await LocalCardReader(link.call).read();
      expect(result, isNotNull);
      expect(result!.parsedCard.info.applicationSerial, '0304050607');
      expect(result.parsedCard.parserId, CardParserIds.lingnanTong);
      expect(result.parsedCard.info.balanceFen, isNull);
      expect(result.readResult.info.observedBalance, isNull);
      expect(result.readResult.transportFailure, same(physicalTagLoss));
      expect(link.callsAfterFailure, 0);
    },
  );
}

Future<(GuardedCardLink, CommonUnitTu, CardInfo, List<ApduRecord>)>
_interruptedTu(int failedSfi, {bool invalidSerial = false}) async {
  final link = GuardedCardLink((command) {
    final ins = command[1];
    if (ins == 0xA4) return sw9000([]);
    if (ins == 0xB0) {
      final sfi = command[2] & 0x1F;
      if (sfi == failedSfi) throw physicalTagLoss;
      if (sfi == 0x15) {
        return okHex(
          tuPublicFile(
            invalidSerial ? '99100000000000000001' : '03100000000000000001',
            issuer: '1122334455667788',
          ),
        );
      }
      if (sfi == 0x16) return sw9000(List<int>.filled(55, 0)..[0] = 1);
      if (sfi == 0x17) return sw9000(List<int>.filled(60, 0)..[6] = 0x10);
    }
    if (ins == 0x5C) return sw9000([0, 0, 0, 0]);
    if (ins == 0xB2) {
      final sfi = command[3] >> 3;
      if (sfi == failedSfi) throw physicalTagLoss;
      if (sfi == 0x18) {
        return sw9000(
          walletRecord(
            sequence: 1,
            amount: 0x1234,
            kind: 0x06,
            terminal: '123456789012',
            timestamp: '20240501083000',
          ),
        );
      }
    }
    return [0x6A, 0x82];
  });
  final unit = CommonUnitTu(ApduExchange(transceive: link.call));
  final info = CardInfo();
  final records = <ApduRecord>[];
  expect(await unit.select(info, records), isTrue);
  final failure = isA<ApduTransportException>();
  await expectLater(
    unit.read(info, records),
    throwsA(
      invalidSerial
          ? failure
          : failure.having(
              (e) => e.failure,
              'original transport failure',
              same(physicalTagLoss),
            ),
    ),
  );
  return (link, unit, info, records);
}

GuardedCardLink _beijingLink({
  required int balance,
  required bool failInHistory,
}) => GuardedCardLink((command) {
  switch (toHex(command)) {
    case '00A40000023F00':
      return sw9000([]);
    case '00B084003C':
      final bytes = List<int>.filled(60, 0)
        ..[0] = 0x10
        ..[9] = 1
        ..[24] = 0x20;
      bytes.setRange(28, 32, [0x20, 0x30, 0x12, 0x31]);
      return sw9000(bytes);
    case '00B0850020':
      return sw9000(List<int>.filled(32, 0));
    case '00A40000021001':
      return sw9000([]);
    case '805C000204':
      return sw9000([0, 0, balance >> 8, balance & 0xFF]);
    case '00B0950032':
      if (!failInHistory) throw physicalTagLoss;
      final bytes = List<int>.filled(50, 0);
      bytes.setRange(37, 40, [0x24, 0x10, 0x21]);
      bytes.setRange(40, 43, [0x56, 0x34, 0x12]);
      return sw9000(bytes);
    case '00B201C417':
      return sw9000(_localTrip);
    case '00B202C417':
      throw physicalTagLoss;
    default:
      return [0x6A, 0x82];
  }
});

final _localTrip = List<int>.unmodifiable(
  walletRecord(
    sequence: 1,
    amount: 0x8000,
    kind: 2,
    terminal: '100001020304',
    timestamp: '20261021123000',
  ),
);
