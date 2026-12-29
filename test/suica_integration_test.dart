import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/recovery/capture_read_result.dart';
import 'package:transit_card_analyzer/features/scan/application/parser_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';

import 'support/felica_cards.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Suica decoded evidence preserves station and date precision in recovery and diagnostics', () {
    final outcome = FelicaReadOutcome(suicaScan([suicaSample()]));
    final captured =
        (captureReadResult(outcome)['transactions'] as List).single as Map;
    expect(captured['suica'], isA<Map>());
    expect((captured['suica'] as Map)['hasTime'], isFalse);
    final record = captureParserRecords(outcome)
        .singleWhere((row) => row['fieldCategory'] == 'transactions');
    expect((record['fields'] as Map)['suica'], captured['suica']);
  });
}
