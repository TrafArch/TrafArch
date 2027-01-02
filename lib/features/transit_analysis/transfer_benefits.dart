import 'transaction_scene.dart';

/// A projected ride, not a raw tap. Clocks are civil coordinates in [scope];
/// [amountFen] is a verified debit magnitude, never a parsed display string.
class BenefitRide {
  const BenefitRide({
    required this.scope,
    required this.batches,
    required this.time,
    required this.scene,
    required this.city,
    required this.issuer,
    required this.terminal,
    required this.amountFen,
    required this.isCu,
    this.boarding,
    this.line,
    this.cardType,
    this.managementCity,
    this.transferStart,
    this.rawHex,
    this.cuSubtype,
    this.sequence,
    this.shenzhenLocal = false,
    this.isExit = false,
    this.finished = true,
  });

  final String scope;
  final Set<String> batches;
  final DateTime time;
  final TransactionScene scene;
  final String? city, issuer, terminal, line;
  final int? amountFen, cardType, cuSubtype, sequence;
  final bool isCu, isExit, finished, shenzhenLocal;
  final DateTime? boarding;
  final String? managementCity;

  /// Verified against a single entry or settlement in the same capture.
  final DateTime? transferStart;

  /// The 48-byte TU cycle for this side, not the paired wallet record.
  final String? rawHex;
}

/// Non-null fields explain the badge. Even an exact byte-pattern match is
/// historical reader evidence, not a verified fare or an amount saved.
class BenefitFlags {
  const BenefitFlags({this.transfer, this.discount, this.start});
  final String? transfer, discount, start;
}

final _hex = RegExp(r'^[0-9A-F]+$');
final _city = RegExp(r'^[0-9]{4}$');
final _spaces = RegExp(r'\s+');

String? _pos(String? value) {
  final text = value?.replaceAll(_spaces, '').toUpperCase();
  if (text == null ||
      !_hex.hasMatch(text) ||
      RegExp(r'^(0+|F+)$').hasMatch(text)) {
    return null;
  }
  return text;
}

bool _valid(DateTime time) =>
    time.year >= 2000 &&
    time.year < 2100 &&
    time.millisecondsSinceEpoch != 978307200000;

int _civil(DateTime t) => DateTime.utc(
  t.year,
  t.month,
  t.day,
  t.hour,
  t.minute,
  t.second,
  t.millisecond,
  t.microsecond,
).microsecondsSinceEpoch;

String? _cycle(BenefitRide r) {
  if (r.isCu) return null;
  final raw = r.rawHex?.replaceAll(_spaces, '').toUpperCase();
  if (raw == null || raw.length != 96 || !_hex.hasMatch(raw)) return null;
  return raw;
}

// Changzhou records YYMMDDhhmmss, not a duration. Validate every component:
// DateTime.utc normalises e.g. 31 February to a different calendar day.
int? _changzhouStart(String raw) {
  final digits = raw.substring(84);
  if (!RegExp(r'^\d{12}$').hasMatch(digits)) return null;
  final fields = [
    for (var i = 0; i < 12; i += 2) int.parse(digits.substring(i, i + 2)),
  ];
  final t = DateTime.utc(
    2000 + fields[0],
    fields[1],
    fields[2],
    fields[3],
    fields[4],
    fields[5],
  );
  if (t.month != fields[1] ||
      t.day != fields[2] ||
      t.hour != fields[3] ||
      t.minute != fields[4] ||
      t.second != fields[5] ||
      !_valid(t)) {
    return null;
  }
  return _civil(t);
}

const _minute = Duration.microsecondsPerMinute;
const _fzMin = 3;
const _fzMax = 90;
const _fzTu = '3910';
const _fzCu = '3500';

