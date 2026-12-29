/// Frozen TripReader TU bus route rules, scoped by accepting transaction city.
///
/// Both the seven-byte record decoder and the standalone six-byte catalog
/// use the same city formulas. Unknown inputs only disable a branch that
/// actually reads them. Source audit and city evidence are recorded in
/// work/upgrade-20261021. No database key or raw record is rewritten.
/// Original L0/a0.smali SHA256: 61cfd977c08834bf791a88fe690caea4639c802abfd878cf40fbdef7bed50b80
///
/// Provenance is the user's locally unpacked TripReader 1.7.17-cn APK. The
/// source audit proves compatibility behavior, not a redistribution license.
/// No upstream license grant for the unpacked application has been verified.
library;

/// Additional ORIGINAL m764r arguments. A missing value never means zero, the
/// issuing city, or today's date. Only paths reading that value become unknown.
class TunionBusDecodeContext {
  final int? rawCity32;
  final int? rawCity36;

  /// Original signed transaction delta in fen: consumption is NEGATIVE.
  /// C0296Y.m694c()/f739n; C0304d.java:2781 negates the 1E amount bytes.
  /// Do not pass the unsigned record amount without its transaction direction.
  final int? amountFen;
  final DateTime? transactionTime;

  /// Full original TU terminal and source-derived carrier. Only the historical
  /// Shenzhen path reads these; a missing value never selects another table.
  final String? terminalId;
  final int? carrierCode;
  final int? classificationCode;

  /// Source caller gate, when the record supplies classification context.
  /// Direct known-bus callers (including 1A) may leave this absent.
  final bool? routeFallbackAllowed;

  /// Original language index: 1 zh-Hans, 2 zh-Hant, 3 English, 4 Japanese.
  final int language;

  const TunionBusDecodeContext({
    this.rawCity32,
    this.rawCity36,
    this.amountFen,
    this.transactionTime,
    this.terminalId,
    this.carrierCode,
    this.classificationCode,
    this.routeFallbackAllowed,
    this.language = 1,
  });

  /// The original caller reads bytes 32/33 and 36/37 independently, even when
  /// a nibble exceeds nine. AF therefore means 175 - (175 ~/ 16) * 6 = 115.
  /// A short record leaves both city inputs unknown; no issuer fallback occurs.
  factory TunionBusDecodeContext.fromCycleRecord(
    List<int> raw, {
    int? amountFen,
    DateTime? transactionTime,
    int language = 1,
  }) {
    int bcdArithmetic(int byte) {
      final unsigned = byte & 0xff;
      return unsigned - (unsigned ~/ 16) * 6;
    }

    int? cityAt(int offset) => raw.length < 48
        ? null
        : bcdArithmetic(raw[offset]) * 100 + bcdArithmetic(raw[offset + 1]);
    return TunionBusDecodeContext(
      rawCity32: cityAt(32),
      rawCity36: cityAt(36),
      amountFen: amountFen,
      transactionTime: transactionTime,
      language: language,
    );
  }
}

/// [field] is the complete seven-byte 1E field (or the equivalent 1A field).
/// Original txLine/pos comprises its first six bytes; the last byte is reserved.
/// The special city -2 is available only when explicitly passed by the caller.
String? decodeTunionCityBusLine({
  required String cityCode,
  required String field,
  String? Function(int code)? shanghaiRouteName,
  TunionBusDecodeContext context = const TunionBusDecodeContext(),
}) {
  if (!_busField.hasMatch(field) ||
      !_busCity.hasMatch(cityCode) ||
      context.language < 1 ||
      context.language > 4) {
    return null;
  }
  try {
    final result = _decodeBusRoute(int.parse(cityCode), () {
      final language = context.language;
      final areaCode = context.rawCity32;
      final secondaryAreaCode = context.rawCity36;
      final amountCents = context.amountFen;
      final stamp = context.transactionTime?.millisecondsSinceEpoch;
      return (
        txLine: field.substring(0, 12).toUpperCase(),
        areaCode: areaCode,
        secondaryAreaCode: secondaryAreaCode,
        amountCents: amountCents,
        timeMs: () => stamp,
        language: language,
        // Shanghai aliases are available only in Simplified Chinese.
        shanghaiRouteName: shanghaiRouteName == null || language != 1
            ? null
            : (code, _) => shanghaiRouteName(code),
        source: _BusRouteSource.record,
      );
    });
    // String.valueOf(toIntOrNull(...)) can produce the literal "null".
    return result == '' || result == 'null' ? null : result;
  } on _MissingBusContext {
    return null;
  }
}

final _busField = RegExp(r'^[0-9A-Fa-f]{14}$');
final _busCity = RegExp(r'^(?:[0-9]{4}|-2)$');

class _MissingBusContext implements Exception {
  const _MissingBusContext();
}

/// Keep missing values distinct from zero until a rule needs that exact input.
T _requireBusInput<T extends Object>(T? value) =>
    value ?? (throw const _MissingBusContext());

enum _BusRouteSource { record, catalog }

/// Resolves a bus route from the hexadecimal TU transaction line field.
///
/// [txLine] is bytes 10 through 15 of the TU transaction, encoded as 12 hex
/// characters. [areaCode] and [secondaryAreaCode] come from BCD byte pairs
/// 32–33 and 36–37. [amountCents] is signed. [language] follows the source:
/// 1 simplified Chinese, 2 traditional Chinese, 3 English, 4 Japanese.
/// All cutoffs are absolute Unix timestamps. Unmatched branches return null.
/// An optional [shanghaiRouteName] supplies a localized Shanghai code lookup.
String? decodeBusRoute({
  required int cityCode,
  required String txLine,
  required int areaCode,
  required int secondaryAreaCode,
  required int amountCents,
  required DateTime date,
  int language = 1,
  String? Function(int code, int language)? shanghaiRouteName,
}) {
  if (txLine.length < 12 || language < 1 || language > 4) return null;
  try {
    return _decodeBusRoute(
      cityCode,
      () => (
        txLine: txLine,
        areaCode: areaCode,
        secondaryAreaCode: secondaryAreaCode,
        amountCents: amountCents,
        timeMs: () => date.millisecondsSinceEpoch,
        language: language,
        shanghaiRouteName: shanghaiRouteName,
        source: _BusRouteSource.catalog,
      ),
    );
  } on FormatException {
    return null;
  }
}

typedef _RouteInput = ({
  String txLine,
  int? areaCode,
  int? secondaryAreaCode,
  int? amountCents,
  int? Function() timeMs,
  int language,
  String? Function(int, int)? shanghaiRouteName,
  _BusRouteSource source,
});

String? _decodeBusRoute(int cityCode, _RouteInput Function() read) {
  // Unrecognized cities never inspect the caller's record. Capture the record
  // once, retaining lazy date access for the standalone catalog.
  late final input = read();
  late final txLine = input.txLine;
  late final language = input.language;
  switch (cityCode) {
    case -2:
    case 2320:
    case 3660:
    case 3740:
    case 3760:
    case 3790:
    case 4730:
    case 5630:
    case 5920:
    case 6650:
      return _routeGeneric(txLine);
    case 1000:
      return _route1000(txLine, language);
    case 1121:
      return _route1121(txLine, language);
    case 1210:
      return _route1210(txLine, language);
    case 1240:
      return _route1240(txLine, language);
    case 1270:
    case 1730:
    case 2240:
    case 2340:
    case 2491:
    case 2720:
    case 3023:
    case 3918:
    case 3990:
    case 4550:
    case 4580:
    case 4790:
    case 4960:
    case 5230:
    case 5540:
    case 5860:
    case 6560:
    case 6620:
    case 6743:
    case 6770:
    case 6840:
    case 7010:
    case 7050:
    case 7310:
    case 7530:
    case 8030:
    case 8250:
    case 8840:
    case 8940:
      return _decimalRoute(txLine);
    case 1340:
      return _route1340(txLine, language);
    case 1380:
      return _route1380(txLine, language);
    case 1410:
      return _route1410(txLine);
    case 1610:
      return _route1610(txLine, language);
    case 1660:
      return _route1660(txLine, language);
    case 1710:
      return _route1710(txLine, language);
    case 1750:
      return _route1750(txLine, language);
    case 1770:
    case 4660:
    case 5150:
    case 5280:
    case 5370:
    case 6610:
    case 7030:
    case 3162: // 靖江市
      return _hexRoute(txLine);
    case 1810:
      return _route1810(txLine);
    case 1910:
      return _route1910(txLine, language, input.amountCents);
    case 2011:
      return _route2011(txLine);
    case 2030:
    case 5220:
    case 5410:
      return _route2030(txLine);
    case 2210:
      return _route2210(txLine, language);
    case 2220:
      return _route2220(txLine, language);
    case 2280:
      return _route2280(txLine);
    case 2330:
      return _route2330(txLine, language);
    case 2410:
      return _route2410(_requireBusInput(input.secondaryAreaCode), txLine);
    case 2420:
      return _route2420(txLine);
    case 2430:
      return _route2430(txLine, input.source);
    case 2640:
      return _route2640(txLine, input.timeMs);
    case 2690:
      return _route2690(txLine, language);
    case 2900:
      return _route2900(
        txLine,
        language,
        input.timeMs,
        input.shanghaiRouteName,
      );
    case 3010:
      return _route3010(txLine, language);
    case 3020:
      return _route3020(txLine, language);
    case 3030:
      return _route3030(txLine, language);
    case 3040:
      return _route3040(txLine, language);
    case 3050:
      return _route3050(_requireBusInput(input.areaCode), txLine, language);
    case 3052:
      return _route3052(txLine, language);
    case 3070:
      return _route3070(txLine, language);
    case 3110:
      return _route3110(txLine, language);
    case 3120:
      return _route3120(
        txLine,
        language,
        input.amountCents,
        input.timeMs,
        input.source,
      );
    case 3140:
      return _route3140(txLine, language, input.timeMs);
    case 3142:
      return _route3142(txLine, language);
    case 3163:
      return _route3163(txLine);
    case 3316: // 淳安县
      return _decimalRoute(txLine);
    case 3320:
      return _route3320(txLine, language);
    case 3330:
      return _route3330(txLine, language);
    case 3360:
      return _route3360(txLine);
    case 3370:
      return _route3370(txLine, language, input.timeMs);
    case 3380:
      return _route3380(txLine, language);
    case 3410:
      return _route3410(txLine, language);
    case 3430:
      return _route3430(txLine);
    case 3450:
      return _route3450(txLine);
    case 3610:
      return _route3610(txLine);
    case 3615:
    case 6630:
    case 6690:
      return _route3615(txLine);
    case 3630:
      return _route3630(txLine, language);
    case 3640:
      return _route3640(txLine, language);
    case 3650:
      return _route3650(txLine, language);
    case 3670:
    case 5910:
    case 7950:
      return _route3670(txLine);
    case 3710:
    case 4980:
      return _route3710(txLine);
    case 3720:
      return _route3720(txLine, language);
    case 3750:
      return _route3750(txLine, language);
    case 3770:
      return _route3770(txLine, language);
    case 3810:
      return _route3810(txLine);
    case 3910:
      return _route3910(txLine);
    case 3930:
      return _route3930(txLine, language);
    case 3950:
      return _route3950(txLine);
    case 4210:
      return _route4210(txLine, language);
    case 4220:
      return _route4220(txLine);
    case 4240:
      return _route4240(txLine, language);
    case 4330:
      return _route4330(txLine);
    case 4370:
      return _route4370(txLine);
    case 4510:
      return _route4510(txLine, language);
    case 4520:
      return _route4520(txLine, language);
    case 4540:
      return _route4540(txLine);
    case 4630:
      return _route4630(txLine, language);
    case 4680:
      return _route4680(txLine, language);
    case 4710:
      return _route4710(txLine, language);
    case 4750:
      return _route4750(txLine);
    case 4770:
      return _route4770(txLine);
    case 4910:
      return _route4910(txLine, language);
    case 4930:
      return _route4930(txLine, language);
    case 5060:
    case 5570:
    case 6320:
      return _route5060(txLine);
    case 5110:
      return _route5110(txLine, language);
    case 5130:
      return _route5130(txLine);
    case 5510:
      return _route5510(txLine);
    case 5550:
      return _route5550(txLine);
    case 5620:
      return _route5620(txLine);
    case 5840:
      return _route5840(txLine, input.source);
    case 5850:
      return _route5850(txLine, language);
    case 6110:
      return _route6110(txLine, language);
    case 6140:
      return _route6140(txLine, language, input.amountCents);
    case 6410:
      return _route6410(txLine, language);
    case 6550:
      return _route6550(txLine, language);
    case 6580:
      return _route6580(txLine, language);
    case 6584:
      return _route6584(txLine);
    case 6670:
      return _route6670(txLine);
    case 6710:
    case 8730:
      return _route6710(txLine);
    case 6730:
      return _route6730(txLine);
    case 6810:
      return _route6810(txLine, language);
    case 6900:
      return _route6900(txLine, language);
    case 7380:
      return _route7380(txLine);
    case 7710:
      return _route7710(txLine);
    case 7904:
      return _route7904(txLine, language);
    case 7910:
      return _route7910(txLine, language);
    case 7990:
      return _route7990(txLine);
    case 8040:
      return _route8040(txLine, language);
    case 8210:
      return _route8210(txLine, language);
    case 8510:
      return _route8510(txLine, language);
    case 8590:
      return _route8590(txLine);
    case 8710:
      return _route8710(txLine, language);
    case 8810:
      return _route8810(txLine, language);
    default:
      return null;
  }
}

final _routeIntegerCharacters = RegExp(r'^[+-]?[0-9A-Za-z]+$');

int? _tryParseRouteInteger(String value, [int radix = 10]) {
  if (!_routeIntegerCharacters.hasMatch(value)) return null;
  final parsed = int.tryParse(value, radix: radix);
  if (parsed == null || parsed < -0x80000000 || parsed > 0x7fffffff) {
    return null;
  }
  return parsed;
}

// Most cities read a nonzero decimal number from the first four digits.
// Keep each city's slice and radix explicit when they differ. Some rules
// distinguish a parsed zero from a missing number and must bypass this gate.
int? _nonzeroRouteNumber(
  String txLine, {
  int start = 0,
  int length = 4,
  int radix = 10,
}) {
  final number = _tryParseRouteInteger(
    txLine.substring(start, start + length),
    radix,
  );
  return number == 0 ? null : number;
}

int _parseRouteInteger(String value, int radix) =>
    _tryParseRouteInteger(value, radix) ??
    (throw FormatException('Invalid route number', value));

String _trimRouteZeros(String value) {
  var start = 0;
  while (start < value.length && value.codeUnitAt(start) == 48) {
    start++;
  }
  return value.substring(start);
}

// 3660 淮北市, 3740 宿州市, 3760 六安市, 3790 池州市, 4730 临沂市, 5630 郴州市, 5920 茂名市, 6650 乐山市
// -2 通用分支, 2320 盘锦市
String? _routeGeneric(String txLine) {
  late final slice1to4 = txLine.substring(1, 4);
  if ((txLine.codeUnitAt(0) == 48) && (slice1to4 != "000")) {
    return _trimRouteZeros(slice1to4);
  }
  return null;
}

// Shared labels follow the source language order. Spaces distinguish a prefix
// from a suffix, even where the Chinese text is identical.
const _tourPrefix = ["游", "遊", "You ", "遊"];
const _expressPrefix = ["快", "快", "Kuai ", "快"];
const _nightPrefix = ["夜", "夜", "Ye ", "夜"];
const _specialPrefix = ["专", "專", "Zhuan ", "専"];
const _expressSuffix = ["快", "快", " Kuai", "快"];
const _sectionSuffix = ["区间", "區間", " Qujian", "区間"];
const _branchSuffix = ["支", "支", " Zhi", "支"];
const _lineSuffix = ["号线", "號線", "", "号線"];

