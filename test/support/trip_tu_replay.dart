import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_reader.dart';

import 'hex_fixture.dart';

/// Synthetic SELECT, public and optional holder envelopes for TU log replays.
/// Keep the management response separate as some captures include its SW.
Map<String, List<int>> tripTuFiles(
  String issuer, {
  String serial = '31999999999999999901',
  required List<int> management,
  bool holder = false,
}) {
  final public = List<int>.filled(30, 0)
    ..setRange(0, 8, fromHex(issuer))
    ..setRange(8, 10, [2, 1])
    ..setRange(10, 20, fromHex(serial))
    ..setRange(20, 28, fromHex('2026010120991231'));
  return {
    '00A40000023F0000': [0x90, 0],
    '00A4040008A00000063201010500': [0x90, 0],
    '00B0950000': [...public, 0x90, 0],
    if (holder) '00B0960000': [...List<int>.filled(56, 0), 0x90, 0],
    '00B0970000': management,
  };
}

List<int> tripTuManagement(String city) {
  final management = List<int>.filled(60, 0)..setRange(6, 8, fromHex(city));
  return [...management, 0x90, 0];
}

Future<ParsedCard> readTripTu(
  Map<String, List<int>> responses, {
  List<String>? commands,
  bool requireObserved = false,
}) async {
  final unit = CommonUnitTu(
    ApduExchange(
      transceive: (command) async {
        final key = toHex(command);
        commands?.add(key);
        final response = responses[key];
        if (response == null && requireObserved) {
          throw StateError('Unobserved APDU has no synthetic fallback: $key');
        }
        return response ?? const [0x6A, 0x83];
      },
    ),
  );
  final info = CardInfo();
  final records = <ApduRecord>[];
  expect(await unit.select(info, records), isTrue);
  final card = await unit.read(info, records);
  expect(card, isNotNull);
  return card!;
}
