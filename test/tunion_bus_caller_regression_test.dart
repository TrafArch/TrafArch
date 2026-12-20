import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

void main() {
  test('without a package only the raw field determines the route', () {
    expect(
      _line(
        city: '5840',
        terminal: '0000000224ABCDEF',
        field: '00150000000000',
      ),
      '2',
    );
  });

  test('original subtype-one city exception reaches the bus decoder', () {
    expect(_line(city: '1380', app: 1, field: '00010000000000'), '1');
  });

  test('original bus prefix carrier 13 suppresses route-name fallback', () {
    expect(_line(city: '3610', field: '09990000002F00'), '0999');
  });
}

String? _line({
  required String city,
  String terminal = '0000000000000001',
  String field = '00000000000000',
  int app = 2,
  int epoch = 1735675199999,
}) {
  final time = DateTime.fromMillisecondsSinceEpoch(epoch);
  final record = TUnionTripRecord(
    typeCode: 6,
    terminalId: terminal,
    appTypeCode: app,
    lineStationCode: field,
    amountFen: 100,
    balanceFen: 10000,
    time: time,
    cityCode: city,
  );
  return AnalysisEngine(KnowledgeBase.empty())
      .analyze(
        ParsedCard(
          parserName: 'source caller bus regression',
          selectedAidHex: 'A000000632010105',
          info: const TUnionCardInfo(cityCode: '3910'),
          transactions: [
            TUnionTransaction(
              sequence: 1,
              overdraftLimitFen: 0,
              amountFen: 100,
              rawType: 9,
              terminalId: terminal.substring(4),
              time: time,
            ),
          ],
          transitProcessRecords: [
            TUnionProcessRecord(
              sfi: 0x1E,
              recordNumber: 1,
              recordName: 'synthetic bus',
              raw: const [],
              trip: record,
            ),
          ],
        ),
      )
      .trips
      .single
      .lineLabel;
}