// 1000 北京市
String? _route1000(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final section = _sectionSuffix[language - 1];
  late final express = _expressSuffix[language - 1];
  late final direct = const [
    "快速直达专线",
    "快速直達專線",
    "Kuaisu Zhida ",
    "快速直達専線",
  ][language - 1];
  late final special = const ["特", "特", "Te ", "特"][language - 1];
  late final inner = const ["内", "內", " Nei", "内"][language - 1];
  late final outer = const ["外", "外", " Wai", "外"][language - 1];
  late final thousands = (routeNumber ~/ 1000);
  late final lastFour = txLine.substring(8, 12);
  late final other =
      "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
  late final daxing = const ["兴", "興", "Xing ", "興"][language - 1];
  late final shunyi = const ["顺", "順", "Shun ", "順"][language - 1];
  late final airport = const ["空港", "空港", "Konggang ", "空港"][language - 1];
  String daxingRoute() {
    return switch (lastThreeDigits) {
      1 || 2 =>
        "${const ["兴航城", "興航城", "Xinghangcheng ", "興航城"][language - 1]}$lastThreeDigits",
      36 => const ["兴环一线", "興環一線", "Xinghuan 1", "興環一線"][language - 1],
      60 => const ["兴西环线", "興西環線", "Xingxi Huanxian", "興西環線"][language - 1],
      330 => const ["兴环二线", "興環二線", "Xinghuan 2", "興環二線"][language - 1],
      680 => "${daxing}68",
      720 => "${daxing}72$inner",
      721 => "${daxing}72$outer",
      _ => "$daxing$lastThreeDigits",
    };
  }

  String shuttleRoute() => switch (lastThreeDigits) {
    1 => const ["燕郊专线", "燕郊專線", "Yanjiao Zhuanxian", "燕郊専線"][language - 1],
    113 => const ["集体出行3", "集體出行3", "Jitichuxing 3", "集体出行3"][language - 1],
    121 => const [
      "北京密码通勤班车",
      "北京密碼通勤班車",
      "Beijing Mima Tongqin",
      "北京密碼通勤班車",
    ][language - 1],
    122 => const ["高家坡班车", "高家坡班車", "Gaojiapo Banche", "高家坡班車"][language - 1],
    404 => const [
      "北京朝阳站地铁摆渡车",
      "北京朝陽站地鐵擺渡車",
      "Beijing Chaoyang Station Subway Shuttle",
      "北京朝陽駅地下鉄シャトル",
    ][language - 1],
    405 => const [
      "北京丰台站夜间摆渡车",
      "北京豐台站夜間擺渡車",
      "Beijing Fengtai Station Night Shuttle",
      "北京豊台駅夜間シャトル",
    ][language - 1],
    406 => const [
      "副中心三大建筑摆渡车",
      "副中心三大建築擺渡車",
      "Fuzhongxin Shuttle",
      "副中心三大建築シャトル",
    ][language - 1],
    903 => const [
      "北京妇产医院东院专线",
      "北京婦產醫院東院專線",
      "Beijing Fuchanyiyuan Dongyuan Zhuanxian",
      "北京婦産医院東院専線",
    ][language - 1],
    904 => const [
      "少年宫专线",
      "少年宮專線",
      "Children's Palace Zhuanxian",
      "少年宮専線",
    ][language - 1],
    _ => other,
  };

  String commuterRoute() => switch (lastThreeDigits) {
    100 => const [
      "凤河营通勤班车",
      "鳳河營通勤班車",
      "Tongqin Fengheying",
      "通勤鳳河営",
    ][language - 1],
    833 => const ["通勤朱家坟", "通勤朱家墳", "Tongqin Zhujiafen", "通勤朱家墳"][language - 1],
    844 => const ["通勤礼贤", "通勤禮賢", "Tongqin Lixian", "通勤礼賢"][language - 1],
    848 => const ["通勤海子角", "通勤海子角", "Tongqin Haizijiao", "通勤海子角"][language - 1],
    890 => const [
      "通勤苹果园",
      "通勤蘋果園",
      "Tongqin Pingguoyuan",
      "通勤蘋果園",
    ][language - 1],
    917 => const [
      "通勤东湖港",
      "通勤東湖港",
      "Tongqin Donghugang",
      "通勤東湖港",
    ][language - 1],
    918 => const ["通勤关上", "通勤關上", "Tongqin Guanshang", "通勤関上"][language - 1],
    951 => const [
      "通勤石花洞",
      "通勤石花洞",
      "Tongqin Shihuadong",
      "通勤石花洞",
    ][language - 1],
    955 => const [
      "通勤东方太阳城",
      "通勤東方太陽城",
      "Tongqin Dongfangtaiyangcheng",
      "通勤東方太陽城",
    ][language - 1],
    969 => const ["通勤向阳", "通勤向陽", "Tongqin Xiangyang", "通勤向陽"][language - 1],
    _ =>
      "$lastThreeDigits${const ["通勤快车", "通勤快車", " Commuter Express", "通勤快車"][language - 1]}",
  };

  String directRoute() {
    if (lastThreeDigits == 908) {
      return const ["儿研所专线", "兒研所專線", "Eryansuo Zhuanxian", "児研所専線"][language -
          1];
    }
    if (lastThreeDigits == 911) {
      return const [
        "北京后花园临线",
        "北京後花園臨線",
        "Beijing Houhuayuan Linxian",
        "北京後花園臨線",
      ][language - 1];
    }
    final number = switch (lastThreeDigits) {
      21 => 139,
      25 => 25,
      52 => 52,
      61 => 61,
      81 => 81,
      103 => 21,
      104 => 36,
      120 => 141,
      153 => 153,
      157 => 157,
      159 => 213,
      160 => 160,
      161 => 161,
      163 => 163,
      165 => 165,
      183 => 183,
      202 => 22,
      203 => 23,
      207 => 207,
      210 => 91,
      211 => 211,
      213 => 109,
      215 => 215,
      302 => 24,
      305 => 45,
      310 => 97,
      315 => 120,
      318 => 131,
      325 => 145,
      326 => 146,
      329 => 181,
      330 => 182,
      403 => 26,
      404 => 39,
      412 => 178,
      413 => 179,
      503 => 15,
      706 => 54,
      806 => 58,
      807 => 59,
      903 => 35,
      907 => 94,
      921 => 201,
      923 => 203,
      _ => null,
    };
    return number == null ? direct : '$direct$number';
  }

  switch (lastFour) {
    case "0001":
      return switch (thousands) {
        0 || 30 || 50 => lastThreeDigits.toString(),
        2 => "$lastThreeDigits$section",
        11 => switch (lastThreeDigits) {
          1 => const [
            "雄安高铁巴士1线",
            "雄安高鐵巴士1線",
            "Xiong'an Gaotie Bus 1",
            "雄安高鉄バス1号",
          ][language - 1],
          2 => const [
            "雄安高铁巴士2线",
            "雄安高鐵巴士2線",
            "Xiong'an Gaotie Bus 2",
            "雄安高鉄バス2号",
          ][language - 1],
          52 => const [
            "雄安高铁巴士2线旅游专线",
            "雄安高鐵巴士2線旅遊專線",
            "Xiong'an Gaotie Bus 2 Tourist Line",
            "雄安高鉄バス2号観光線",
          ][language - 1],
          _ => null,
        },
        12 =>
          "${const ["通医专线", "通醫專線", "Tongyi Zhuanxian ", "通医専線"][language - 1]}$lastThreeDigits",
        13 => switch (lastThreeDigits) {
          501 => const [
            "朝阳文旅公交专线",
            "朝陽文旅公交專線",
            "Chaoyang Wenlu Bus",
            "朝陽文旅バス",
          ][language - 1],
          502 => const [
            "朝阳文旅公交专线区间",
            "朝陽文旅公交專線區間",
            "Chaoyang Wenlu Bus Qujian",
            "朝陽文旅バス区間",
          ][language - 1],
          _ =>
            "${const ["通游专线", "通遊專線", "Tongyou Zhuanxian ", "通遊専線"][language - 1]}$lastThreeDigits",
        },
        21 => "C$lastThreeDigits",
        22 => "F$lastThreeDigits",
        23 => "X$lastThreeDigits",
        24 => "${_specialPrefix[language - 1]}$lastThreeDigits",
        28 => lastThreeDigits == 101 ? "S101" : other,
        29 => "T$lastThreeDigits",
        31 => "${const ["房", "房", "Fang ", "房"][language - 1]}$lastThreeDigits",
        32 => "Y$lastThreeDigits",
        33 => "M$lastThreeDigits",
        34 => "H$lastThreeDigits",
        37 => commuterRoute(),
        38 => directRoute(),
        40 => shuttleRoute(),
        42 => "${const ["临", "臨", "Lin ", "臨"][language - 1]}$lastThreeDigits",
        43 => "$special$lastThreeDigits",
        51 => "$lastThreeDigits$inner",
        52 => "$lastThreeDigits$outer",
        55 => "$special$lastThreeDigits$inner",
        56 => "$special$lastThreeDigits$outer",
        57 => "$lastThreeDigits$express$inner",
        58 => "$lastThreeDigits$express$outer",
        60 => "$lastThreeDigits$express",
        62 => "${_nightPrefix[language - 1]}$lastThreeDigits",
        _ => other,
      };
    case "0012":
      return "T$lastThreeDigits";
    case "0013" when thousands == 24:
      return "${_specialPrefix[language - 1]}$lastThreeDigits";
    case "0014":
      return "${const ["运通", "運通", "Yuntong ", "運通"][language - 1]}$lastThreeDigits";
    case "001F":
    case "0020":
      if ((lastThreeDigits < 1) || (lastThreeDigits >= 80)) {
        return "${const ["郊", "郊", "Jiao ", "郊"][language - 1]}$lastThreeDigits";
      }
      return "${const ["密", "密", "Mi ", "密"][language - 1]}$lastThreeDigits";
    case "0021":
      return "${const ["昌", "昌", "Chang ", "昌"][language - 1]}$lastThreeDigits";
    case "0023":
    case "0024":
      return daxingRoute();
    case "0027":
      return "${const ["通", "通", "Tong ", "通"][language - 1]}$lastThreeDigits";
    case "002C":
      return switch (routeNumber) {
        21012 => "${shunyi}42",
        22074 => const [
          "国门智慧城专线",
          "國門智慧城專線",
          "Guomen Zhihuicheng Zhuanxian",
          "国門智慧城専線",
        ][language - 1],
        57566 => "${shunyi}73",
        _ => "$shunyi$lastThreeDigits",
      };
    case "002D":
      return switch (routeNumber) {
        71 => "${airport}10",
        72 => "${airport}15",
        74 => "${airport}11",
        75 => "${airport}5$section",
        83 => "${airport}3$section",
        < 61 || >= 100 => other,
        _ => "$airport${lastThreeDigits - 60}",
      };
    case "002E":
      return "${const ["平", "平", "Ping ", "平"][language - 1]}$lastThreeDigits";
    case "002F":
      if (routeNumber == 53090) {
        return const ["平谷–三河", "平谷–三河", "Pinggu–Sanhe", "平谷–三河"][language - 1];
      }
      return "${const ["郊", "郊", "Jiao ", "郊"][language - 1]}$lastThreeDigits";
    default:
      return other;
  }
}

// 1121 天津市
String? _route1121(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final rapid = const ["快速", "快速", "Kuaisu ", "快速"][language - 1];
  late final sightseeing = const ["观光", "觀光", "Guanguang ", "観光"][language - 1];
  late final lastTwoDigits = routeNumber.remainder(100);
  if (txLine.substring(8, 12) != "0004") {
    return (routeNumber.remainder(1000)).toString();
  }
  return switch (routeNumber) {
    748 => const ["大沙河专线", "大沙河專線", "Dashahe Bus", "大沙河専線"][language - 1],
    >= 7401 && < 7409 =>
      "${const ["宝", "寶", "Bao ", "宝"][language - 1]}${lastTwoDigits + 1}",
    >= 7409 && < 7415 =>
      "${const ["蓟", "薊", "Ji ", "薊"][language - 1]}${lastTwoDigits - 8}",
    8001 => "${sightseeing}1",
    8002 => "${sightseeing}2",
    8203 => "${sightseeing}3",
    8101 => "${rapid}1",
    8102 => "${rapid}2",
    _ => (routeNumber.remainder(1000)).toString(),
  };
}

// 1210 石家庄市
String? _route1210(String txLine, int language) {
  final first = _tryParseRouteInteger(txLine.substring(0, 4));
  final number = first == 0
      ? _tryParseRouteInteger(txLine.substring(4, 8))
      : first;
  if (number == null) return null;
  if (number == 725) return "72";
  if (number >= 1 && number < 1000) return number.toString();
  if (number == 5206) return "206";
  if (number == 5555) {
    return const ["机场公交专线", "機場專線", "Airport Bus", "空港バス"][language - 1];
  }
  if (number >= 5001 && number < 6000) {
    final express = _expressPrefix[language - 1];
    return "$express${number.remainder(1000)}";
  }
  if (number == 9901 || number == 9902) {
    final ring = const ["2环", "2環", "2-huan ", "2環"][language - 1];
    return "$ring${number - 9900}";
  }
  return null;
}

// 1240 唐山市
String? _route1240(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(4, 8));
  if (routeNumber == null) return null;
  late final tour = _tourPrefix[language - 1];
  return switch (routeNumber) {
    6013 => "D03",
    6014 => "D02",
    6015 => "D01${_branchSuffix[language - 1]}",
    8701 => "K3",
    9001 => "D01",
    19 => "${tour}5",
    40 => "${tour}6",
    63 => "${tour}7",
    < 1 || >= 1000 => null,
    _ => routeNumber.toString(),
  };
}

// 8840 哈密市, 8940 喀什地区
// 1270 邯郸市, 1730 吕梁市, 2240 抚顺市, 2340 朝阳市, 2491 延吉市, 2720 佳木斯市, 3023 宜兴市, 3918 平潭县, 3990 漳州市, 4550 东营市, 4580 潍坊市, 4790 莱芜区, 4960 安阳市, 5230 十堰市, 5540 衡阳市, 5860 汕头市, 6560 攀枝花市, 6620 遂宁市, 6743 阆中市, 6770 雅安市, 6840 西昌市, 7010 贵阳市, 7050 铜仁市, 7310 昆明市, 7530 保山市, 8030 商洛市, 8250 天水市
String? _decimalRoute(String txLine) => _nonzeroRouteNumber(txLine)?.toString();

// 1340 保定市
String? _route1340(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  if (routeNumber == null) return null;
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final tour = _tourPrefix[language - 1];
  late final section = _sectionSuffix[language - 1];
  late final xiongxian = const ["雄县", "雄縣", "Xiongxian ", "雄県"][language - 1];
  late final xiongan = const ["雄安", "雄安", "Xiong'an ", "雄安"][language - 1];
  late final newRoute = const ["新", "新", "Xin ", "新"][language - 1];
  if (txLine.substring(8, 11) == "900") {
    return switch (routeNumber) {
      0 => null,
      323 => "313",
      317 => "607",
      318 => "608",
      642 => "641$section",
      643 => "641${const ["夜间", "夜間", " Night", "夜間"][language - 1]}",
      1 => const [
        "雄安公交1号线",
        "雄安公交1號線",
        "Xiong'an Bus Line 1",
        "雄安バス1号線",
      ][language - 1],
      >= 2 && < 7 => "$xiongxian${routeNumber + 100}",
      111 => "$xiongan${newRoute}1",
      112 => "$xiongan${newRoute}2",
      113 => "${xiongxian}201",
      115 => "602",
      _ => routeNumber.toString(),
    };
  }
  return switch (routeNumber) {
    10011 => "10$section",
    113 => "13$section",
    1001 => "K1",
    2002 => "K2",
    1 => "106",
    4111 => "801",
    7111 => "805",
    2541 => "813",
    11000 => "815",
    8451 => "818",
    10001 => "902",
    7001 => "${tour}1",
    7402 => "${tour}2",
    7555 => "${tour}3",
    25000 => "${tour}5",
    >= 11001 && < 11004 =>
      "${const ["阜平", "阜平", "Fuping ", "阜平"][language - 1]}${lastThreeDigits + 100}",
    _ when lastThreeDigits == 0 => null,
    _ => lastThreeDigits.toString(),
  };
}

