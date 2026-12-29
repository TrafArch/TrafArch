import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/protocols/iso7816/reset_provider_parser.dart';

void main() {
  test('MT 机构块只接受复位帧内的有效起点和完整字段', () {
    const mt = '4D540004002086EE';
    final envelope = '3B${'00' * 7}';
    Iterable<ResetProviderCandidate> parse(String hex) =>
        ResetProviderParser.parse(hex, ResetProviderSource.historicalBytes);

    final last = parse('$envelope$mt').single;
    expect(last.byteOffset, 8);
    expect(last.chipProviderCode, '0004');
    expect(last.icCardProviderCode, '86EE');
    expect(last.layout, ResetProviderLayout.providerBlock);
    for (final invalid in [
      '00$mt',
      '${envelope}00$mt',
      '3B4D530004002086EE',
      '3B4D540004012086EE',
      '3B4D540004002086',
    ]) {
      expect(parse(invalid), isEmpty, reason: invalid);
    }
  });
}