/// City pages describe the app's inference, never an individual card's data.
String? cityTransferRule(String system, String code) => switch ((
  system.toUpperCase(),
  code,
)) {
  ('TU', _fzTu) || ('CU', _fzCu) =>
    '公交、地铁刷卡均享 9 折。两程间隔 $_fzMin–$_fzMax 分钟（含两端）时，后程先打 9 折，再享换乘优惠：\n'
        '公交转地铁：地铁再减 1 元。\n'
        '地铁转公交、公交转公交：后程公交再减 0.5 元。\n'
        '公交按交易时间，地铁按出闸时间。每笔交易重新计时，地铁转地铁无额外减免。',
  ('TU', '2900') || ('CU', '2000') => '本地卡两程须有可匹配的附加记录，至少一程为公交、无轨电车、有轨电车或 BRT。间隔不超过 120 分钟，后程为公交时须确认下车。部分交易也可单独按卡内优惠标记识别。',
  ('TU', '3010') =>
    '本地卡按卡内起算时间判断，90 分钟内换乘，不含地铁转地铁。公交或有轨电车符合扣款和卡型条件时可延长至 105 分钟，中途换乘不重新计时。',
  ('TU', '5840') || ('CU', '5180') => '本地卡乘坐公交、地铁或有轨电车后，90 分钟内转公交，结合卡型和交易记录判断。',
  ('TU', '3050') ||
  ('CU', '2150') ||
  ('TU', '3020') ||
  ('CU', '2140') => '公交、地铁和有轨电车之间换乘，间隔不超过 90 分钟，不含地铁转地铁。还需核对卡片和线路条件。',
  ('TU', '3140') => '本地普通卡在不同公交终端换乘，通常限 30 分钟，后程零元时放宽至 40 分钟。',
  ('TU', '3120') => '本地普通卡在 90 分钟内换乘公交，后程零元结算时提示推测优惠。',
  ('TU', '3040') => '按卡内过程记录的起算时间匹配同批次乘车记录，同一程的上车和下车不视为换乘。',
  ('TU', '1121') => '按卡内过程记录中的优惠字段识别，不能仅凭两程间隔确认优惠。',
  ('TU', '4510') => '本地普通卡公交交易按零元、0.60 元或 1.20 元的扣款特征推测优惠，不单凭时间判定。',
  _ => null,
};
const _road = {1, 7, 8, 13};
const _urban = {1, 2, 7};

class _Ride {
  _Ride(this.r);
  final BenefitRide r;
  late final int time = _civil(r.time);
  late final int? boarding = r.boarding == null ? null : _civil(r.boarding!);
  late final int code = r.scene.carrierCode;
  late final String? pos = _pos(r.terminal);
  late final String? raw = _cycle(r);
  late final String? line = r.line?.toUpperCase() ?? raw?.substring(20, 32);
  bool get local => r.city == r.issuer;
  bool get ordinaryTu => !r.isCu && r.cardType == 1;
  bool get fuzhou => r.city == (r.isCu ? _fzCu : _fzTu);
  bool get finished => r.finished && (r.amountFen == null || r.amountFen! >= 0);
  late final int? start = r.city == '3040' && raw != null
      ? _changzhouStart(raw!)
      : null;

  String? singleDiscount() {
    if (!finished) return null;
    final amount = r.amountFen;
    if (r.city == '1121' &&
        raw != null &&
        [
          raw!.substring(84, 86),
          raw!.substring(86, 88),
        ].any((v) => v != '00' && v != 'FF')) {
      return '天津 · 0x1E 第 42/43 字节（从 0 起）含优惠特征';
    }
    if (amount == null || !local) return null;
    if (r.city == (r.isCu ? '2000' : '2900') &&
        (const {0x05, 0x26, 0x28, 0x35}.contains(r.cuSubtype) ||
            r.cuSubtype == 0x34 && code == 3)) {
      return '上海 · 0x07 附加记录与钱包流水精确匹配到秒，优惠子型 0x${r.cuSubtype!.toRadixString(16).padLeft(2, '0').toUpperCase()}';
    }
    if (ordinaryTu &&
        r.city == '4510' &&
        code == 1 &&
        const {0, 60, 120}.contains(amount)) {
      return '济南 · 本地普通卡公交扣款符合优惠金额特征';
    }
    if ((ordinaryTu && r.city == '5840') ||
        (r.isCu && r.shenzhenLocal && r.city == '5180')) {
      if ((code == 2 && (40 + amount) % 95 == 0) ||
          (code == 7 && amount == 150)) {
        return '深圳 · 本地${r.scene.label}扣款符合优惠金额特征';
      }
    }
    return null;
  }