// 1380 张家口市
String? _route1380(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    >= 1 && < 1000 => routeNumber.toString(),
    3011 => "301${const ["北", "北", " North", "北"][language - 1]}",
    3012 => "301${const ["南", "南", " South", "南"][language - 1]}",
    < 3101 || >= 3104 => null,
    _ => "K${routeNumber.remainder(10)}",
  };
}

// 1410 承德市
String? _route1410(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (routeNumber == 4001) {
    return "K1";
  }
  return routeNumber.toString();
}

// 1610 太原市
String? _route1610(String txLine, int language) {
  // Route IDs are case-sensitive. Only named routes and branches use language.
  const aliases = {
    "0012": "13",
    "0016": "864",
    "001B": "1",
    "001C": "412",
    "001E": "813",
    "0022": "57",
    "0023": "39",
    "0028": "7",
    "002A": "16",
    "002B": "330",
    "002C": "17",
    "002D": "803",
    "002F": "611",
    "0030": "855",
    "0034": "822",
    "0035": "831",
    "003A": "50",
    "003B": "52",
    "003C": "809",
    "003D": "859",
    "003E": "72",
    "0043": "15",
    "0046": "835",
    "0048": "80",
    "0049": "4",
    "004A": "77",
    "004B": "817",
    "004D": "838",
    "004E": "837",
    "0052": "840",
    "0054": "851",
    "0055": "21",
    "0056": "816",
    "0058": "825",
    "0059": "858",
    "005A": "58",
    "005C": "606",
    "005D": "619",
    "0060": "618",
    "0062": "3",
    "0063": "27",
    "0064": "65",
    "0066": "76",
    "0067": "823",
    "0068": "870",
    "0069": "9",
    "006A": "11",
    "006B": "23",
    "006D": "843",
    "006E": "410",
    "0070": "814",
    "0072": "863",
    "0073": "70",
    "0076": "820",
    "0078": "873",
    "007A": "55",
    "007B": "19",
    "007C": "81",
    "007E": "301",
    "0081": "318",
    "0082": "319",
    "0083": "38",
    "0084": "849",
    "0085": "850",
    "0087": "834",
    "008A": "2",
    "008C": "36",
    "008D": "37",
    "0090": "73",
    "0094": "805",
    "0095": "610",
    "0096": "56",
    "0099": "10",
    "009A": "71",
    "009C": "6",
    "009E": "61",
    "009F": "875",
    "00A0": "25",
    "00A3": "877",
    "00A5": "880",
    "00A9": "51",
    "00AA": "824",
    "00AB": "861",
    "00AC": "868",
    "00AE": "103",
    "00AF": "105",
    "00B1": "602",
    "00B2": "869",
    "00B3": "876",
    "00B4": "801",
    "00B5": "808",
    "00B7": "69",
    "00B8": "832",
    "00B9": "615",
    "00BA": "807",
    "00BB": "865",
    "00BC": "827",
    "00BD": "829",
    "00BE": "830",
    "00C3": "839",
    "00C5": "857",
    "00C6": "903",
    "00C8": "501",
    "00C9": "905",
    "00CD": "K3",
    "00CF": "310",
    "00D0": "311",
    "00D1": "201",
    "00D6": "901",
    "00D8": "902",
    "00DB": "904",
    "00DD": "79",
    "00DE": "308",
    "00DF": "856",
    "00E0": "804",
    "00E3": "K2",
    "00EA": "502",
    "00ED": "303",
    "00EE": "304",
    "00F0": "306",
    "00F3": "909",
    "00FA": "836",
    "0111": "84",
    "0115": "911",
    "0119": "910",
    "011E": "S2",
    "011F": "S3",
    "0121": "Y1",
    "0123": "S4",
    "0126": "S15",
    "0127": "Y3",
    "012B": "914",
    "012C": "S10",
    "012D": "S11",
    "012E": "S14",
    "012F": "53",
    "0130": "S7",
    "0132": "912",
    "0133": "82",
    "0138": "333",
    "0139": "331",
    "013B": "332",
    "013D": "Z003",
    "013E": "Z004",
    "013F": "Z005",
    "0148": "S16",
    "0149": "916",
    "014F": "917",
    "0150": "G1",
    "0151": "G2",
    "0152": "G3",
    "0153": "G4",
    "0154": "G5",
    "0155": "G7",
    "0156": "G6",
    "015E": "86",
  };
  final code = txLine.substring(0, 4);
  late final branch = _branchSuffix[language - 1];
  return aliases[code] ??
      switch (code) {
        "0042" => "12$branch",
        "0057" => "816$branch",
        "0061" => "618$branch",
        "0065" => "65$branch",
        "0077" => "820$branch",
        "008B" => "2$branch",
        "008E" || "008F" => "821$branch",
        "0097" => const [
          "安广专线",
          "安廣專線",
          "An Guang Zhuanxian",
          "安広専線",
        ][language - 1],
        "00C7" => "903$branch",
        "00CC" => "835$branch",
        "00D7" => "901$branch",
        "00F7" => "606$branch",
        "00FB" => "834$branch",
        "0134" => "56$branch",
        "013C" => const [
          "天龙山景区摆渡",
          "天龍山景區擺渡",
          "Tianlongshan Shuttle Bus",
          "天竜山シャトルバス",
        ][language - 1],
        "0141" => "322$branch",
        "014C" => "839$branch",
        _ => null,
      };
}

// 1660 长治市
String? _route1660(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final tour = _tourPrefix[language - 1];
  late final special = _specialPrefix[language - 1];
  return switch (routeNumber) {
    2003 => "${tour}3",
    2005 => const ["五福专线", "五福專線", "Wufu Bus", "五福専線"][language - 1],
    4002 => "${tour}2",
    5001 => "${special}2",
    9030 => "${tour}903",
    1001 => "${tour}1",
    1002 => "${special}1",
    _ => routeNumber.toString(),
  };
}

// 1710 忻州市
String? _route1710(String txLine, int language) {
  late final hexCode = _tryParseRouteInteger("2${txLine.substring(0, 4)}", 16);
  late final lastThreeDigits = hexCode!.remainder(1000);
  if ((hexCode == null) || (lastThreeDigits == 0)) {
    return null;
  }
  return switch (lastThreeDigits) {
    888 => const ["旅游公交", "旅遊公交", "Tourist Bus", "観光バス"][language - 1],
    999 => const ["度假区公交专线", "度假區公交專線", "Tourist Bus", "観光バス"][language - 1],
    _ => lastThreeDigits.toString(),
  };
}

// 1750 晋中市
String? _route1750(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  late final branch = _branchSuffix[language - 1];
  late final hundreds = (routeNumber ~/ 100);
  late final lastTwoDigits = routeNumber.remainder(100);
  late final yushe = const ["榆社", "榆社", "Yushe ", "楡社"][language - 1];
  return switch (routeNumber) {
    40 => const ["双休线路", "雙休線路", "Weekend Line", "週末線"][language - 1],
    1903 => "903$branch",
    2502 => "25",
    3202 => "202",
    3402 => "34",
    9907 => "801",
    905 => "Z1",
    906 => "Z2",
    8001 => "8",
    8002 => "8$branch",
    9011 => "901",
    9012 => "901$branch",
    _ when hundreds == 99 => "T$lastTwoDigits",
    _ when hundreds == 70 => "$yushe$lastTwoDigits",
    _ when hundreds == 71 => "$yushe$lastTwoDigits$branch",
    <= 1000 => routeNumber.toString(),
    _ when lastTwoDigits == 1 => hundreds.toString(),
    _ when lastTwoDigits == 2 => "$hundreds$branch",
    _ => routeNumber.toString(),
  };
}

// 1770 临汾市, 4660 滨州市, 5150 信阳市, 5280 襄阳市, 5370 荆州市, 6610 广元市, 7030 遵义市
String? _hexRoute(String txLine) =>
    _nonzeroRouteNumber(txLine, radix: 16)?.toString();

// 1810 运城市
String? _route1810(String txLine) {
  late final slice0to3 = txLine.substring(0, 3);
  if ((txLine.codeUnitAt(0) == 48) && (slice0to3 != "000")) {
    return _trimRouteZeros(slice0to3);
  }
  return null;
}

// 1910 呼和浩特市
String? _route1910(String txLine, int language, int? amountCents) {
  late final firstRing = const ["一环", "一環", "Yihuan ", "一環"][language - 1];
  late final line = _lineSuffix[language - 1];
  late final secondRing = const ["二环", "二環", "Erhuan ", "二環"][language - 1];
  late final night = const ["夜间", "夜間", "Yejian ", "夜間"][language - 1];
  late final isFiveYuan = _requireBusInput(amountCents) == -500;

  String? ordinaryRoute() {
    final hexCode = _tryParseRouteInteger(
      String.fromCharCode(txLine.codeUnitAt(3)),
      16,
    );

    if (hexCode == null || hexCode < 1 || hexCode > 10) return null;
    final digit = hexCode - 1;
    return switch (txLine.substring(0, 3)) {
      "000" => digit.toString(),
      "008" => "1$digit",
      "00C" => "2$digit",
      "010" => "3$digit",
      "014" => "4$digit",
      "018" => "5$digit",
      "01C" => "6$digit",
      "020" => "7$digit",
      "024" => "8$digit",
      "028" => "9$digit",
      "204" => "10$digit",
      "208" => "11$digit",
      "20C" => "12$digit",
      "304" => "20$digit",
      "404" => "30$digit",
      _ => null,
    };
  }

  return switch (txLine.substring(0, 4)) {
    "2084" => isFiveYuan ? "113" : "${firstRing}1$line",
    "2085" => "${firstRing}2$line/114",
    "2087" => "K2/116",
    "2088" => "K3/117",
    "2089" => isFiveYuan ? "118" : "K4",
    "208A" => isFiveYuan ? "119" : "K5",
    "20C1" => "K6/120",
    "2101" => "130",
    "2102" => "S1",
    "2103" => "S2",
    "2104" => "S3",
    "2105" => "S4",
    "2108" => "32",
    "210A" => "S6",
    "2181" => "S5",
    "2281" => "S35",
    "2282" => "S36",
    "2284" => "S38",
    "2285" => "S39",
    "2287" => "S7",
    "2289" => "S9",
    "3041" => "S11",
    "3042" => "201/S12",
    "3043" => "202/S13",
    "3044" => "203/S14",
    "3046" => "205/S16",
    "3047" => "206/S17",
    "3049" => "208/S19",
    "304A" => isFiveYuan ? "209" : "S20",
    "3082" => "S22",
    "3083" => "S23",
    "3084" => "S24",
    "3085" => "S25",
    "3086" => "S26",
    "3088" => "S28",
    "3089" => "S29",
    "308A" => "S30",
    "30C2" => "S43",
    "30C4" => "S32",
    "30C6" => "S41",
    "30C7" => "S34",
    "3141" => "K7",
    "3142" => "K1",
    "3143" => "${secondRing}1$line",
    "3144" => "${secondRing}2$line",
    "3145" => "${night}2$line",
    "3146" => "${night}1$line",
    "3147" => "${night}3$line",
    "3148" => "${night}4$line",
    "3149" => "${night}5$line",
    "314A" => "${night}6$line",
    "3181" => "${night}7$line",
    "3182" => "${night}8$line",
    _ => ordinaryRoute(),
  };
}

// 2011 二连浩特市
String? _route2011(String txLine) {
  final number = _tryParseRouteInteger(txLine.substring(0, 4));
  if (number == null || number < 1101 || number >= 1110) return null;
  return number.remainder(10).toString();
}

// 2030 乌兰察布市, 5220 黄石市, 5410 恩施州
String? _route2030(String txLine) =>
    _nonzeroRouteNumber(txLine, length: 2)?.toString();

// 2210 沈阳市
String? _route2210(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, start: 4);
  if (routeNumber == null) return null;
  late final branch = _branchSuffix[language - 1];
  return switch (routeNumber) {
    1 || 2 => const ["环路", "環路", "Huanlu", "環路"][language - 1],
    3 => const ["铁西新区一线", "鐵西新區一線", "Tiexi Xinqu 1", "鉄西新区一線"][language - 1],
    4 => const ["铁西新区二线", "鐵西新區二線", "Tiexi Xinqu 2", "鉄西新区二線"][language - 1],
    7 => const ["观光巴士1号线", "觀光巴士1號線", "Tourist Bus 1", "観光バス1号線"][language - 1],
    8 => const ["浑南新区一线", "渾南新區一線", "Hunnan Xinqu 1", "渾南新区一線"][language - 1],
    9 => const [
      "预备役号专线",
      "預備役號專線",
      "Yubeiyihao Zhuanxian",
      "予備役号専線",
    ][language - 1],
    10 => const [
      "浑河雷锋号南线",
      "渾河雷鋒號南線",
      "Hunhe Leifenghao South",
      "渾河雷鋒号南線",
    ][language - 1],
    1155 => "155$branch",
    >= 1100 && < 1200 => "V${routeNumber.remainder(1000)}",
    1800 => "800",
    3128 => "128$branch",
    4306 => "306",
    _ => routeNumber.toString(),
  };
}

// 2220 大连市
String? _route2220(String txLine, int language) {
  final firstFour = txLine.substring(0, 4);
  final decimal = firstFour.startsWith('0')
      ? null
      : _tryParseRouteInteger(firstFour);
  final routeNumber = decimal ?? _parseRouteInteger(firstFour, 16);
  late final changhe = const ["昌赫", "昌赫", "Changhe ", "昌赫"][language - 1];
  return switch (routeNumber) {
    1002 || 2235 || 2238 || 2239 || 2241 || 3128 => "2001",
    1004 => "1108",
    1010 => "1102",
    1015 || 1033 => "2002",
    1017 => "1301",
    1021 => "2003",
    1023 => "1012",
    1034 => "2007",
    1035 => "2002K",
    2002 => "${const ["开发区", "開發區", "Kaifaqu ", "開発区"][language - 1]}2",
    2901 ||
    2902 => const ["开发区公交", "開發區公交", "Kaifaqu Bus", "開発区バス"][language - 1],
    3103 => "${const ["金州", "金州", "Jinzhou ", "金州"][language - 1]}103",
    3113 => "${changhe}801",
    3114 => "${changhe}805",
    3115 => "${changhe}803",
    3116 => const ["金石滩公交", "金石灘公交", "Jinshitan Bus", "金石灘バス"][language - 1],
    3117 => "${changhe}802",
    3118 => "${changhe}806",
    3119 => "${changhe}807",
    3121 => "${changhe}809",
    3122 => "2004",
    3811 => "${changhe}811",
    >= 5001 && < 5007 => const [
      "旅顺公交",
      "旅順公交",
      "Lushun Bus",
      "旅順バス",
    ][language - 1],
    _ => routeNumber.toString(),
  };
}

// 2280 营口市
String? _route2280(String txLine) {
  final length = txLine.substring(4, 8) == '0000' ? 2 : 4;
  return _nonzeroRouteNumber(txLine, length: length)?.toString();
}

