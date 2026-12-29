import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';

import 'support/reference_trip.dart';

void main() {
  String? line(
    String city,
    String field, {
    String terminal = '0000000000000001',
    int app = 2,
  }) {
    final card = referenceCycle(
      'source caller bus regression',
      DateTime.fromMillisecondsSinceEpoch(1735675199999),
      city: city,
      terminal: terminal,
      field: field,
      app: app,
      walletTerminal: terminal.substring(4),
      recordName: 'synthetic bus',
    );
    return AnalysisEngine(KnowledgeBase.empty())
        .analyze(card)
        .trips
        .single
        .lineLabel;
  }

  test('without a package only the raw field determines the route', () {
    expect(line('5840', '00150000000000', terminal: '0000000224ABCDEF'), '2');
  });

  test('original subtype-one city exception reaches the bus decoder', () {
    expect(line('1380', '00010000000000', app: 1), '1');
  });

  test('original bus prefix carrier 13 suppresses route-name fallback', () {
    expect(line('3610', '09990000002F00'), '0999');
  });
}
