import '../../protocols/bytes.dart' show formatHexByte;
import '../archive/domain/captured_archive_time.dart';
import '../archive/domain/card_session_snapshot.dart';
import '../transit_analysis/transaction_scene.dart';
import '../transit_analysis/tunion_analysis_models.dart';
import 'expert_formatters.dart';

typedef ExpertTransaction = ({
  String time,
  String amount,
  String type,
  String sequence,
  String terminal,
  String location,
  SceneResult? scene,
  String? raw,
});

ExpertTransaction expertTransaction(TransitTrip trip, {String? capturedTime}) =>
    (
      time: capturedTime ?? expertTime(trip.time),
      amount: trip.currency.code.isEmpty
          ? '${trip.amountFen} 分（币种未知）'
          : trip.amountText,
      type: trip.typeName,
      sequence: '${trip.sequence}',
      terminal: trip.terminalId,
      location: terminalDecodeText(trip),
      scene: resolveTuScene(TransactionTripEntry(trip)),
      raw: trip.rawHex,
    );

String _clock(Object? value, [int? epoch]) {
  final clock = readCapturedArchiveTime(value, epoch);
  return clock == null
      ? '未知'
      : clock.text.substring(0, 19).replaceFirst('T', ' ');
}

/// The decoded model holds an instant. For display, use its original civil
/// time so changing the phone's time zone cannot move a transaction.
List<ExpertTransaction> recoveredExpertTransactions(
  CardSessionSnapshot? snapshot,
  Map? decoded,
) {
  if (snapshot != null && snapshot.trips.isNotEmpty) {
    final fields = snapshot.extensions['trips'];
    final clocks = <(int, int, String, String?), Set<String>>{};
    if (fields is List) {
      for (final row in fields.whereType<Map>()) {
        if (row case {
          'time': final int epoch,
          'sequence': final int sequence,
          'terminalId': final String terminal,
          'capturedTimes': {'time': final clock},
        }) {
          final raw = row['rawHex'];
          if (raw != null && raw is! String) continue;
          (clocks[(epoch, sequence, terminal, raw as String?)] ??= {}).add(
            _clock(clock, epoch),
          );
        }
      }
    }
    return [
      for (final trip in snapshot.trips)
        expertTransaction(
          trip,
          capturedTime:
              clocks[(
                    trip.time.millisecondsSinceEpoch,
                    trip.sequence,
                    trip.terminalId,
                    trip.rawHex,
                  )]
                  ?.singleOrNull ??
              '未知',
        ),
    ];
  }

  // Some checkpoints contain decoded observations but no archive snapshot.
  // Keep the observed type byte and amount without inferring a sign or wallet.
  final rows = decoded?['transactions'];
  if (rows is! List) return const [];
  return [
    for (final row in rows.whereType<Map>())
      if (row
          case {
            'sequence': final int sequence,
            'amountFen': final int amount,
            'terminalId': final String terminal,
            'rawType': final int type,
          }
          when sequence >= 0 && amount >= 0 && type >= 0 && type <= 255)
        (
          time: _clock({'civil': row['time']}),
          amount: '$amount 分（币种未知）',
          type: '0x${formatHexByte(type)}',
          sequence: '$sequence',
          terminal: terminal.isEmpty ? '未知' : terminal,
          location: '未知',
          scene: null,
          raw: row['rawHex'] is String ? row['rawHex'] as String : null,
        ),
  ];
}