// 2330 铁岭市
String? _route2330(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  if (routeNumber >= 1 && routeNumber < 6) {
    return "$routeNumber${const ["环", "環", " Huan", "環"][language - 1]}";
  }
  if ((routeNumber < 10) ||
      ((routeNumber >= 9991) || (routeNumber.remainder(10) != 0))) {
    return null;
  }
  return ((routeNumber ~/ 10)).toString();
}

// 2410 长春市
String? _route2410(int secondaryAreaCode, String txLine) {
  if (secondaryAreaCode == 2420) {
    final number = _nonzeroRouteNumber(txLine, radix: 16);
    return number?.remainder(1000).toString();
  }
  return _decimalRoute(txLine);
}

// 2420 吉林市
String? _route2420(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final lastThreeDigits = hexFirstFour!.remainder(1000);
  if ((hexFirstFour == null) || (lastThreeDigits == 0)) {
    return null;
  }
  if (lastThreeDigits == 146) {
    return "46";
  }
  return lastThreeDigits.toString();
}

// 2430 四平市
String? _route2430(String txLine, _BusRouteSource source) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final lastThreeDigits = routeNumber.remainder(1000);
  // The record route keeps a boxed zero. The catalog treats it as a miss.
  if (hexFirstFour == null ||
      (source == _BusRouteSource.catalog && lastThreeDigits == 0)) {
    return null;
  }
  return switch (routeNumber) {
    10129 => "129/202",
    30105 => "105/109",
    60103 => "102/103",
    _ => lastThreeDigits.toString(),
  };
}

// 2640 齐齐哈尔市
String? _route2640(String txLine, int? Function() timeMs) {
  switch (txLine.substring(4, 8)) {
    case '0000':
      if (_requireBusInput(timeMs()) < 1640995200000) {
        return _decimalRoute(txLine);
      }
      return _hexRoute(txLine);
    case '0001':
      return _hexRoute(txLine);
    default:
      return _nonzeroRouteNumber(txLine, start: 2)?.toString();
  }
}

// 2690 大庆市
String? _route2690(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final express = _expressPrefix[language - 1];
  return switch (routeNumber) {
    701 => "${express}1",
    706 => "${express}6",
    77 => "${express}7",
    94 => const [
      "机场巴士1号专线",
      "機場巴士1號專線",
      "Airport Bus 1 Zhuanxian",
      "空港バス1号専線",
    ][language - 1],
    98 => "${express}8",
    99 => "${express}9",
    < 901 || >= 910 => routeNumber.toString(),
    _ =>
      "${const ["环", "環", "Huan ", "環"][language - 1]}${routeNumber.remainder(10)}",
  };
}

// 2900 上海市
String? _route2900(
  String txLine,
  int language,
  int? Function() timeMs,
  String? Function(int, int)? shanghaiRouteName,
) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (routeNumber == 1) {
    return "01";
  }
  if (routeNumber == 835) {
    if (_requireBusInput(timeMs()) < 1572033600000) {
      return "835";
    }
    return "71 T2";
  }
  if (routeNumber == 3719 && _requireBusInput(timeMs()) >= 1565380800000) {
    return const ["浦东73", "浦東73", "Pudong 73", "浦東73"][language - 1];
  }
  final name = shanghaiRouteName?.call(routeNumber, language);
  if (name != null) return name;
  return routeNumber >= 1 && routeNumber < 2000 ? routeNumber.toString() : null;
}

// 3010 南京市
String? _route3010(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  late final yizheng = const ["仪征", "儀徵", "Yizheng ", "儀徵"][language - 1];
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final lishui = const ["溧水", "溧水", "Lishui ", "溧水"][language - 1];
  late final section = _sectionSuffix[language - 1];
  late final lastFour = txLine.substring(8, 12);
  late final zhenjiang = const ["镇江", "鎮江", "Zhenjiang ", "鎮江"][language - 1];
  String? regionalRoute() => switch (routeNumber) {
    >= 7001 && < 8000 => "G$lastThreeDigits",
    >= 8001 && < 9000 => "D$lastThreeDigits",
    >= 9001 && < 10000 => lastThreeDigits.toString(),
    _ => null,
  };

  String? yizhengRoute() {
    return switch (routeNumber) {
      315 =>
        "$yizheng${const ["青东线", "青東線", "Qing Dong Xian", "青東線"][language - 1]}",
      < 1 || >= 1000 => null,
      _ => "$yizheng$routeNumber",
    };
  }

  String? commonRoute() {
    return switch (routeNumber) {
      9901 => "D1",
      9905 => "K1",
      9906 => "K2",
      9907 => "D9",
      9908 => "D12",
      9910 => "D16",
      9911 => "D5",
      9912 => "D19",
      >= 6001 && < 7000 => "Y$lastThreeDigits",
      >= 7001 && < 7003 => "K$lastThreeDigits",
      >= 5001 && < 6000 => lastThreeDigits.toString(),
      _ => regionalRoute() ?? yizhengRoute(),
    };
  }

  if (routeNumber == 1489) {
    return const [
      "南京环城游观光巴士",
      "南京環城遊觀光巴士",
      "Nanjing City Sightseeing Bus",
      "南京環城遊観光バス",
    ][language - 1];
  }
  switch (lastFour) {
    case "0001":
    case "0006":
    case "0012":
    case "0021":
    case "0022":
    case "0023":
    case "0024":
      return commonRoute();
    case "0005":
      return switch (routeNumber) {
        >= 1 && < 1000 => routeNumber.toString(),
        >= 5001 && < 6000 => lastThreeDigits.toString(),
        _ => regionalRoute(),
      };
    case "0007":
      return switch (routeNumber) {
        >= 6001 && < 6010 =>
          "$lishui${_tourPrefix[language - 1]}${routeNumber.remainder(10)}",
        9016 =>
          "$lishui${const ["恒大线", "恆大線", " Hengda Line", "恒大線"][language - 1]}",
        9902 => "${lishui}17",
        >= 9001 && < 9900 => "$lishui$lastThreeDigits",
        < 9900 || >= 10000 => null,
        _ =>
          "$lishui${const ["镇村公交", "鎮村公交", "Suburban Bus", "鎮村バス"][language - 1]}",
      };
    case "0010":
    case "0019":
      return _jurongRoute(routeNumber, lastFour, language, includeCity: true);
    case "0011":
      return switch (routeNumber) {
        6038 => "510",
        9508 => "512$section",
        9692 => "612$section",
        >= 6001 && < 7000 => "Y$lastThreeDigits",
        _ => regionalRoute(),
      };
    case "0013":
      return const ["高淳公交", "高淳公交", "Gaochun Bus", "高淳バス"][language - 1];
    case "0018":
      return switch (routeNumber) {
        9606 =>
          "${zhenjiang}606${const ["延伸线", "延伸線", " Extension", "延伸線"][language - 1]}",
        9607 =>
          "${zhenjiang}605${const ["营防线", "營防線", " Yingfang Line", "営防線"][language - 1]}",
        < 9001 || >= 10000 => null,
        _ => "$zhenjiang$lastThreeDigits",
      };
    case "0098" when routeNumber == 5001 || routeNumber == 9001:
      return const [
        "中山陵旅游专线",
        "中山陵旅遊專線",
        "Sun Yat-sen Mausoleum Tourist Line",
        "中山陵観光専線",
      ][language - 1];
    default:
      return null;
  }
}

// 3020 无锡市
String? _route3020(String txLine, int language) {
  late final yixing = const ["宜兴", "宜興", "Yixing ", "宜興"][language - 1];
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  String? matchGroup1() {
    return switch (routeNumber) {
      >= 200 && < 1000 => "$yixing$routeNumber",
      2661 =>
        "${yixing}266${const ["溧阳高铁站", "溧陽高鐵站", " Liyang CRH", "溧陽高鉄駅"][language - 1]}",
      < 2001 || >= 3000 => null,
      _ => "$yixing${(routeNumber ~/ 10)}-${routeNumber.remainder(10)}",
    };
  }

  if ((routeNumber >= 2 && routeNumber < 100) ||
      (routeNumber >= 8001 && routeNumber < 8100)) {
    return "${const ["江阴", "江陰", "Jiangyin ", "江陰"][language - 1]}${routeNumber.remainder(1000)}";
  }
  return matchGroup1();
}

// 3030 徐州市
String? _route3030(String txLine, int language) {
  final operatorCode = txLine.substring(8, 12);
  if (operatorCode == '0060') {
    final number = _nonzeroRouteNumber(txLine, start: 1, length: 3);
    if (number == null) return null;
    return "${const ["沛县", "沛縣", "Peixian ", "沛県"][language - 1]}$number";
  }
  if (operatorCode == '0100') {
    final routeNumber = _nonzeroRouteNumber(txLine);
    if (routeNumber == null) return null;
    return "${const ["邳州", "邳州", "Pizhou ", "邳州"][language - 1]}$routeNumber";
  }
  if (!const {
    '0001',
    '0002',
    '0003',
    '0004',
    '0005',
    '0006',
    '0007',
    '0008',
    '0009',
  }.contains(operatorCode)) {
    return null;
  }
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  late final lastTwoDigits = routeNumber.remainder(100);
  late final supplement = const ["附", "附", " Fu", "附"][language - 1];
  return switch (routeNumber) {
    1003 => "3$supplement",
    >= 401 && < 404 =>
      "${_tourPrefix[language - 1]}${routeNumber.remainder(10)}",
    >= 404 && < 500 => "$lastTwoDigits$supplement",
    >= 501 && < 600 => "$lastTwoDigits${_branchSuffix[language - 1]}",
    >= 711 && < 800 => "$lastTwoDigits${_expressSuffix[language - 1]}",
    < 1 || >= 1000 => null,
    _ => routeNumber.toString(),
  };
}

// 3040 常州市
String? _route3040(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    >= 81 && < 83 => "B${routeNumber.remainder(10)}",
    >= 810 && < 830 => "B${routeNumber.remainder(100)}",
    101 => "H1",
    102 => "H2",
    103 => "Y1",
    104 => "Y2",
    105 => "H3",
    106 => "H4",
    113 => "K3",
    451 => "K1",
    403 => "T100",
    405 => "K5",
    >= 995 && <= 999 => "J${201 + (999 - routeNumber)}",
    9001 => const ["常金巴士", "常金巴士", "Chang Jin Bus", "常金バス"][language - 1],
    _ => routeNumber.toString(),
  };
}

// 3050 苏州市
String? _route3050(int areaCode, String txLine, int language) {
  if (areaCode != 3052 && txLine.startsWith("004")) {
    final number = _nonzeroRouteNumber(txLine, start: 4);
    if (number == null) return null;
    return _wujiangRoute(number, language, crossArea: true);
  }
  if (txLine.substring(0, 6) == "0024C9") {
    return const [
      "半岛旅游线",
      "半島旅遊線",
      "Peninsula Tourist Line",
      "半島観光線",
    ][language - 1];
  }
  final number = _nonzeroRouteNumber(txLine, start: areaCode == 3052 ? 0 : 2);
  if (number == null) return null;
  late final nightExpress = const ["夜专", "夜專", "Ye Zhuan ", "夜専"][language - 1];
  if (number == 6802) {
    return "2";
  }
  if (number == 9002) {
    return "9002/${nightExpress}2";
  }
  if (number >= 9801 && number < 9810) {
    return "$nightExpress${number.remainder(100)}";
  }
  // The original 3052 area uses an empty prefix after the exceptions above.
  if (areaCode == 3052) return number.toString();
  late final night = _nightPrefix[language - 1];
  late final tour = _tourPrefix[language - 1];
  late final school = const ["通学", "通學", "Tongxue ", "通学"][language - 1];
  late final market = const [
    "湖滨市集",
    "湖濱市集",
    "Hubin Shiji ",
    "湖畔マーケット",
  ][language - 1];
  late final lineSuffix = _lineSuffix[language - 1];
  late final shopping = const ["购物", "購物", "Gouwu ", "買物"][language - 1];
  late final lastDigit = number.remainder(10);
  late final holiday = const ["假日", "假日", "Jiari ", "休日"][language - 1];
  late final express = _expressPrefix[language - 1];
  late final peak = const ["高峰", "高峰", "Gaofeng ", "高峰"][language - 1];
  switch (txLine.substring(0, 2)) {
    case "08":
      return "$night$number";
    case "01":
      return switch (number) {
        >= 1001 && < 1010 => "$holiday$lastDigit",
        2001 => "$shopping$lastDigit",
        >= 2006 && < 2010 => "$market${number - 2005}$lineSuffix",
        3003 => const [
          "穹窿山光福专线",
          "穹窿山光福專線",
          "Qionglongshan Guangfu Line",
          "穹窿山光福専線",
        ][language - 1],
        5301 => "${school}4",
        5401 => "${school}15",
        5402 => "${school}16",
        5403 => "${school}17",
        5501 => "${school}1",
        5502 => "${school}18",
        6501 => const [
          "苏锡公交1号",
          "蘇錫公交1號",
          "Su Xi Bus 1",
          "蘇錫バス1号",
        ][language - 1],
        _ => "$tour$number",
      };
    case "02":
      return "$express$number";
    case "03":
      return "$peak${number.toString().substring(1)}";
    case "0A":
    case "0B":
    case "0C":
      return _wujiangRoute(number, language, crossArea: false);
    default:
      return number.toString();
  }
}

// The two POS formats use different codes for the same destinations.
String _wujiangRoute(int number, int language, {required bool crossArea}) {
  late final zone = const ["示范区", "示範區", "Shifanqu ", "示範区"][language - 1];
  return switch ((crossArea, number)) {
    (_, 7307) => "7307/${zone}4",
    (_, 7618) => "7618/${zone}2",
    (_, 7619) => "7619/${zone}5",
    (true, 6011) || (false, 730) => const [
      "730/吴江临沪专线",
      "730/吳江臨滬專線",
      "730/Wujiang Linhu Line",
      "730/呉江臨滬専線",
    ][language - 1],
    (true, 6012) || (false, 729) => const [
      "729/吴江黎里专线",
      "729/吳江黎里專線",
      "729/Wujiang Lili Line",
      "729/呉江黎里専線",
    ][language - 1],
    (true, 6013) || (false, 728) => const [
      "728/吴江盛泽专线",
      "728/吳江盛澤專線",
      "728/Wujiang Shengze Line",
      "728/呉江盛沢専線",
    ][language - 1],
    (true, 6015) || (false, 779) => const [
      "779/吴江桃源专线",
      "779/吳江桃源專線",
      "779/Wujiang Taoyuan Line",
      "779/呉江桃源専線",
    ][language - 1],
    (true, 6016) || (false, 778) => const [
      "778/吴江震泽专线",
      "778/吳江震澤專線",
      "778/Wujiang Zhenze Line",
      "778/呉江震沢専線",
    ][language - 1],
    (true, 6017) || (false, 780) => const [
      "780/吴江七都专线",
      "780/吳江七都專線",
      "780/Wujiang Qidu Line",
      "780/呉江七都専線",
    ][language - 1],
    _ => number.toString(),
  };
}

// 3052 昆山市
String? _route3052(String txLine, int language) {
  final start = txLine.substring(4, 12) == "00003052" ? 0 : 2;
  final routeNumber = _tryParseRouteInteger(txLine.substring(start, start + 4));
  if (routeNumber == null) return null;
  late final minibus = const ["微巴", "微巴", "Minibus ", "ミニバス"][language - 1];
  late final line = _lineSuffix[language - 1];
  return switch (routeNumber) {
    401 => "C1",
    444 => "C2",
    701 => "T1",
    >= 1 && < 1000 => routeNumber.toString(),
    2101 => "210a",
    >= 3201 && < 3210 => "$minibus${routeNumber.remainder(10)}$line",
    >= 3501 && < 3600 => "W${routeNumber.remainder(1000)}",
    3906 => "${const ["示范区", "示範區", "Shifanqu ", "示範区"][language - 1]}6",
    >= 5001 && < 5011 => "C${routeNumber.remainder(100)}",
    9001 => "1${_sectionSuffix[language - 1]}",
    _ => null,
  };
}

