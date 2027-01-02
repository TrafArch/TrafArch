import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transaction_scene.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

TUnionTripRecord cycle(
  int industry, {
  String city = '9998',
  int type = 6,
  String terminal = '1234567812345678',
  String line = '12340000111100',
}) => TUnionTripRecord(
  typeCode: type,
  terminalId: terminal,
  appTypeCode: industry,
  lineStationCode: line,
  amountFen: 100,
  balanceFen: 200,
  time: DateTime(2026),
  cityCode: city,
);

void main() {
  test('carrier codes are distinct from application bytes', () {
    expect(
      resolveTuCycleScene(cycle(1, city: '', line: '290000901234'))?.scene,
      TransactionScene.metro,
    );
    expect(TransactionScene.fromCarrier(8), TransactionScene.trolleybus);
    expect(TransactionScene.fromCarrier(40), TransactionScene.other);
    expect(TransactionScene.fromCarrier(99), TransactionScene.unknown);
    expect(TransactionScene.fromCarrier(255), isNull);
    expect(TransactionScene.fromCarrier(null), isNull);
    for (final pair in {
      3: TransactionScene.ferry,
      4: TransactionScene.taxi,
      6: TransactionScene.rentalBike,
      7: TransactionScene.parking,
      8: TransactionScene.coach,
      10: TransactionScene.railway,
      12: TransactionScene.highway,
    }.entries) {
      expect(
        resolveTuScene(ProcessTripEntry(cycle(pair.key)))?.scene,
        pair.value,
      );
    }
    for (final unknown in [5, 11, 13, 255]) {
      expect(resolveTuCycleScene(cycle(unknown)), isNull);
    }
  });
  test(
    'process type takes precedence over line refinement, not wallet semantics',
    () {
      TUnionTripRecord rail(int type) =>
          cycle(1, city: '2900', type: type, line: '00901234111100');
      expect(resolveTuCycleScene(rail(6))?.scene, TransactionScene.maglev);
      expect(
        resolveTuCycleScene(rail(7))?.scene,
        TransactionScene.fareAdjustment,
      );
      expect(resolveTuCycleScene(rail(9))?.scene, TransactionScene.recharge);
      expect(
        resolveTuCycleScene(cycle(2, city: '4530', type: 7))?.scene,
        TransactionScene.bus,
      );
      expect(
        resolveTuCycleScene(cycle(1, city: '6900', line: '020011110000'))
            ?.scene,
        TransactionScene.monorail,
      );
    },
  );
  test('Shenzhen local namespace does not fall through on miss; invalid keys fail closed', () {
    expect(
      resolveTuCycleScene(cycle(2, city: '5840', terminal: '0000000284001234'))
          ?.scene,
      TransactionScene.convenienceStore,
    );
    expect(
      resolveTuCycleScene(cycle(2, city: '5840', terminal: '00000002FFFFFFFF')),
      isNull,
    );
    expect(resolveTuCycleScene(cycle(2, line: '1234XX123456')), isNull);
    expect(resolveTuCycleScene(cycle(2, terminal: '1234')), isNull);
  });
  test(
    'zero consumption is not issuance; TU wallet never reads a CU POS directly',
    () {
      SceneResult? wallet({bool recharge = false, TUnionTripRecord? matched}) =>
          resolveTuScene(
            TransactionTripEntry(
              TransitTrip(
                time: DateTime(2026),
                amountFen: 0,
                overdraftLimitFen: 0,
                isConsume: !recharge,
                typeName: recharge ? '充值' : '消费',
                sequence: 1,
                terminalId: '200064123456',
                matchedProcessTrip: matched,
              ),
            ),
          );
      expect(wallet(), isNull);
      expect(wallet(recharge: true)?.scene, TransactionScene.cardIssuance);
      expect(wallet(matched: cycle(8))?.scene, TransactionScene.coach);
      expect(wallet(matched: cycle(8))?.evidence, contains('配对'));
      expect(wallet(matched: cycle(1, type: 10)), isNull);
    },
  );
  test('archived wallet accepts verified station types, not conflicting business labels', () {
    SceneResult? archived(String? station, String? app) => resolveTuWalletScene(
      isRecharge: false,
      isConsume: true,
      sequence: null,
      amountFen: null,
      stationType: station,
      matchedProcess: null,
      appTypeName: app,
    );
    expect(
      archived('intercity_rail', '城市轨道交通')?.scene,
      TransactionScene.railway,
    );
    expect(archived('rail', null)?.scene, TransactionScene.railway);
    expect(archived(null, '未知'), isNull);
    expect(archived(null, '充值'), isNull);
  });
}
