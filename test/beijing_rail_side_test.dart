import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';

void main() {
  final time = DateTime(2026, 1, 1, 10);

  bool matches({
    String cycleTerminal = '0000300149000504',
    String cycleLocation = '0E004100360000',
    String agency = '01011000FFFFFFFF',
    int amount = 0,
    bool isEntry = true,
    int secondsApart = 0,
  }) => matchesTunionJourneySide(
    isEntry: isEntry,
    isRail: true,
    time: time.add(Duration(seconds: secondsApart)),
    cityCode: '1000',
    terminalId: '100075131F146501',
    amountFen: amount,
    stationId: '1000751309001465',
    lineCode: 14,
    agencyId: agency,
    cycle: TUnionTripRecord(
      typeCode: 0x03,
      terminalId: cycleTerminal,
      appTypeCode: 0x01,
      lineStationCode: cycleLocation,
      amountFen: 0,
      balanceFen: 1000,
      time: time,
      cityCode: '1000',
      acquirerId: '01011000FFFFFFFF',
    ),
  );

  test('北京轨道兼容既有终端，并识别带14号线编码的同侧终端', () {
    expect(matches(cycleTerminal: '0000300012345678'), isTrue);
    expect(matches(), isTrue);
  });

  test('北京轨道拒绝线路、标记、命名空间或长度不符的终端', () {
    expect(matches(cycleTerminal: '0000300159000504'), isFalse);
    expect(matches(cycleTerminal: '0000300148000504'), isFalse);
    expect(matches(cycleTerminal: '0000400149000504'), isFalse);
    expect(matches(cycleTerminal: '00003001490005'), isFalse);
  });

  test('北京轨道终端前缀不能覆盖站点、线路或交易证据冲突', () {
    expect(matches(cycleLocation: '0E004200360000'), isFalse);
    expect(matches(cycleLocation: '0F004100360000'), isFalse);
    expect(matches(agency: '01011001FFFFFFFF'), isFalse);
    expect(matches(amount: 1), isFalse);
    expect(matches(isEntry: false), isFalse);
    expect(matches(secondsApart: 1), isFalse);
  });
}