// 3070 连云港市
String? _route3070(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    222 => "${_tourPrefix[language - 1]}2",
    700 => const ["农公客运班线", "農公客運班線", "Nong Gong Bus", "農公バス"][language - 1],
    800 => "B1K",
    < 1 || >= 1000 => null,
    _ => routeNumber.toString(),
  };
}

// 3110 盐城市
String? _route3110(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, length: 2, radix: 16);
  if (routeNumber == null) return null;
  late final branch = const ["支", "支", " Zhi ", "支"][language - 1];
  return switch (routeNumber) {
    81 => "B1",
    82 => "B2",
    43 => "B${branch}1",
    44 => "B${branch}3",
    47 => "B${branch}5",
    48 => "B${branch}6",
    50 => "B${branch}8",
    25 => "K5",
    143 => "H1",
    52 => "K501",
    < 41 || >= 50 => routeNumber.toString(),
    _ => "B$branch",
  };
}

// 3120 扬州市
String? _route3120(
  String txLine,
  int language,
  int? amountCents,
  int? Function() timeMs,
  _BusRouteSource source,
) {
  late final tour = _tourPrefix[language - 1];
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final routeQuotient = (routeNumber ~/ 10);
  late final baoying = const ["宝应", "寶應", "Baoying ", "宝応"][language - 1];
  late final evening = const ["晚", "晚", " Wan", "晚"][language - 1];
  late final section = _sectionSuffix[language - 1];
  late final lastDigit = routeNumber.remainder(10);
  late final gaoyou = const ["高邮", "高郵", "Gaoyou ", "高郵"][language - 1];
  late final yizheng = const ["仪征", "儀徵", "Yizheng ", "儀徵"][language - 1];
  late final jiangdu = const ["江都", "江都", "Jiangdu ", "江都"][language - 1];
  late final character10 = txLine.codeUnitAt(10);
  // The record decoder distinguishes a boxed quotient of zero from a
  // missing value on the ordinary and Gaoyou paths only.
  late final omitZero = source == _BusRouteSource.catalog && routeQuotient == 0;

  String? numberedRoute(String prefix) => switch (lastDigit) {
    0 => '$prefix$routeQuotient',
    1 => '$prefix$routeQuotient$evening',
    2 => '$prefix$routeQuotient$section',
    _ => null,
  };

  if (character10 >= 48 && character10 < 52) {
    switch (firstFour) {
      case "0290":
        return switch (_requireBusInput(amountCents)) {
          -300 || -240 => "${yizheng}K29",
          _ => "29",
        };
      case "0460":
        return "${tour}3";
      case "0470":
        return "${tour}2";
      case "0480":
        return "${tour}1";
      case "0944":
        return const [
          "扬镇旅游专线",
          "揚鎮旅遊專線",
          "Yangzhou–Zhenjiang Tourist Line",
          "揚鎮観光専線",
        ][language - 1];
      case "1070":
        return "107 / K7";
      case "1150":
        return "115 / K5";
      case "2050":
        if (_requireBusInput(timeMs()) < 1682625600000) {
          return "205";
        }
        return "${tour}5";
      case "6120":
        return "612 / K12";
      case "9160":
        return const [
          "大学城专线",
          "大學城專線",
          "Daxuecheng Zhuanxian",
          "大学城専線",
        ][language - 1];
      case "9210":
        return const ["世园会专线", "世園會專線", "AIPH Line", "世園会専線"][language - 1];
      case "9710":
        return const [
          "古城微巴1号线",
          "古城微巴1號線",
          "Gucheng Weiba 1",
          "古城1号線",
        ][language - 1];
      case "9720":
        return const [
          "古城微巴2号线",
          "古城微巴2號線",
          "Gucheng Weiba 2",
          "古城2号線",
        ][language - 1];
      case "9880":
        return "K1";
      case "9890":
        return "K2";
      case "9900":
        return "K3";
      case "9920":
        if (_requireBusInput(timeMs()) < 1706212800000) {
          return "K6";
        }
        return "Z6";
      default:
        if (decimalFirstFour == null || omitZero) {
          return null;
        }
        return numberedRoute('');
    }
  }
  if (character10 == 52 || character10 == 57) {
    if (decimalFirstFour == null || routeQuotient == 0) return null;
    return numberedRoute(character10 == 52 ? jiangdu : baoying);
  }
  if (character10 == 55) {
    if (decimalFirstFour == null) {
      return null;
    }
    if ((routeNumber < 7001) || (routeNumber >= 7100)) {
      return const ["仪征公交", "儀徵公交", "Yizheng Bus", "儀徵バス"][language - 1];
    }
    return "${yizheng}K${routeNumber.remainder(100)}";
  }
  if (character10 == 56) {
    if (decimalFirstFour == null || omitZero) {
      return null;
    }
    return switch (routeNumber) {
      511 => "${gaoyou}K21",
      880 => const [
        "送桥/郭集专线",
        "送橋/郭集專線",
        "Songqiao/Guoji Line",
        "送橋/郭集専線",
      ][language - 1],
      890 => const [
        "邮扬新干线",
        "郵揚新幹線",
        "You Yang Express",
        "郵揚新幹線",
      ][language - 1],
      _ => "$gaoyou$routeQuotient",
    };
  }
  return null;
}

// 3140 镇江市
String? _route3140(String txLine, int language, int? Function() timeMs) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  late final custom = const [
    "定制公交",
    "定製公交",
    "Dingzhi Bus Line ",
    "定製バス",
  ][language - 1];
  late final line = _lineSuffix[language - 1];
  late final commuter = const [
    "快速通勤",
    "快速通勤",
    "Commuter Express ",
    "快速通勤",
  ][language - 1];
  late final changqingyuan = const [
    "长青园公墓定制",
    "長青園公墓定製",
    "Changqingyuan Cemetery ",
    "長青園公墓定製",
  ][language - 1];
  late final lizishan = const [
    "栗子山公墓定制",
    "栗子山公墓定製",
    "Lizishan Cemetery ",
    "栗子山公墓定製",
  ][language - 1];
  late final newRoute = const ["新", "新", "Xin ", "新"][language - 1];
  return switch (routeNumber) {
    >= 510 && < 519 => const ["机动车", "機動車", "Reserve", "機動車"][language - 1],
    520 => "520/${commuter}2",
    602 => "218",
    707 => "${newRoute}K007/${_expressPrefix[language - 1]}1",
    >= 701 && < 712 => "${newRoute}K0${routeNumber.toString().substring(1)}",
    >= 721 && < 726 => "${newRoute}K10${routeNumber.remainder(10)}",
    726 => "${newRoute}K2",
    >= 701 && < 730 => const [
      "新区公交",
      "新區公交",
      "Xinqu Bus",
      "新区バス",
    ][language - 1],
    751 => "601",
    752 => "602",
    753 => "603",
    754 => const [
      "镇扬城际公交",
      "鎮揚城際公交",
      "Zhenjiang–Yangzhou Intercity",
      "鎮揚インターシティ線",
    ][language - 1],
    756 => "605",
    755 || 766 => "606",
    757 => "606${const ["延伸线", "延伸線", " Extension", "延伸線"][language - 1]}",
    758 => "611",
    759 => "622",
    760 => "616",
    761 => "Y001",
    763 => "605${const ["营防线", "營防線", " Yingfang Line", "営防線"][language - 1]}",
    801 => const [
      "润扬大桥公园循环线",
      "潤揚大橋公園循環線",
      "Runyang Bridge Park Circle Line",
      "潤揚大橋公園環状線",
    ][language - 1],
    805 || 1999 => const [
      "假日旅游专线",
      "假日旅遊專線",
      "Holiday Tourist Line",
      "休日観光専線",
    ][language - 1],
    814 =>
      "${const ["瑞康医院专线", "瑞康醫院專線", "Ruikang Hospital Line", "瑞康医院専線"][language - 1]}/${custom}7$line",
    816 => const [
      "2号假日旅游专线",
      "2號假日旅遊專線",
      "No.2 Holiday Tourist Line",
      "2号休日観光専線",
    ][language - 1],
    818 => const [
      "1号假日旅游专线",
      "1號假日旅遊專線",
      "No.1 Holiday Tourist Line",
      "1号休日観光専線",
    ][language - 1],
    901 => "K301",
    903 => "K303",
    907 => "K304",
    904 => "K305",
    908 => "K306",
    909 => "K307",
    910 => _requireBusInput(timeMs()) < 1687204800000 ? "K10" : "K308",
    911 => "K309",
    912 => "K310",
    // Only this contiguous block is sequential. Codes 913 and 927 are aliases.
    >= 914 && <= 926 => "K${311 + (routeNumber - 914)}",
    927 => "K326",
    928 => "K327",
    913 => "K328",
    902 => "K332",
    906 => "K333",
    905 => "K335",
    971 => "71",
    983 => "K83",
    2132 => const [
      "高桥短驳线",
      "高橋短駁線",
      "Gaoqiao Shuttle Line",
      "高橋シャトル線",
    ][language - 1],
    2152 => const [
      "江心洲短驳线",
      "江心洲短駁線",
      "Jiangxinzhou Shuttle Line",
      "江心洲シャトル線",
    ][language - 1],
    2162 => const ["216绕行线", "216繞行線", "216 Detour", "216迂回線"][language - 1],
    6011 => "${lizishan}1$line",
    6021 => "${lizishan}2$line",
    6031 => "${lizishan}3$line",
    6041 => "${lizishan}4$line",
    6051 => "${lizishan}5$line",
    6061 => "${lizishan}6$line",
    6071 => "${changqingyuan}1$line",
    6081 => "${changqingyuan}2$line",
    8811 => "${commuter}1",
    8841 => "${custom}1$line",
    8844 => "${custom}2$line",
    8845 => "${custom}3$line",
    3602 => "${custom}4$line",
    3603 => "${custom}5$line",
    3601 => "${custom}6$line",
    815 => "${custom}7$line",
    8846 => "${custom}8$line",
    8847 => "${custom}9$line",
    8848 => "${custom}10$line",
    8849 => "${custom}11$line",
    8850 => "${custom}12$line",
    8851 => "${custom}13$line",
    8852 => "${custom}14$line",
    8853 => "${custom}15$line",
    8854 => "${custom}16$line",
    < 1 || >= 1000 => null,
    _ => routeNumber.toString(),
  };
}

// 3142 句容市
String? _route3142(String txLine, int language) {
  final number = _tryParseRouteInteger(txLine.substring(0, 4));
  if (number == null) return null;
  return _jurongRoute(number, txLine.substring(8, 12), language);
}

// Nanjing prefixes these routes with the city. Local Jurong records do not.
String? _jurongRoute(
  int number,
  String operatorCode,
  int language, {
  bool includeCity = false,
}) {
  late final cityPrefix = includeCity
      ? const ["句容", "句容", "Jurong ", "句容"][language - 1]
      : '';
  final regular =
      (number >= 1 && number < 1000) || (number >= 9001 && number < 10000);
  if (operatorCode == '0019') {
    if (!regular || number == 9100) {
      return "$cityPrefix${const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1]}";
    }
    return "$cityPrefix${number.remainder(1000)}";
  }
  if (operatorCode != '0010') return null;
  if (number == 6732) {
    return const [
      "句容西站–句容客运中心",
      "句容西站–句容客運中心",
      "Jurong West Station–Bus Center",
      "句容西駅–句容バスセンター",
    ][language - 1];
  }
  if (number == 9730 || number == 9731) {
    final name = const ["拥军", "擁軍", "Yongjun ", "擁軍"][language - 1];
    final suffix = const ["线", "線", "", "線"][language - 1];
    return "$cityPrefix$name${number == 9731 ? '2' : ''}$suffix";
  }
  if ((number >= 701 && number < 721) || (number >= 9701 && number < 9721)) {
    return "$cityPrefix${number.remainder(100)}";
  }
  return regular ? "$cityPrefix${number.remainder(1000)}" : null;
}

// 3163 泰兴市
String? _route3163(String txLine) {
  final number = _tryParseRouteInteger(txLine.substring(0, 4));
  return number == null || number < 100 ? null : number.toString();
}

// 3320 宁波市
String? _route3320(String txLine, int language) {
  final prefix = txLine.substring(0, 5);
  if (prefix == '09201' || prefix == '09202') return null;
  final routeNumber = _nonzeroRouteNumber(txLine, length: 3);
  if (routeNumber == null) return null;
  late final character3 = txLine.codeUnitAt(3);
  if (routeNumber == 498) {
    return "${const ["定制", "定製", "Dingzhi ", "定製"][language - 1]}8${_lineSuffix[language - 1]}";
  }
  if (character3 == 48) {
    return routeNumber.toString();
  }
  return "$routeNumber-${String.fromCharCode(character3)}";
}

// 3330 温州市
String? _route3330(String txLine, int language) {
  late final dongtou = const ["洞头", "洞頭", "Dongtou ", "洞頭"][language - 1];
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final communityBus = const [
    "社区巴士",
    "社區巴士",
    "Community Bus",
    "コミュニティバス",
  ][language - 1];
  late final oujiangkou = const [
    "瓯江口",
    "甌江口",
    "　Oujiangkou ",
    "甌江口",
  ][language - 1];
  late final moonlight = const ["月光", "月光", "Yueguang ", "月光"][language - 1];
  late final line = _lineSuffix[language - 1];
  late final characterText = String.fromCharCode(txLine.codeUnitAt(3));
  return switch (routeNumber) {
    >= 9901 && < 9910 => "B$characterText",
    >= 9911 && < 9920 => "B10$characterText",
    >= 9961 && < 9964 => "B11$characterText",
    >= 2901 && < 2906 =>
      "${const ["泰顺", "泰順", "Taishun ", "泰順"][language - 1]}$characterText",
    9920 => "B2${const ["站台线", "站台線", " Zhantai", "ホーム"][language - 1]}",
    9921 => "B201",
    9969 => "B301",
    9951 => "B501",
    9972 => "B702",
    9996 => const [
      "三江立体城公交专线",
      "三江立體城公交專線",
      "Sanjing Bus",
      "三江立体城バス",
    ][language - 1],
    1001 => "1",
    1201 => "3",
    1202 => "4",
    1101 => "5",
    1004 => "6",
    1102 => "7",
    1103 => "8",
    2005 => "9",
    1105 => "10",
    2006 => "11",
    2007 => "11${_sectionSuffix[language - 1]}",
    1108 => "14",
    1109 => "23",
    1110 => "15",
    1125 => "16",
    2008 => "18",
    2009 => "21",
    1015 => "24",
    1115 => "26",
    1116 => "28",
    1011 => "31",
    1031 => "35",
    1013 => "36",
    1014 => "40",
    1017 => "43",
    1212 => "44",
    2041 => "47",
    2023 => "48",
    2024 => "49",
    2103 || 3301 => "50",
    3302 => "51",
    1020 => "52",
    1030 => "54",
    1003 => "55",
    1124 => "58",
    1019 => "59",
    2062 => "62",
    1021 => "63",
    1208 => "64",
    1025 => "68",
    2101 => "70",
    2026 => "71",
    1139 => "73",
    1213 => "77",
    1037 => "82",
    1040 => "85",
    1502 => "87",
    1503 => "88",
    1519 => "89",
    1142 => "90",
    1214 => "91",
    1504 => "92",
    1506 => "94",
    1520 => "98",
    1511 => "100",
    1217 => "101",
    1218 => "102",
    1219 => "103",
    1220 => "105",
    1209 => "108",
    1251 => "108${const ["加", "加", " Jia", "加"][language - 1]}",
    1223 => "109",
    1224 => "111",
    1226 => "115",
    1227 => "116",
    1071 => "118",
    1050 => "123",
    2051 => "124",
    1150 => "127",
    2052 => "130",
    1233 => "131",
    2040 => "141",
    2065 => "151",
    1147 => "160",
    1259 => "162",
    1532 || 2014 => "163",
    1055 => "165",
    1195 => "K15",
    1263 => "K103",
    1269 => "K105",
    1264 => "${moonlight}2$line",
    1534 => "${moonlight}3$line",
    1122 =>
      "${const ["龙霞", "龍霞", "Longxia ", "竜霞"][language - 1]}$communityBus",
    1160 =>
      "${const ["九山", "九山", "Jiushan ", "九山"][language - 1]}$communityBus",
    1529 => const [
      "S1惠民路专线",
      "S1惠民路專線",
      "S1 Huimin Road Line",
      "S1恵民路専線",
    ][language - 1],
    1574 =>
      "${const ["江滨", "江濱", "Jiangbin ", "江浜"][language - 1]}$communityBus",
    1575 => "${const ["南浦", "南浦", "Nanpu ", "南浦"][language - 1]}$communityBus",
    1589 => const [
      "上陡门微公交",
      "上陡門微公交",
      "Shangdoumen Bus",
      "上陡門バス",
    ][language - 1],
    1593 => const ["七都微公交", "七都微公交", "Qidu Bus", "七都バス"][language - 1],
    1595 =>
      "$communityBus$oujiangkou${const ["3号A线", "3號A線", "Line 3A", "3号A線"][language - 1]}",
    1596 =>
      "$communityBus$oujiangkou${const ["3号B线", "3號B線", "Line 3B", "3号B線"][language - 1]}",
    6401 => "${dongtou}1",
    6404 => "${dongtou}6",
    6405 => "${dongtou}3",
    6433 => "${dongtou}9",
    _ => null,
  };
}

