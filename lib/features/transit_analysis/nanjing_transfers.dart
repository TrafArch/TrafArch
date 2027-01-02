import 'transaction_scene.dart';
import 'transfer_benefits.dart' show BenefitRide;

const _modes = {
  TransactionScene.bus,
  TransactionScene.trolleybus,
  TransactionScene.tram,
  TransactionScene.ferry,
  TransactionScene.metro,
};
final _linePattern = RegExp(r'^[0-9A-F]{12}(?:[0-9A-F]{2})?$');
final _cyclePattern = RegExp(r'^[0-9A-F]{96}$');
final _padding = RegExp(r'^(?:0+|F+)$');

bool _eligible(BenefitRide ride) {
  if (ride.isCu ||
      !ride.finished ||
      ride.city != '3010' ||
      ride.issuer != '3010' ||
      ride.managementCity != '3010' ||
      !const {1, 2}.contains(ride.cardType) ||
      !_modes.contains(ride.scene) ||
      (ride.amountFen ?? -1) < 0) {
    return false;
  }
  if (ride.scene != TransactionScene.bus) return true;
  // The discriminator is the operator part of the first six line/station
  // bytes in TU 1E, not the displayed line name or the terminal identifier.
  final raw = ride.rawHex?.toUpperCase();
  final fromCycle = raw != null && _cyclePattern.hasMatch(raw)
      ? raw.substring(20, 32)
      : null;
  final line = ride.line?.toUpperCase() ?? fromCycle;
  if (line == null ||
      !_linePattern.hasMatch(line) ||
      _padding.hasMatch(line.substring(0, 12)) ||
      (fromCycle != null && !line.startsWith(fromCycle))) {
    return false;
  }
  return switch (line.substring(8, 12)) {
    '0001' => line[0] != '0',
    '0010' => false,
    '0019' => ride.amountFen == 0 || ride.amountFen == 160,
    _ => true,
  };
}

// These are wall-clock coordinates; never introduce a device offset or DST.
DateTime _clock(DateTime t) => DateTime.utc(
  t.year,
  t.month,
  t.day,
  t.hour,
  t.minute,
  t.second,
  t.millisecond,
  t.microsecond,
);

/// [ordered] is one unfiltered wallet/batch in civil order. Only an actual
/// 0x07 #1 match anchors a window: an already discounted ride does not renew it.
Map<BenefitRide, String> nanjingTransfers(List<BenefitRide> ordered) {
  final results = <BenefitRide, String>{};
  BenefitRide? previous;
  DateTime? origin;
  for (var i = 0; i < ordered.length; i++) {
    final ride = ordered[i];
    final time = _clock(ride.time);
    final board = ride.boarding == null ? null : _clock(ride.boarding!);
    final last = previous;
    // The auxiliary timestamp has no transaction sequence, so even ordered
    // taps in the same second cannot establish a unique start.
    if (!_eligible(ride) ||
        (board != null && board.isAfter(time)) ||
        (i > 0 && time == _clock(ordered[i - 1].time)) ||
        (i + 1 < ordered.length && time == _clock(ordered[i + 1].time))) {
      previous = null;
      origin = null;
      continue;
    }
    if (last != null) {
      final end = _clock(last.time);
      final terminal = ride.terminal?.trim().toUpperCase();
      if (last.cardType != ride.cardType ||
          (board ?? time).isBefore(end) ||
          (time.difference(end) < const Duration(seconds: 30) &&
              terminal != null &&
              terminal.isNotEmpty &&
              terminal == last.terminal?.trim().toUpperCase() &&
              ride.amountFen == last.amountFen)) {
        previous = null;
        origin = null;
        continue;
      }
    }
    previous = ride;
    if (ride.transferStart case final start?) {
      final matched = _clock(start);
      // A standalone exit is not an origin. A paired entry may be one.
      origin = matched == board || (!ride.isExit && matched == time)
          ? matched
          : null;
      continue;
    }
    if (last == null ||
        origin == null ||
        (last.scene == TransactionScene.metro &&
            ride.scene == TransactionScene.metro)) {
      continue;
    }
    final elapsed = time.difference(origin);
    final entryInWindow =
        ride.isExit &&
        board != null &&
        board.difference(origin) <= const Duration(minutes: 90);
    if (elapsed <= const Duration(minutes: 90) || entryInWindow) {
      final side = elapsed > const Duration(minutes: 90) ? '上车' : '交易';
      results[ride] =
          '南京 · ${last.scene.label}转${ride.scene.label}，$side时刻距卡内 0x07 #1 起算点不超过 90 分钟';
    } else if (elapsed <= const Duration(minutes: 105) &&
        (ride.scene == TransactionScene.bus ||
            ride.scene == TransactionScene.tram) &&
        (ride.amountFen == 0 || ride.cardType == 1 && ride.amountFen! <= 80)) {
      results[ride] =
          '南京 · ${ride.scene.label}扣款 ${ride.amountFen} 分，符合卡内 0x07 #1 起算后 105 分钟内的延长条件';
    }
  }
  return results;
}
