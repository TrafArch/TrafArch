import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

import 'hex_fixture.dart';

extension WalletEvidence on Iterable<ApplicationEvidence> {
  ApplicationEvidence singleApp(String id) =>
      singleWhere((app) => app.appId == id);
}

const physicalTagLoss = TransportFailure(
  kind: TransportFailureKind.tagLost,
  code: 'TAG_LOST',
  message: 'synthetic physical tag loss',
);

/// Reject any subsequent APDU after an interrupted exchange.
class GuardedCardLink {
  GuardedCardLink(this.respond);
  final List<int> Function(List<int>) respond;
  bool _failed = false;
  int callsAfterFailure = 0;

  Future<List<int>> call(List<int> command) async {
    if (_failed) {
      callsAfterFailure++;
      throw StateError('NFC continued after the failed exchange');
    }
    try {
      return respond(command);
    } on TransportFailure {
      _failed = true;
      rethrow;
    }
  }
}

List<int> sw9000(List<int> data) => [...data, 0x90, 0];

String tuPublicFile(
  String serial, {
  String issuer = '0200290012345678',
  String expiry = '20291231',
}) => '${issuer}0101${serial}20240101${expiry}AABB';

/// A synthetic 23-byte wallet row, with three zero overdraft/reserved bytes.
/// Terminal and timestamp are literal on-card bytes, including invalid BCD.
List<int> walletRecord({
  required int sequence,
  required int amount,
  required int kind,
  required String terminal,
  required String timestamp,
}) {
  assert(terminal.length == 12 && timestamp.length == 14);
  return [
    sequence >> 8,
    sequence & 0xff,
    0, 0, 0, // reserved or overdraft
    (amount >> 24) & 0xff,
    (amount >> 16) & 0xff,
    (amount >> 8) & 0xff,
    amount & 0xff,
    kind,
    ...fromHex(terminal),
    ...fromHex(timestamp),
  ];
}