// 3360 湖州市
String? _route3360(String txLine) =>
    txLine.substring(4, 8) == '0000' ? _decimalRoute(txLine) : null;

// 3370 绍兴市
String? _route3370(String txLine, int language, int? Function() timeMs) {
  if (txLine.substring(8, 12) != '0000') return _decimalRoute(txLine);
  final routeNumber = _nonzeroRouteNumber(txLine, start: 2, length: 6);
  if (routeNumber == null) return null;
  late final express = _expressPrefix[language - 1];
  late final micro = const ["微", "微", "Wei ", "微"][language - 1];
  late final special = _specialPrefix[language - 1];
  late final section = _sectionSuffix[language - 1];
  return switch (routeNumber) {
    3 => "3A",
    991 => "B1",
    993 => const ["大禹号/B3", "大禹號/B3", "Dayuhao / B3", "大禹号/B3"][language - 1],
    995 => "B5",
    9999 => "${express}88",
    10003 => "3B",
    10005 => "5B",
    10022 => "22A",
    10052 => "52A",
    10866 => "866$section",
    11310 => "310A",
    19001 => const ["兰漓专线", "蘭漓專線", "Lanli Zhuanxian", "蘭漓専線"][language - 1],
    19003 || 19004 => "D0001",
    19005 => "D0002",
    19006 => "D0003",
    19007 => "D0004",
    19011 => const [
      "鲁迅外婆家景区旅游专线",
      "魯迅外婆家景區旅遊專線",
      "Lu Xun Grandma's House Tourist Line",
      "魯迅おばあちゃんち観光線",
    ][language - 1],
    19016 => const [
      "黄酒小镇旅游专线",
      "黃酒小鎮旅遊專線",
      "Huangjiu Xiaozhen Tourist Line",
      "黄酒小鎮観光線",
    ][language - 1],
    >= 19020 && < 19024 => const [
      "袍江灵活公交",
      "袍江靈活公交",
      "Paojiang Bus",
      "袍江バス",
    ][language - 1],
    19024 => const [
      "地铁1号线支线接驳专线",
      "地鐵1號線支線接駁專線",
      "Metro Line 1 Branch Shuttle",
      "地下鉄1号線支線シャトル",
    ][language - 1],
    19967 => "D0006",
    20805 => "805A",
    20862 => "862A",
    21101 => "${micro}1101",
    21102 => "${micro}1102",
    21103 => "${micro}1103",
    21861 => "861$section",
    29001 => const ["平王专线", "平王專線", "Pingwang Zhuanxian", "平王専線"][language - 1],
    29002 => const [
      "钱塘区专线",
      "錢塘區專線",
      "Qiantang Zhuanxian",
      "銭塘区専線",
    ][language - 1],
    29003 => const [
      "下沙大学城专线",
      "下沙大學城專線",
      "Xiasha Univ Town Zhuanxian",
      "下沙大学城専線",
    ][language - 1],
    29004 => "D1001",
    29006 => const [
      "鉴湖号专线",
      "鑑湖號專線",
      "Jianhuhao Zhuanxian",
      "鑑湖号専線",
    ][language - 1],
    29009 => const [
      "香林号专线",
      "香林號專線",
      "Xianglinhao Zhuanxian",
      "香林号専線",
    ][language - 1],
    29015 => const ["柯桥灵活公交", "柯橋靈活公交", "Keqiao Bus", "柯橋バス"][language - 1],
    29017 => const [
      "柯桥湖畔花海季环湖专线",
      "柯橋湖畔花海季環湖專線",
      "Keqiao Huanhu Bus",
      "柯橋環湖バス",
    ][language - 1],
    100005 => "${express}5A",
    100007 => "${express}7",
    100024 => "24A",
    200005 => "${express}5",
    300003 => "3",
    500007 => "${express}7",
    702001 => "D2001",
    701010 => "${express}10",
    710005 => "${special}2668",
    900259 => "${special}0005",
    900270 =>
      _requireBusInput(timeMs()) < 1624852800000
          ? const [
              "杭州地铁5号线专线",
              "杭州地鐵5號線專線",
              "Hangzhou Metro Line 5 Special",
              "杭州地下鉄5号線専線",
            ][language - 1]
          : const [
              "地铁1号线专线",
              "地鐵1號線專線",
              "Metro Line 1 Special",
              "地下鉄1号線専線",
            ][language - 1],
    900271 => "${micro}0001",
    900277 =>
      "${const ["越城灵活公交/", "越城靈活公交/", "Yuecheng Bus / ", "越城バス/"][language - 1]}${micro}0002",
    _ => (routeNumber.remainder(10000)).toString(),
  };
}

// 3380 金华市
String? _route3380(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, start: 1, length: 3);
  if (routeNumber == null) return null;
  late final lastDigit = routeNumber.remainder(10);
  return switch (routeNumber) {
    >= 81 && < 86 => "B$lastDigit",
    >= 601 && < 610 => "Y$lastDigit",
    810 => const ["金兰快线", "金蘭快線", "Jin Lan Express", "金蘭快線"][language - 1],
    811 => const ["金武快线", "金武快線", "Jin Wu Express", "金武快線"][language - 1],
    _ => routeNumber.toString(),
  };
}

// 3410 衢州市
String? _route3410(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (routeNumber == 909) {
    return const [
      "四省边际中心医院（市人民医院）公交专线",
      "四省邊際中心醫院（市人民醫院）公交專線",
      "Sisheng Bianji Hospital Zhuanxian",
      "四省辺際中心医院（市人民医院）バス専線",
    ][language - 1];
  }
  return routeNumber.toString();
}

// 3430 丽水市
String? _route3430(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (routeNumber == 61) {
    return "Y1";
  }
  return routeNumber.toString();
}

// 3450 台州市
String? _route3450(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null || txLine.substring(4, 8) != '0000') return null;
  if (routeNumber == 1007) {
    return "K7";
  }
  return routeNumber.toString();
}

// 3610 合肥市
String? _route3610(String txLine) {
  late final trimmedCode = _trimRouteZeros(txLine.substring(1, 4));
  late final character0 = txLine.codeUnitAt(0);
  if (trimmedCode == "") {
    return null;
  }
  if (character0 == 48) {
    if (trimmedCode == "999") {
      return "BRT";
    }
    return trimmedCode;
  }
  return switch (character0) {
    49 => "B$trimmedCode",
    56 => "H$trimmedCode",
    57 => "C$trimmedCode",
    _ => null,
  };
}

// 3615 巢湖市, 6630 内江市, 6690 广安市
String? _route3615(String txLine) =>
    _nonzeroRouteNumber(txLine, start: 4)?.toString();

// 3630 蚌埠市
String? _route3630(String txLine, int language) {
  late final trimmedCode = _trimRouteZeros(txLine.substring(1, 4));
  if (txLine.substring(0, 4) == "9001") {
    return "${const ["环线", "環線", "Huanxian ", "環線"][language - 1]}1";
  }
  if (!(((trimmedCode != "300") || (txLine.codeUnitAt(8) != 48)))) {
    return "${const ["怀远", "懷遠", "Huaiyuan ", "懐遠"][language - 1]}${String.fromCharCode(txLine.codeUnitAt(9))}";
  }
  if (trimmedCode == "") {
    return null;
  }
  return trimmedCode;
}

// 3640 淮南市
String? _route3640(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    25 => "5${_sectionSuffix[language - 1]}",
    40 => "35F",
    45 => "29F",
    62 => "${_nightPrefix[language - 1]}5",
    501 => "Y1",
    50 => "34F",
    51 => "G3",
    708 => "704F",
    709 => "1F",
    901 => "G1",
    902 => "G2",
    53 => "K20",
    54 => "K21",
    55 => "Y18",
    56 => "K29",
    57 => "K121",
    58 => "1B",
    59 => "K33",
    60 => "K22",
    _ => routeNumber.toString(),
  };
}

// 3650 马鞍山市
String? _route3650(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    604 => const [
      "博望–S9石湫专线",
      "博望–S9石湫專線",
      "Bowang–S9 Shiqiu Line",
      "博望–S9石湫専線",
    ][language - 1],
    < 1 || >= 1000 => null,
    _ => routeNumber.toString(),
  };
}

// 3670 铜陵市, 5910 湛江市, 7950 咸阳市
String? _route3670(String txLine) {
  late final firstByte = txLine.substring(0, 2);
  if (firstByte == "00") {
    return null;
  }
  return _trimRouteZeros(firstByte);
}

// 3710 黄山市, 4980 新乡市
String? _route3710(String txLine) =>
    _nonzeroRouteNumber(txLine, length: 2, radix: 16)?.toString();

// 3720 阜阳市
String? _route3720(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, length: 2, radix: 16);
  if (routeNumber == null) return null;
  late final night = _nightPrefix[language - 1];
  return switch (routeNumber) {
    70 => "K101",
    79 => "${night}1",
    82 => "${night}2",
    _ => routeNumber.toString(),
  };
}

// 3750 滁州市
String? _route3750(String txLine, int language) {
  final number = _nonzeroRouteNumber(txLine);
  if (number == null) return null;
  return switch (txLine.substring(4, 8)) {
    "0000" => number == 901 ? "K1" : number.toString(),
    "0001" => "${const ["全椒", "全椒", "Quanjiao ", "全椒"][language - 1]}$number",
    _ => null,
  };
}

// 3770 宣城市
String? _route3770(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (routeNumber == 901) {
    return "${const ["狸高", "狸高", "Ligao ", "狸高"][language - 1]}1";
  }
  return routeNumber.toString();
}

// 3810 亳州市
String? _route3810(String txLine) {
  final number = _tryParseRouteInteger(txLine.substring(0, 2), 16);
  return number == null || number < 1 ? null : number.toString();
}

// 3910 福州市
String? _route3910(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine, start: 4);
  if (routeNumber == null) return null;
  if ((routeNumber < 1001) || (routeNumber >= 1010)) {
    return routeNumber.toString();
  }
  return "K${routeNumber.remainder(10)}";
}

// 3930 厦门市
String? _route3930(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (routeNumber == 9994) {
    return "${const ["集游", "集遊", "Ji You ", "集遊"][language - 1]}1";
  }
  return routeNumber.toString();
}

// 3950 三明市
String? _route3950(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if ((routeNumber < 101) || (routeNumber >= 110)) {
    return routeNumber.toString();
  }
  return "K$routeNumber";
}

// 4210 南昌市
String? _route4210(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final longRoute = const ["长", "長", " Chang", "長"][language - 1];
  late final section = _sectionSuffix[language - 1];
  late final express = _expressSuffix[language - 1];
  late final ganjiang = const [
    "赣江新区",
    "贛江新區",
    "Ganjiang New Area ",
    "贛江新区",
  ][language - 1];
  late final branch = _branchSuffix[language - 1];
  late final lastDigit = routeNumber.remainder(10);
  late final yongxiu = const ["永修", "永修", "Yongxiu ", "永修"][language - 1];
  late final shortRoute = const ["短", "短", " Duan", "短"][language - 1];
  late final highSpeedRail = const [
    "高铁巴士",
    "高鐵巴士",
    "Gaotie Bus ",
    "高鉄バス",
  ][language - 1];
  late final line = const ["线", "線", "", "線"][language - 1];
  late final airport = const [
    "机场公交",
    "機場公交",
    "Airport Bus ",
    "空港バス",
  ][language - 1];
  late final jinxian = const ["进贤", "進賢", "Jinxian ", "進賢"][language - 1];
  late final night = const ["夜", "夜", " Night", "夜"][language - 1];
  return switch (routeNumber) {
    1039 => "39$shortRoute",
    1089 => "89$shortRoute",
    1116 => "116A",
    2116 => "116B",
    3116 => "116$branch",
    1123 => "123$express",
    1127 => "127$branch",
    128 => "128A",
    1128 => "128${const ["黄马线", "黃馬線", " Huangma", "黄馬線"][language - 1]}",
    2128 => "128${const ["荷溪线", "荷溪線", " Hexi", "荷渓線"][language - 1]}",
    3128 => "128${const ["官田线", "官田線", " Guantian", "官田線"][language - 1]}",
    171 => const ["旅游定制公交", "旅遊定製公交", "Tourist Line", "観光線"][language - 1],
    4142 => "131A",
    1131 => "131B$longRoute",
    2131 => "131B$shortRoute",
    1107 => "131C$shortRoute",
    2107 => "131C$longRoute",
    107 => "131C",
    1176 => "176",
    2176 => "176$night",
    1210 => "K210",
    1214 => "214$section",
    3218 => "218$night",
    1240 => "240$shortRoute",
    2240 => "240$longRoute",
    1241 => "241$shortRoute",
    242 => "225$night",
    1242 => "242$shortRoute",
    1306 => "${jinxian}6$longRoute",
    308 => "${jinxian}8$shortRoute",
    1308 => "${jinxian}8$longRoute",
    2308 || 3308 => "${jinxian}8$branch",
    1315 => "${jinxian}15$branch",
    1316 => "${jinxian}16$shortRoute",
    1318 => "${jinxian}18$branch",
    1319 => "${jinxian}19$shortRoute",
    2319 => "${jinxian}19$branch",
    1322 => "${jinxian}22$shortRoute",
    >= 301 && < 400 => "$jinxian${routeNumber.remainder(100)}",
    421 => const [
      "南大校园线",
      "南大校園線",
      "Nanda Campus Line",
      "南大キャンパス線",
    ][language - 1],
    486 => const [
      "西湖李家定制线",
      "西湖李家定製線",
      "Xihu Lijia Line",
      "西湖李家線",
    ][language - 1],
    1518 => "518${const ["外", "外", " Wai", "外"][language - 1]}",
    2518 => "518${const ["内", "內", " Nei", "内"][language - 1]}",
    518 => "518$longRoute",
    577 => "577${const ["康庄线", "康莊線", " Kangzhuang", "康荘線"][language - 1]}",
    1577 => "577${const ["小莲线", "小蓮線", " Xiaolian", "小蓮線"][language - 1]}",
    2577 => "577${const ["东阳线", "東陽線", " Dongyang", "東陽線"][language - 1]}",
    605 => "${airport}4$line",
    606 => "${airport}2$line",
    607 => "${airport}3$line",
    608 => "${airport}1$line",
    609 => "${airport}5$line",
    610 => "${highSpeedRail}1$line$section",
    615 => "136$express",
    616 => const [
      "莲塘至西客站定制线",
      "蓮塘至西客站定製線",
      "Liantang–Xikezhan Line",
      "蓮塘–西駅線",
    ][language - 1],
    >= 611 && < 620 => "$highSpeedRail$lastDigit$line",
    628 => "${yongxiu}1",
    629 => "${yongxiu}2$shortRoute",
    630 => "${yongxiu}2$longRoute",
    631 => "${yongxiu}3",
    632 => "${yongxiu}8",
    633 => "${yongxiu}2$section",
    635 => "${yongxiu}5",
    637 => "${yongxiu}7",
    639 => "${yongxiu}9",
    >= 671 && < 674 => "$ganjiang$lastDigit",
    1672 || 2672 => "${ganjiang}2$branch",
    675 => const [
      "海昏侯国遗址公园旅游专线",
      "海昏侯國遺址公園旅遊專線",
      "Haihunhou Park Tourist Line",
      "海昏侯公園観光線",
    ][language - 1],
    711 => "235$express",
    713 => "6$express",
    715 => "115$express",
    718 => "248$express",
    719 => "218$express",
    720 => "117$express",
    721 => "110$express",
    722 => "129$express",
    723 => "178$express",
    724 => "143$express",
    725 => "25$express",
    726 => "726$express",
    1850 => "850$section",
    1855 => const [
      "瑶湖郊野公园定制线",
      "瑤湖郊野公園定製線",
      "Yaohu Park Line",
      "瑶湖郊野公園線",
    ][language - 1],
    1860 => "860$longRoute",
    >= 5001 && < 10000 => routeNumber.toString(),
    _ when lastThreeDigits == 0 => null,
    _ => lastThreeDigits.toString(),
  };
}

