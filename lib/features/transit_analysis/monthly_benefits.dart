import 'transaction_scene.dart';
import 'transfer_benefits.dart';

/// A validated civil date and debit total from one application's auxiliary file.
class MonthlyTotal {
  const MonthlyTotal(this.date, this.amountFen);
  final DateTime date;
  final int amountFen;
}

DateTime _civil(DateTime t) =>
    DateTime.utc(t.year, t.month, t.day, t.hour, t.minute, t.second);
final _tuRecord = RegExp(r'^[a-fA-F0-9]{96}$');
final _terminal = RegExp(r'^[a-fA-F0-9]{12}$');

/// Rides are already paired and belong to one wallet in one capture. Never
/// carry a running total across an ambiguous debit or into another capture.
Map<BenefitRide, String> monthlyBenefits(
  List<BenefitRide> rides,
  MonthlyTotal total,
  String city,
) {
  final result = <BenefitRide, String>{};
  final date = total.date;
  var remaining = total.amountFen;
  if (rides.isEmpty || remaining <= 0 || date.year < 2000 || date.year > 2099) {
    return result;
  }
  final scope = rides.first.scope;
  final tu = scope.startsWith('tu:');
  final beijing = city == '1000';
  final nanjing = city == '3010';
  if (tu
      ? !const {'1000', '2900', '3010'}.contains(city)
      : !(beijing && scope.startsWith('local:') ||
            city == '2000' && (scope == 'cu' || scope.startsWith('cu:')))) {
    return result;
  }
  if (nanjing && _civil(date).isBefore(DateTime.utc(2019, 3, 31))) {
    return result;
  }
  final common = rides.first.batches
      .where((id) => id.trim().isNotEmpty)
      .toSet();
  final candidates = <BenefitRide>[];
  for (final ride in rides) {
    common.retainAll(ride.batches);
    if (common.isEmpty ||
        ride.scope != scope ||
        ride.isCu == tu ||
        ride.issuer != city ||
        tu && ride.cardType != null && ride.cardType != 1) {
      return result;
    }
    if (ride.time.year != date.year || ride.time.month != date.month) continue;
    if (ride.amountFen == 0 || ride.city != null && ride.city != city) continue;
    if (ride.scene == TransactionScene.unknown ||
        (beijing
            ? const {2, 4, 5, 7}.contains(ride.scene.carrierCode)
            : ride.scene == TransactionScene.metro)) {
      candidates.add(ride);
    }
  }
  candidates.sort((a, b) => _civil(b.time).compareTo(_civil(a.time)));
  for (var i = 0; i < candidates.length; i++) {
    final ride = candidates[i];
    final debit = ride.amountFen;
    final time = _civil(ride.time);
    if (ride.city != city ||
        tu && ride.cardType == null ||
        ride.scene == TransactionScene.unknown ||
        !ride.finished ||
        debit == null ||
        debit < 0 ||
        time.day > date.day ||
        remaining <= 0) {
      break;
    }
    final boarding = ride.boarding;
    if (boarding != null && _civil(boarding).isAfter(time)) break;
    if (i + 1 < candidates.length) {
      final earlier = candidates[i + 1];
      final gap = time.difference(_civil(earlier.time));
      if (gap == Duration.zero ||
          boarding != null && _civil(boarding).isBefore(_civil(earlier.time)) ||
          gap.inSeconds < 30 &&
              debit == earlier.amountFen &&
              ride.terminal == earlier.terminal) {
        break;
      }
    }
    var special = false;
    if (tu) {
      final raw = ride.rawHex;
      final stamp = time
          .toIso8601String()
          .substring(0, 19)
          .replaceAll(RegExp('[^0-9]'), '');
      if (raw == null ||
          !_tuRecord.hasMatch(raw) ||
          raw.substring(50, 68) != '$stamp$city' ||
          int.parse(raw.substring(34, 42), radix: 16) != debit) {
        break;
      }
      if (beijing) {
        final line = raw.substring(20, 22);
        if (line == '58' || line == '62') continue;
        special = line == '53';
      }
    } else if (beijing) {
      final pos = ride.terminal;
      if (pos == null ||
          !_terminal.hasMatch(pos) ||
          pos == '000000000000' ||
          pos.toUpperCase() == 'FFFFFFFFFFFF') {
        break;
      }
      final line = pos.substring(3, 5);
      if (line == '88' || line == '98') continue;
      special = line == '83';
    }
    // Debit magnitudes here are positive, unlike signed wallet deltas.
    final before = remaining;
    remaining -= special && debit >= 1000 ? debit - 1000 : debit;
    if (remaining < 0) break;
    if (beijing) {
      if (special && debit == 1000) continue;
      if (remaining >= 10000 && remaining < 40000) {
        final correction = special && debit > 1000 ? '（已排除 1000 分）' : '';
        result[ride] =
            '北京 · 同月回推后累计 $remaining 分$correction，处于 100 元至不足 400 元区间（推测）';
      }
    } else if (nanjing) {
      if (remaining >= 15000 && remaining < 30000) {
        result[ride] = '南京 · 同月回推后累计 $remaining 分，处于 150 元至不足 300 元区间（推测）';
      }
    } else if (before >= 7000 || debit % 100 != 0 && debit % 90 == 0) {
      final reason = before >= 7000 ? '达到 70 元' : '本笔扣款非整元且为 90 分整数倍';
      result[ride] = '上海 · 同月回推前累计 $before 分，$reason（推测）';
    }
  }
  return result;
}