  // Eligibility for *remembering* a completed ride differs from eligibility
  // for displaying a discount on the current ride (e.g. Shanghai buses).
  late final String? policy = _policy();
  String? _policy() {
    if (!finished) return null;
    final city = r.city;
    if (fuzhou) {
      return r.scene == TransactionScene.bus ||
              r.scene == TransactionScene.metro && r.isExit
          ? '福州'
          : null;
    }
    if (local &&
        city == (r.isCu ? '2000' : '2900') &&
        const {1, 2, 4, 7, 8, 13}.contains(code) &&
        r.cuSubtype != null &&
        r.cuSubtype! > 0 &&
        r.cuSubtype! < 255 &&
        r.cuSubtype != 6) {
      return '上海';
    }
    if (!_urban.contains(code)) return null;
    if (local &&
        (r.isCu
            ? city == '5180'
            : city == '5840' &&
                  ordinaryTu &&
                  (code != 1 || raw?.substring(64, 68) == '5180'))) {
      return '深圳';
    }
    if ((r.isCu ? city == '2150' : city == '3050' && ordinaryTu) &&
        time >= DateTime.utc(2020, 4, 21).microsecondsSinceEpoch) {
      return '苏州';
    }
    if ((r.isCu ? city == '2140' && local : city == '3020' && ordinaryTu) &&
        time >= DateTime.utc(2021, 4, 1).microsecondsSinceEpoch) {
      return '无锡';
    }
    if (local && ordinaryTu && code == 1 && city == '3140') return '镇江';
    return null;
  }

  String? crossDiscount(_Ride prev) {
    final name = policy;
    if (name == null || name != prev.policy) return null;
    var window = 90;
    switch (name) {
      case '福州':
        // Compare settlements, not the entry of a paired metro journey.
        final elapsed = time - prev.time;
        if (code == 2 && prev.code == 2 ||
            elapsed < _fzMin * _minute ||
            elapsed > _fzMax * _minute) {
          return null;
        }
        return '福州 · ${prev.r.scene.label}转${r.scene.label}，公交交易或地铁出闸间隔 $_fzMin–$_fzMax 分钟';
      case '上海':
        if (!_road.contains(code) && !_road.contains(prev.code)) return null;
        if (code == 1 && !r.isExit) return null;
        window = 120;
      case '深圳':
        if (code != 1) return null;
      case '苏州':
      case '无锡':
        if (code == 2 && prev.code == 2) return null;
        if (!r.isCu && code == 1) {
          final l = line;
          if (l == null ||
              (l.length != 12 && l.length != 14) ||
              !_hex.hasMatch(l)) {
            return null;
          }
          if (name == '苏州'
              ? l.substring(4, 8) == '0000' ||
                    l.startsWith('004') && l[4] != '0'
              : l[0] != '3' || l.substring(8, 12) != '3020') {
            return null;
          }
        }
      case '镇江':
        if (pos == null || prev.pos == null || pos == prev.pos) return null;
        window = r.amountFen == 0 ? 40 : 30;
      default:
        return null;
    }
    final fromBoarding = time - prev.time > window * _minute;
    if (fromBoarding &&
        (name == '镇江' ||
            !r.isExit ||
            boarding == null ||
            boarding! - prev.time > window * _minute)) {
      return null;
    }
    return '$name · ${prev.r.scene.label}转${r.scene.label}，${fromBoarding ? '按上车时间' : '按交易时间'}在 $window 分钟内';
  }
}

bool _duplicate(_Ride prev, _Ride cur) =>
    cur.time - prev.time < 30 * Duration.microsecondsPerSecond &&
    cur.pos != null &&
    cur.pos == prev.pos &&
    cur.r.amountFen == prev.r.amountFen;