// 4220 景德镇市
String? _route4220(String txLine) {
  final start = txLine.substring(4, 8) == '0000' ? 0 : 4;
  return _nonzeroRouteNumber(txLine, start: start)?.toString();
}

// 4240 九江市
String? _route4240(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    171 => "17${const ["北", "北", " North", "北"][language - 1]}",
    172 => "17${const ["南", "南", " South", "南"][language - 1]}",
    _ => routeNumber.toString(),
  };
}

// 4330 上饶市
String? _route4330(String txLine) {
  // A failed parse is rendered as the literal "null" in the catalog.
  final first = _tryParseRouteInteger(txLine.substring(0, 4));
  if (first != 0) return first.toString();
  final middle = _tryParseRouteInteger(txLine.substring(4, 8));
  return middle == 0 ? null : middle.toString();
}

// 4370 抚州市
String? _route4370(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if (const {1, 2, 7, 9, 11, 31, 33, 36}.contains(routeNumber)) {
    return "B$routeNumber";
  }
  return switch (routeNumber) {
    1111 => "BG1",
    2222 => "BG2",
    6000 => "BRT",
    76 || 77 => "B$routeNumber",
    _ => routeNumber.toString(),
  };
}

// 4510 济南市
String? _route4510(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final branch = _branchSuffix[language - 1];
  return switch (routeNumber) {
    968 => "10$branch",
    3031 => "303$branch",
    _ => routeNumber.toString(),
  };
}

// 4520 青岛市
String? _route4520(String txLine, int language) {
  final prefix = txLine.substring(0, 4);
  final decimalPrefix = _tryParseRouteInteger(prefix);
  final int? number;
  if (decimalPrefix == null) {
    number = _tryParseRouteInteger(prefix, 16);
  } else if (txLine.substring(4, 6) != "00" &&
      txLine.substring(6, 10) == "0000") {
    number = _tryParseRouteInteger(txLine.substring(0, 6));
  } else {
    number = decimalPrefix;
  }
  if (number == null || number == 0) return null;
  final temporary = const ["临", "臨", "Lin ", "臨"][language - 1];
  final tunnel = const ["隧道", "隧道", "Tunnel ", "トンネル"][language - 1];
  return switch (number) {
    899 => const ["青西快线", "青西快線", "Qingxi Kuaixian", "青西快線"][language - 1],
    7111 => "${temporary}1",
    7113 => "${temporary}3",
    880889 => const ["理工大学校园专线", "理工大學校園專線", "QUT Bus", "理工大学バス"][language - 1],
    180 => "${tunnel}6",
    181 => "${tunnel}1",
    _ => number.toString(),
  };
}

// 4540 枣庄市
String? _route4540(String txLine) {
  final routeNumber = _nonzeroRouteNumber(
    txLine,
    start: 2,
    length: 2,
    radix: 16,
  );
  if (routeNumber == null) return null;
  if (routeNumber == 225) {
    return "B1";
  }
  return routeNumber.toString();
}

// 4630 泰安市
String? _route4630(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final lastTwoDigits = routeNumber.remainder(100);
  if ((routeNumber < 501) || (routeNumber >= 600)) {
    return lastTwoDigits.toString();
  }
  return "${_tourPrefix[language - 1]}$lastTwoDigits";
}

// 4680 德州市
String? _route4680(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    >= 71 && < 80 =>
      "${const ["陵城", "陵城", "Lingcheng ", "陵城"][language - 1]}${routeNumber.remainder(10)}",
    444 => "K1",
    445 => "K2",
    _ => routeNumber.toString(),
  };
}

// 4710 聊城市
String? _route4710(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    204 => "4",
    416 => "16",
    1072 || 4072 => "S7",
    2330 => "330",
    >= 3001 && < 3007 => "G${routeNumber.remainder(10)}",
    5318 => "18",
    7201 => const ["红色之旅", "紅色之旅", "Hong Se Zhi Lu", "紅色之旅"][language - 1],
    _ => routeNumber.toString(),
  };
}

// 4750 菏泽市
String? _route4750(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    3003 => "Y3",
    3007 => "G7",
    3009 => "G9",
    9058 => "K58",
    _ => routeNumber.toString(),
  };
}

// 4770 日照市
String? _route4770(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    4000 => "K1",
    4004 => "K3",
    4014 => "K7",
    _ => routeNumber.toString(),
  };
}

// 4910 郑州市
String? _route4910(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    297 => "97${_expressSuffix[language - 1]}",
    407 => "407",
    503 => "403",
    505 => "405",
    719 => "9",
    >= 1 && < 1000 => routeNumber.toString(),
    2009 => "G9",
    2702 => "2",
    3724 => "904",
    4008 => "408",
    4600 => "600",
    7013 => "13",
    7019 => "B19",
    7023 => "23",
    7076 => "76",
    7165 => "165",
    7901 => "K901",
    8019 => "Y19",
    8023 => "Y23",
    8097 => "G97",
    8115 =>
      "${const ["园博园专线", "園博園專線", "Garden Expo Line ", "園博園専線"][language - 1]}5",
    8152 => "G52",
    8163 => "G63",
    8223 => "G23",
    8600 => "600",
    8919 => "G919",
    9002 => "B2",
    9005 => "B5",
    9012 => "B12",
    9014 => "14",
    9038 => "B38",
    9100 => "B1",
    9103 => "B3",
    9120 => "B20",
    9165 => "65",
    9203 => "203",
    9205 => "Y5",
    9210 => "Y10",
    9301 => "Y1",
    9501 => "B501",
    9502 => "B502",
    _ => null,
  };
}

// 4930 洛阳市
String? _route4930(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 2), 16);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    0 => _nonzeroRouteNumber(txLine, start: 5, length: 3)?.toString(),
    41 => "41/V6",
    53 => "53/D1",
    85 => "85/V9",
    161 => "106",
    193 => "V8",
    205 => "205/D3",
    233 => const ["文旅专线", "文旅專線", "Wenlu Zhuanxian", "文旅専線"][language - 1],
    _ => routeNumber.toString(),
  };
}

// 5060 商丘市, 5570 岳阳市, 6320 防城港市
String? _route5060(String txLine) =>
    _nonzeroRouteNumber(txLine, start: 1, length: 3)?.toString();

// 5110 驻马店市
String? _route5110(String txLine, int language) {
  final start = txLine.substring(4, 8) == "0000" ? 0 : 2;
  final routeNumber = _nonzeroRouteNumber(txLine, start: start);
  if (routeNumber == null) return null;
  late final biyang = const ["泌阳", "泌陽", "Biyang ", "泌陽"][language - 1];
  late final lastTwoDigits = routeNumber.remainder(100);
  late final runan = const ["汝南", "汝南", "Runan ", "汝南"][language - 1];
  late final pingyu = const ["平舆", "平輿", "Pingyu ", "平輿"][language - 1];
  late final xincai = const ["新蔡", "新蔡", "Xincai ", "新蔡"][language - 1];
  late final suiping = const ["遂平", "遂平", "Suiping ", "遂平"][language - 1];
  late final queshan = const ["确山", "確山", "Queshan ", "確山"][language - 1];
  return switch (routeNumber) {
    >= 1 && < 100 => routeNumber.toString(),
    >= 2501 && < 2600 => "Y$lastTwoDigits",
    >= 1101 && < 1200 => "K$lastTwoDigits",
    8117 => "H1/H2",
    >= 2001 && < 2100 => "$queshan$lastTwoDigits",
    >= 1001 && < 1100 => "$suiping$lastTwoDigits",
    >= 5101 && < 5200 => "$xincai$lastTwoDigits",
    >= 1601 && < 1700 => "$pingyu$lastTwoDigits",
    >= 3001 && < 3100 => "$runan$lastTwoDigits",
    < 7001 || >= 7100 => null,
    _ => "$biyang${lastTwoDigits + 100}",
  };
}

// 5130 南阳市
String? _route5130(String txLine) {
  final start = txLine.substring(2, 6) == "0000" ? 0 : 2;
  final routeNumber = _nonzeroRouteNumber(
    txLine,
    start: start,
    length: 2,
    radix: 16,
  );
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    112 => "Z1",
    113 => "Z2",
    114 => "Z3",
    _ => routeNumber.toString(),
  };
}

// 5510 长沙市
String? _route5510(String txLine) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    >= 100 && < 1000 => routeNumber.toString(),
    < 1001 || >= 2000 => null,
    _ => "W${routeNumber.remainder(1000)}",
  };
}

// 5550 邵阳市
String? _route5550(String txLine) {
  return switch (txLine.substring(0, 4)) {
    "006E" => "10",
    "0075" => "17",
    "0083" => "31",
    "008E" => "42",
    _ => null,
  };
}

// 5620 娄底市
String? _route5620(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final lastThreeDigits = hexFirstFour!.remainder(1000);
  if ((hexFirstFour == null) || (lastThreeDigits == 0)) {
    return null;
  }
  return lastThreeDigits.toString();
}

// 5840 深圳市
String? _route5840(String txLine, _BusRouteSource source) {
  final code = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  if (code == null || code ~/ 10 == 0) return null;
  // The catalog alone requires a nonzero suffix. A primary record may
  // still identify the route when the last digit is zero.
  if (source == _BusRouteSource.catalog && code.remainder(10) == 0) return null;
  return (code ~/ 10).toString();
}

// 5850 珠海市
String? _route5850(String txLine, int language) {
  late final firstByte = txLine.substring(0, 2);
  late final character0 = txLine.codeUnitAt(0);
  late final characterText = String.fromCharCode(character0);
  late final decimalFirstByte = _tryParseRouteInteger(firstByte, 10);
  late final secondByte = txLine.substring(2, 4);
  late final character1 = txLine.codeUnitAt(1);
  switch (secondByte) {
    case "06":
      if (firstByte != "05") return null;
      return const [
        "珠海观光巴士",
        "珠海觀光巴士",
        "Zhuhai Tourist Bus",
        "珠海観光バス",
      ][language - 1];
    case "08":
      switch (firstByte) {
        case "01":
          return const [
            "观光巴士坦洲线",
            "觀光巴士坦洲線",
            "Tourist Bus Tanzhou Line",
            "観光バス坦洲線",
          ][language - 1];
        case "02":
          return const [
            "观光巴士井岸线",
            "觀光巴士井岸線",
            "Tourist Bus Jing'an Line",
            "観光バス井岸線",
          ][language - 1];
        case "81":
          return const [
            "万达通口岸巴士",
            "萬達通口岸巴士",
            "Wandatong Port Bus",
            "万達通口岸バス",
          ][language - 1];
        default:
          return null;
      }
    case "01":
      if (decimalFirstByte != null) {
        return switch (decimalFirstByte) {
          10 => "10/10A/x10",
          93 => "3A",
          _ => "$decimalFirstByte/x$firstByte",
        };
      }
      switch (firstByte[1]) {
        case 'E':
          if (character0 >= 49 && character0 < 56) return "L$characterText";
          return firstByte == '8E' ? 'G88' : null;
        case 'B':
          if (character0 < 49 || character0 >= 58) return null;
          return "826-$characterText";
        case 'D':
          if (firstByte != '1D') return null;
          return const [
            "吉大公交总站",
            "吉大公交總站",
            "Jida Bus Terminal",
            "吉大バスターミナル",
          ][language - 1];
        case 'F':
          if (firstByte == "0F") return "K10";
          if (firstByte == "1F") return "K1/K11";
          if (character0 >= 50 && character0 <= 57) return "K$characterText";
          return null;
        default:
          return null;
      }
    case "02":
      if (decimalFirstByte == null) return null;
      return switch (decimalFirstByte) {
        1 => const [
          "金湾通勤专线",
          "金灣通勤專線",
          "Jinwan Commuter Line",
          "金湾通勤専線",
        ][language - 1],
        3 => const [
          "洪湾渔港专线",
          "洪灣漁港專線",
          "Hongwan Fishing Port Line",
          "洪湾漁港専線",
        ][language - 1],
        _ => "Z$decimalFirstByte/Zx$firstByte",
      };
    case "03":
      if (character1 != 66) {
        if ((firstByte != "05") && (firstByte != "93")) {
          return null;
        }
        return "B2";
      }
      return switch (character0) {
        >= 49 && < 58 => "B$characterText",
        48 => "B20",
        _ => null,
      };
    default:
      return null;
  }
}

// 6110 南宁市
String? _route6110(String txLine, int language) {
  late final cityLoop = const ["城环", "城環", "Chenghuan ", "城環"][language - 1];
  late final trimmedCode = _trimRouteZeros(txLine.substring(5, 8));
  late final slice3to5 = txLine.substring(3, 5);
  late final middleFour = txLine.substring(4, 8);
  late final firstFour = txLine.substring(0, 4);
  switch (txLine.substring(3, 8)) {
    case "26001":
      return "${cityLoop}1";
    case "26002":
      return "${cityLoop}2";
    case "68004":
      return "BK4";
    default:
      if (firstFour == "8801") {
        return "BRT 1";
      }
      if (firstFour == "8802") {
        return "BRT 2";
      }
      if (middleFour == "8801") {
        return "BRT 1";
      }
      if (middleFour == "8802") {
        return "BRT 2";
      }
      switch (slice3to5) {
        case "30":
          return "${const ["横县", "橫縣", "Hengxian ", "横県"][language - 1]}$trimmedCode";
        case "01":
          return "K$trimmedCode";
        case "02":
          return "W$trimmedCode";
        case "03":
          return "D$trimmedCode";
        default:
          if (trimmedCode == "") {
            return null;
          }
          return trimmedCode;
      }
  }
}

