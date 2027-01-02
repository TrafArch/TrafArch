import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transaction_scene.dart';
import 'package:transit_card_analyzer/features/trips/cu_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_file_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';

CuTransactionView _cu({
  int? carrier,
  bool railway = false,
  bool credit = false,
  int sequence = 1,
  int amount = 0,
  int type = 2,
}) => CuTransactionView(
  record: CityUnionFileParser.parseWalletRecord(
    credit ? 0x10 : 0x18,
    [
      0,
      sequence,
      0,
      0,
      0,
      0,
      0,
      0,
      amount,
      credit ? type : 9,
      1,
      2,
      3,
      4,
      5,
      6,
      0x20,
      0x26,
      0x01,
      0x02,
      5,
      0,
      0,
    ],
    kind: credit
        ? CityUnionTransactionKind.recharge
        : CityUnionTransactionKind.consumption,
    recordNumber: 8,
  ),
  location: railway
      ? ReferenceMatch(ReferenceMatchStatus.matched, const [
          StationCodeEntry(code: 'demo', kind: 'intercity_rail'),
        ])
      : ReferenceMatch(ReferenceMatchStatus.unknown, const []),
  transactionTime: DateTime.utc(2026, 1, 1, 21),
  carrier: carrier,
);

void main() {
  test('time periods use civil boundaries; missing times stay absent', () {
    for (final (hour, minute, expected) in [
      (22, 59, null),
      (23, 0, '夜间'),
      (0, 0, '夜间'),
      (4, 59, '夜间'),
      (5, 0, '清晨'),
      (6, 59, '清晨'),
      (7, 0, null),
    ]) {
      expect(
        transactionTimePeriod(DateTime.utc(2026, 1, 1, hour, minute)),
        expected,
      );
    }
    expect(transactionTimePeriod(null), isNull);
    expect(
      transactionTimePeriod(DateTime.fromMillisecondsSinceEpoch(0)),
      isNull,
    );
  });
  test('CU uses verified carrier or railway, keeping the ledger and mode independent', () {
    final entry = describeCuTrip(_cu(carrier: 21, amount: 50));
    expect(entry.mode, TripModeFilter.other);
    expect(entry.info.sceneResult?.scene, TransactionScene.convenienceStore);
    expect(entry.info.amountText, '-¥0.50');
    final copy = entry.info.withRemoteCity('演示');
    expect(copy.timePeriod, '清晨');
    expect(copy.sceneResult, same(entry.info.sceneResult));
    expect(
      describeCuTrip(_cu(railway: true)).info.sceneResult?.scene,
      TransactionScene.railway,
    );
    expect(describeCuTrip(_cu()).info.sceneResult, isNull);
  });
  test(
    'CU inferred card issuance needs all evidence and is not a ledger change',
    () {
      final zero = _cu(credit: true, carrier: 2);
      final info = describeCuTrip(zero).info;
      expect(info.sceneResult?.scene, TransactionScene.cardIssuance);
      expect(info.isRecharge, isTrue);
      for (final other in [
        describeCuTrip(zero, amountInFen: false),
        describeCuTrip(_cu(credit: true, sequence: 2)),
        describeCuTrip(_cu(credit: true, amount: 1)),
        describeCuTrip(_cu(credit: true, type: 9)),
      ]) {
        expect(other.info.sceneResult?.scene, TransactionScene.recharge);
      }
    },
  );
  test(
    'local terminal matching requires a confirmed, compatible purse profile',
    () {
      final row = ApduRecord()
        ..fileSelector = 0xc4
        ..posType = 9
        ..balanceDelta = -150
        ..terminalHex = '30091ABCDEF0';
      TripEntryInfo show(LocalTripProfile profile) =>
          describeLocalTrip(row, profile: profile, currencySymbol: '¥').info;
      expect(show(LocalTripProfile.general).sceneResult, isNull);
      expect(
        show(LocalTripProfile.beijing).sceneResult?.scene,
        TransactionScene.maglev,
      );
      expect(show(LocalTripProfile.beijing).timePeriod, isNull);
      row.terminalHex = '123484123456';
      expect(
        show(LocalTripProfile.shenzhen).sceneResult?.scene,
        TransactionScene.convenienceStore,
      );
      row
        ..terminalHex = '0BABCDEF0123'
        ..directory = 'SUXIN.DDF01';
      expect(
        show(LocalTripProfile.suxin).sceneResult?.scene,
        TransactionScene.shopping,
      );
      expect(show(LocalTripProfile.cika).sceneResult, isNull);
      row.terminalHex = '0B';
      expect(show(LocalTripProfile.suxin).sceneResult, isNull);
      row
        ..timestamp = DateTime.utc(2026, 1, 1, 15)
        ..terminalCarrier = 13;
      expect(show(LocalTripProfile.tft).timePeriod, '夜间');
      expect(
        show(LocalTripProfile.tft).sceneResult?.scene,
        TransactionScene.brt,
      );
    },
  );
}
