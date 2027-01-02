import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/rail_visual_evidence.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';

void main() {
  StationCodeEntry native(String key, {String? station = '测试站'}) =>
      StationCodeEntry(
        code: key,
        system: 'tu',
        kind: 'metro',
        sourceField: 'M0.i0.a',
        sourceKey: key,
        station: station,
      );

  JourneyRailVisualEndpoint? exact(StationCodeEntry entry) =>
      confirmedTuRailVisualEndpoint(
        StationMatch.fromCandidates([entry]),
        sourceCityCode: '0100',
      );

  test(
    'native rail keys retain exact width, uppercase, and leading zeroes',
    () {
      expect(exact(native('0100000a0042'))?.lineCode, '000A');
      expect(exact(native('01000a42'))?.lineCode, '0A');
      expect(exact(native('01000a0042'))?.lineCode, '0A');
      expect(exact(native('0100000a', station: null)), isNull);
      expect(exact(native('0200000a0042')), isNull);
      expect(
        exact(const StationCodeEntry(code: '0100000a0042', line: '10号线')),
        isNull,
      );
    },
  );

  test('same-name reference candidates and same-side witnesses must agree', () {
    final first = native('0100000A0042');
    final different = native('010000B00042');
    final result = StationMatch.fromCandidates([first, different]);
    // Identical displayed labels do not imply identical line identifiers.
    expect(result.confidence, StationMatchConfidence.exact);
    expect(
      confirmedTuRailVisualEndpoint(result, sourceCityCode: '0100'),
      isNull,
    );
    expect(agreedRailVisualEndpoint([exact(first), exact(different)]), isNull);
    expect(
      agreedRailVisualEndpoint([exact(first), null, exact(first)]),
      exact(first),
    );
  });

  test('line alphabets are validated in their own protocol domains', () {
    JourneyRailVisualEndpoint? endpoint(String protocol, String line) =>
        journeyRailVisualEndpoint(
          protocol: protocol,
          cityCode: '0100',
          lineCode: line,
        );
    expect(endpoint('CU', '00gz')?.lineCode, '00GZ');
    expect(endpoint('CU', 'f')?.lineCode, 'F');
    expect(endpoint('TU', '00gz'), isNull);
    expect(endpoint('other', '000A'), isNull);
  });
}