// 6140 柳州市
String? _route6140(String txLine, int language, int? amountCents) {
  late final express = _expressPrefix[language - 1];
  late final section = _sectionSuffix[language - 1];
  late final airport = const [
    "机场快线",
    "機場快線",
    "Airport Express",
    "空港快線",
  ][language - 1];
  late final liujiang = const ["柳江", "柳江", "Liujiang ", "柳江"][language - 1];
  if (txLine.substring(2, 8) != "000000") {
    final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
    if (routeNumber == null) return null;
    late final lastDigit = routeNumber.remainder(10);
    return switch (routeNumber) {
      >= 601 && < 700 => const [
        "定制公交",
        "定製公交",
        "Dingzhi Bus",
        "定製バス",
      ][language - 1],
      >= 701 && < 706 => "$liujiang$lastDigit",
      2101 => airport,
      341 ||
      3401 => const ["阳和专线", "陽和專線", "Yang He Zhuanxian", "陽和専線"][language - 1],
      >= 8001 && < 8010 => "$express$lastDigit",
      8010 => "${express}1$section",
      8090 => "${express}9$section",
      9004 => const [
        "市民服务中心大站快线",
        "市民服務中心大站快線",
        "Shimin Fuwu Zhongxin Bus",
        "市民服務中心大站快線",
      ][language - 1],
      9006 => const [
        "旅游集散中心–市民服务中心公交专线",
        "旅遊集散中心–市民服務中心公交專線",
        "Luyou Jisan Zhongxin Bus",
        "旅遊集散中心–市民服務中心公交専線",
      ][language - 1],
      9007 => const [
        "胜利–市民服务中心公交专线",
        "勝利–市民服務中心公交專線",
        "Shengli Bus",
        "勝利–市民服務中心公交専線",
      ][language - 1],
      9008 => const [
        "工人医院总院柳江专线",
        "工人醫院總院柳江專線",
        "Gongren Yiyuan Bus",
        "工人医院総院柳江専線",
      ][language - 1],
      9009 => const [
        "工人医院总院柳石专线",
        "工人醫院總院柳石專線",
        "Gongren Yiyuan Bus",
        "工人医院総院柳石専線",
      ][language - 1],
      9028 => const [
        "人民广场–花岭工业园定制公交",
        "人民廣場–花嶺工業園區定製公交",
        "Renmin Guangchang – Hualing Bus",
        "人民広場–花嶺工業園区バス",
      ][language - 1],
      9029 => const [
        "古亭山–花岭工业园定制公交",
        "古亭山–花嶺工業園區定製公交",
        "Gutingshan – Hualing Bus",
        "古亭山–花嶺工業園区バス",
      ][language - 1],
      9030 => const [
        "西环–花岭工业园定制公交",
        "西環–花嶺工業園區定製公交",
        "Xihuan – Hualing Bus",
        "西環–花嶺工業園区バス",
      ][language - 1],
      _ => routeNumber.toString(),
    };
  }
  final firstByte = txLine.substring(0, 2);
  late final fare = _requireBusInput(amountCents);
  return switch (firstByte) {
    "00" => null,
    "0A" => switch (fare) {
      -135 => "10",
      -90 => "522",
      _ => null,
    },
    "15" => "21/$airport",
    "40" => switch (fare) {
      -180 => "64",
      -90 => "BRT",
      _ => null,
    },
    "41" || "43" || "47" || "49" => switch (fare) {
      -180 => int.parse(firstByte, radix: 16).toString(),
      -90 => "$express${firstByte[1]}",
      _ => null,
    },
    "42" || "45" || "46" || "48" => "$express${firstByte[1]}",
    "4A" => "${express}1$section",
    "55" => const ["阳和专线", "陽和專線", "Yang He Zhuanxian", "陽和専線"][language - 1],
    "9A" => "${express}9$section",
    "BD" => "${liujiang}1",
    "BE" => "${liujiang}2",
    "BF" => "${liujiang}3",
    "F5" => "501",
    "F6" => "502",
    "F7" => "503",
    "F9" => "505",
    "FA" => "506",
    "FB" => "507",
    "FC" => "508",
    "FD" => "509",
    "FF" => "511",
    _ => _tryParseRouteInteger(firstByte, 16).toString(),
  };
}

// 6410 海口市
String? _route6410(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  late final tour = _tourPrefix[language - 1];
  late final lastTwoDigits = routeNumber.remainder(100);
  late final airport = const ["机场", "機場", "Airport ", "空港"][language - 1];
  late final special = const ["专线", "專線", "Zhuanxian ", "専線"][language - 1];
  late final express = _expressSuffix[language - 1];
  return switch (routeNumber) {
    >= 1 && < 300 => routeNumber.toString(),
    304 => "${tour}1",
    327 => "K3",
    328 => "28$express",
    330 => "K5",
    337 => "37$express",
    378 => "${airport}1",
    379 => "${airport}2",
    385 => "603",
    >= 393 && <= 396 => (614 + (routeNumber - 393)).toString(),
    >= 300 && < 400 => null,
    400 => "${const ["市郊", "市郊", "Shijiao ", "市郊"][language - 1]}2",
    401 => "${special}3",
    402 => "K2",
    448 => "${special}2",
    700 => "${airport}3",
    708 => "${tour}7",
    723 => "G16",
    724 => "G36",
    726 => "G90",
    729 => "G30",
    731 => "G43",
    732 => "K35",
    733 => "G59",
    736 => "G14",
    737 => "G54",
    739 => "604",
    740 => "612",
    741 => "618",
    742 => "624",
    748 => "G37",
    749 => "G45",
    _ when lastTwoDigits == 0 => null,
    _ => lastTwoDigits.toString(),
  };
}

// 6550 自贡市
String? _route6550(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    85 => const [
      "自贡–邓关线",
      "自貢–鄧關線",
      "Zigong–Dengguan Line",
      "自貢–鄧関線",
    ][language - 1],
    101 => const [
      "观灯旅游专线11号线",
      "觀燈旅遊專線11號線",
      "Guandeng Line 11",
      "観灯11号線",
    ][language - 1],
    103 => const [
      "观灯旅游专线6号线",
      "觀燈旅遊專線6號線",
      "Guandeng Line 6",
      "観灯6号線",
    ][language - 1],
    111 => "G1",
    _ => routeNumber.toString(),
  };
}

// 6580 德阳市
String? _route6580(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    281 => const [
      "泰山路快线",
      "泰山路快線",
      "Taishan Lu Kuaixian",
      "泰山路快線",
    ][language - 1],
    < 1 || >= 1000 => null,
    _ => routeNumber.toString(),
  };
}

// 6584 广汉市
String? _route6584(String txLine) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    >= 1 && < 1000 => routeNumber.toString(),
    1002 => "C2",
    _ => null,
  };
}

// 6670 眉山市
String? _route6670(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine, start: 4);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    1010 => "S101",
    1305 => "XK4",
    1307 => "SK102",
    50 || >= 501 && < 505 => "T$routeNumber",
    >= 1 && < 1000 => routeNumber.toString(),
    < 5001 || >= 6000 => null,
    _ => "T${routeNumber.remainder(100)}",
  };
}

// 6710 宜宾市, 8730 吴忠市
String? _route6710(String txLine) =>
    _nonzeroRouteNumber(txLine, start: 2, length: 2)?.toString();

// 6730 南充市
String? _route6730(String txLine) {
  late final slice5to8 = txLine.substring(5, 8);
  if ((txLine.codeUnitAt(4) != 48) || (slice5to8 == "000")) {
    return null;
  }
  return _trimRouteZeros(slice5to8);
}

// 6810 康定市
String? _route6810(String txLine, int language) {
  late final kangding = const ["康定", "康定", "Kangding ", "康定"][language - 1];
  final routeNumber = _tryParseRouteInteger(txLine.substring(4, 8));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    1 => "${kangding}1",
    2 => "${kangding}2",
    111 => const [
      "姑咱镇公交/四川民族学院专线",
      "姑咱鎮公交/四川民族學院專線",
      "Guza Bus / Sichuan Minzu College Line",
      "姑咱バス/四川民族学院専線",
    ][language - 1],
    _ => null,
  };
}

// 6900 重庆市
String? _route6900(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    7801 =>
      "${const ["机场快车", "機場快車", "Airport Bus ", "空港バス"][language - 1]}K01",
    9320 => "T320",
    9912 => "T112",
    9998 => "T198",
    _ => routeNumber.toString(),
  };
}

// 7380 楚雄州
String? _route7380(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  if ((routeNumber < 4001) || (routeNumber >= 4010)) {
    return routeNumber.toString();
  }
  return "K${routeNumber.remainder(10)}";
}

// 7710 拉萨市
String? _route7710(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    88 => "L2",
    101 => "5",
    83 => "K01",
    84 => "K02",
    85 => "K03",
    _ => routeNumber.toString(),
  };
}

// 7904 西咸新区
String? _route7904(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine, radix: 16);
  if (routeNumber == null) return null;
  if (routeNumber == 1840) {
    return "${const ["副", "副", "Fu ", "副"][language - 1]}840";
  }
  return routeNumber.toString();
}

// 7910 西安市
String? _route7910(String txLine, int language) {
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final lastTwoDigits = routeNumber.remainder(100);
  late final gaoxin = const ["高新", "高新", "Gaoxin ", "高新"][language - 1];
  late final line = _lineSuffix[language - 1];
  late final gangwu = const ["港务", "港務", "Gangwu ", "港務"][language - 1];
  late final loop = const ["环线", "環線", "Circle Line ", "環状線"][language - 1];
  late final aerospace = const ["航天", "航天", "Hangtian ", "航天"][language - 1];
  late final exhibition = const ["会展", "會展", "Huizhan ", "会展"][language - 1];
  String? matchGroup1() {
    if (!(((routeNumber != 2101) &&
        ((routeNumber < 2104) || (routeNumber >= 2106))))) {
      return "$exhibition$lastTwoDigits$line";
    }
    return switch (routeNumber) {
      7001 => "${exhibition}3$line",
      2006 || 2107 => "${_tourPrefix[language - 1]}$lastTwoDigits",
      2108 => "${gaoxin}8$line",
      2201 => "S1",
      4999 => const [
        "长安旅游专线",
        "長安旅遊專線",
        "Chang'an Tourist Line",
        "長安観光専線",
      ][language - 1],
      >= 4001 && < 5000 => (routeNumber.remainder(1000)).toString(),
      >= 3001 && < 3003 =>
        "${const ["二环", "二環", "Erhuan ", "二環"][language - 1]}$lastTwoDigits$line",
      3003 => const ["教育专线", "教育專線", "Jiaoyu Zhuanxian", "教育専線"][language - 1],
      3011 => "S2",
      5001 =>
        "${const ["曲江旅游", "曲江旅遊", "Qujiang Tourist ", "曲江観光"][language - 1]}$loop",
      5002 => "$aerospace${loop}1$line",
      5003 => "$aerospace${loop}2$line",
      5005 => "S3",
      5006 => "S11",
      5007 => "S16",
      5008 => "S17",
      5009 => "S22",
      6001 => "$gangwu${loop}1$line",
      6002 => "$gangwu${loop}2$line",
      6009 => "${gaoxin}9$line",
      6014 => "S4",
      6015 => "S14",
      6018 => "S18",
      6023 => "S23",
      7002 => "S5",
      7003 => "S8",
      7004 => "S27",
      8004 => const [
        "西蓝旅游公交专线",
        "西藍旅遊公交專線",
        "Xilan Tourist Bus",
        "西藍観光バス",
      ][language - 1],
      8006 => "S9",
      8007 => "S15",
      < 9001 || >= 9010 => routeNumber.toString(),
      _ => "$gaoxin$lastTwoDigits$line",
    };
  }

  switch (firstFour) {
    case "00A5":
      return "165";
    case "00EB":
      return "235";
    case "0384":
      return "900";
    case "177F":
      return "S14";
    default:
      if ((decimalFirstFour == null) || (routeNumber == 0)) {
        return null;
      }
      return switch (routeNumber) {
        1006 => "S6",
        1007 => "S7",
        1020 => "S20",
        1024 => "S24",
        >= 1401 && < 1405 || 1408 || >= 3005 && < 3007 || >= 3009 && < 3011 =>
          "${const ["全运", "全運", "Quanyun ", "全運"][language - 1]}$lastTwoDigits$line",
        _ => matchGroup1(),
      };
  }
}

// 7990 汉中市
String? _route7990(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final lastFourDigits = hexFirstFour!.remainder(10000);
  if ((hexFirstFour == null) || (lastFourDigits == 0)) {
    return null;
  }
  return lastFourDigits.toString();
}

// 8040 延安市
String? _route8040(String txLine, int language) {
  final routeNumber = _tryParseRouteInteger(txLine.substring(0, 4));
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    33 => const ["教育专线", "教育專線", "Jiaoyu Zhuanxian", "教育専線"][language - 1],
    >= 1 && < 1000 => routeNumber.toString(),
    2005 => "5${_expressSuffix[language - 1]}",
    >= 2001 && < 3000 => (routeNumber.remainder(1000)).toString(),
    5000 =>
      "${const ["机场巴士", "機場巴士", "Airport Bus ", "空港バス"][language - 1]}3${_lineSuffix[language - 1]}",
    _ => null,
  };
}

// 8210 兰州市
String? _route8210(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    201 => const [
      "金城观光线",
      "金城觀光線",
      "Jincheng Tourist Line",
      "金城観光線",
    ][language - 1],
    330 || 331 => "BRT",
    360 => "K102",
    >= 1 && < 1000 => routeNumber.toString(),
    2005 => "Q5",
    3005 => "F5",
    4077 => "Q77",
    8701 => "Q87",
    < 8001 || >= 8100 => null,
    _ =>
      "${const ["新区", "新區", "Xinqu ", "新区"][language - 1]}${routeNumber.remainder(1000)}",
  };
}

// 8510 西宁市
String? _route8510(String txLine, int language) {
  final radix = txLine.substring(8, 12) == "8510" ? 10 : 16;
  final number = _tryParseRouteInteger(txLine.substring(0, 4), radix);
  if (number == null || number == 0) return null;
  return switch (number) {
    2001 => "T2",
    602 => "${_tourPrefix[language - 1]}2",
    603 => "K1",
    604 => "K2",
    605 => "K3",
    606 => "K4",
    _ => number.toString(),
  };
}

// 8590 海西州
String? _route8590(String txLine) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return (routeNumber.remainder(100)).toString();
}

// 8710 银川市
String? _route8710(String txLine, int language) {
  if (txLine.startsWith("B001")) return "BRT";
  final routeNumber = _nonzeroRouteNumber(txLine, start: 1, length: 3);
  if (routeNumber == null) return null;
  if ((routeNumber < 901) || (routeNumber >= 910)) {
    return routeNumber.toString();
  }
  return "${_tourPrefix[language - 1]}${routeNumber.remainder(100)}";
}

// 8810 乌鲁木齐市
String? _route8810(String txLine, int language) {
  final routeNumber = _nonzeroRouteNumber(txLine);
  if (routeNumber == null) return null;
  return switch (routeNumber) {
    403 => "S403",
    410 => "S410/420",
    528 => "528A",
    1701 => "S201",
    >= 5101 && <= 5104 ||
    >= 5501 && <= 5503 ||
    5303 ||
    5401 ||
    5402 ||
    5405 ||
    5406 ||
    5602 ||
    5603 => "S${routeNumber - 5000}",
    5311 => "5301",
    6201 => "62${_sectionSuffix[language - 1]}",
    1617 => "K2",
    1618 => "K3",
    4002 => "S601",
    4003 => "S202",
    5361 => "536A",
    5362 => "536B",
    8301 => "S301",
    8302 => "S302",
    _ => routeNumber.toString(),
  };
}