/// Analyze each complete, unfiltered batch independently. Re-reading a card
/// does not make its previously unrelated histories adjacent. No joins across
/// issuer namespaces, clocks, wallets or cities. A simultaneous group with no
/// unique transaction order is a barrier, never sorted by its UI row index.
Map<BenefitRide, BenefitFlags> analyzeBenefits(List<BenefitRide> rides) {
  final batches = <(String, bool, String), List<_Ride>>{};
  final results = <BenefitRide, BenefitFlags>{};
  for (final r in rides) {
    if (r.scope.trim().isEmpty ||
        !_valid(r.time) ||
        r.scene.carrierCode >= 20 ||
        r.city == null ||
        !_city.hasMatch(r.city!) ||
        r.city == '0000' ||
        r.city == '9999') {
      continue;
    }
    final item = _Ride(r);
    if (r.boarding != null &&
        (!_valid(r.boarding!) || item.boarding! > item.time)) {
      continue;
    }
    // Ordering and duplicate guards apply to comparisons, not to a verified
    // single-record flag (e.g. Shanghai 07 matched to this wallet debit).
    if (r.batches.any((id) => id.trim().isNotEmpty)) {
      final discount = item.singleDiscount();
      if (discount != null) results[r] = BenefitFlags(discount: discount);
    }
    for (final batch in r.batches) {
      if (batch.trim().isEmpty) continue;
      (batches[(r.scope, r.isCu, batch)] ??= []).add(item);
    }
  }
  for (final group in batches.values) {
    group.sort((a, b) {
      final d = a.time.compareTo(b.time);
      return d != 0 ? d : (a.r.sequence ?? -1).compareTo(b.r.sequence ?? -1);
    });
    _Ride? last, eligible;
    int? origin;
    for (var i = 0; i < group.length;) {
      var end = i + 1;
      var tied = false;
      while (end < group.length && group[end].time == group[i].time) {
        if (group[i].r.sequence == null ||
            group[end].r.sequence == group[end - 1].r.sequence) {
          tied = true;
        }
        end++;
      }
      if (tied) {
        last = eligible = null;
        origin = null;
        i = end;
        continue;
      }
      for (; i < end; i++) {
        final cur = group[i];
        final r = cur.r;
        if (last != null &&
            (last.r.city != r.city ||
                last.r.issuer != r.issuer ||
                (cur.boarding ?? cur.time) < last.time)) {
          last = eligible = null;
          origin = null;
        }
        final explicitStart = cur.start == cur.time;
        if (explicitStart) origin = cur.time;
        final old = results[r];
        var discount = old?.discount;
        String? transfer;
        if (cur.finished) {
          if (last != null && _duplicate(last, cur)) continue;
          // A paired journey folds the boarding tap into the settlement row.
          // Time spent on the second ride is not part of the transfer gap.
          final boarding = r.isExit ? cur.boarding : null;
          final startTime = boarding ?? cur.time;
          if (!cur.fuzhou &&
              last != null &&
              startTime - last.time <= 90 * _minute) {
            final seconds =
                (startTime - last.time) ~/ Duration.microsecondsPerSecond;
            final interval = seconds < 60
                ? '$seconds 秒'
                : '${seconds ~/ 60} 分钟${seconds % 60 == 0 ? '' : ' ${seconds % 60} 秒'}';
            final basis = boarding == null ? '两笔交易相隔' : '到本程上车相隔';
            transfer = '同批次前一程为${last.r.scene.label}，$basis $interval（90 分钟内）';
            if (cur.local &&
                cur.ordinaryTu &&
                r.city == '3120' &&
                cur.code == 1 &&
                r.amountFen == 0) {
              discount = '扬州 · 本地普通卡在换乘窗口内公交零元结算';
            }
          }
          if (eligible != null) discount ??= cur.crossDiscount(eligible);
          if (cur.fuzhou && discount != null) transfer = discount;
          if (cur.start != null &&
              cur.start == origin &&
              cur.start! < cur.time &&
              cur.start != cur.boarding) {
            discount = '常州 · 0x1E 预留时间与同批次前一笔起算时间一致';
          }
          if (cur.policy != null) eligible = cur;
          last = cur;
        } else if (!explicitStart) {
          last = eligible = null;
          origin = null;
        }
        if (transfer != null || discount != null || explicitStart) {
          results[r] = BenefitFlags(
            transfer: transfer ?? old?.transfer,
            discount: discount,
            start: explicitStart ? '常州 · 0x1E 预留时间与本笔交易时刻一致' : old?.start,
          );
        }
      }
    }
  }
  return results;
}
