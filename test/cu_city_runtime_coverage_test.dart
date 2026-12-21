import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/data/city_union_lookup_rules.dart';

void main() {
  test('CU terminal normalization requires an explicit recognized local-card profile', () {
    final standard = CityUnionLookupRules.identifyTerminal(
      '000030000001',
      cardCityCode: '1000',
    )!;
    expect(standard.terminal, '000030000001');
    expect(standard.carrier, isNull);
    final beijing = CityUnionLookupRules.identifyTerminal(
      '000030000001',
      cardCityCode: '1000',
      profile: CuLocalTerminalProfile.beijing,
    )!;
    expect(beijing.terminal, '1000000030000001');
    expect(beijing.carrier, 1);
    final suzhou = CityUnionLookupRules.identifyTerminal(
      '030000030001',
      profile: CuLocalTerminalProfile.suzhou,
    )!;
    expect(suzhou.terminal, '2150030000030001');
    expect(suzhou.carrier, 2);
    final chengdu = CityUnionLookupRules.identifyTerminal(
      '000100212401',
      profile: CuLocalTerminalProfile.chengdu,
    )!;
    expect(chengdu.terminal, '6100000100212401');
    expect(
      chengdu.carrier,
      isNull,
      reason:
          'Profile and instruction are not independent BRT carrier evidence',
    );
    final foreign = CityUnionLookupRules.identifyTerminal(
      '518020000001',
      cardCityCode: '2000',
    )!;
    expect(foreign.regionCode, '5180');
    expect(foreign.carrier, 1);
  });
}
