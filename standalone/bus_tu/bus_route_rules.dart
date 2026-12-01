// Ported from Trip Reader 1.7.17-cn, L0.a0.r. The city numbers are TU codes.
part 'shanghai_bus_names.dart';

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
  String? resolveShanghaiName(int code, int language) =>
      shanghaiRouteName?.call(code, language) ??
      _originalShanghaiBusName(code, language);
  try {
    switch (cityCode) {
      case -2:
      case 2320:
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
        return _route1270(txLine);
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
        return _route1770(txLine);
      case 1810:
        return _route1810(txLine);
      case 1910:
        return _route1910(txLine, language, amountCents);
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
        return _route2410(secondaryAreaCode, txLine);
      case 2420:
        return _route2420(txLine);
      case 2430:
        return _route2430(txLine);
      case 2640:
        return _route2640(txLine, date);
      case 2690:
        return _route2690(txLine, language);
      case 2900:
        return _route2900(txLine, language, date, resolveShanghaiName);
      case 3010:
        return _route3010(txLine, language);
      case 3020:
        return _route3020(txLine, language);
      case 3030:
        return _route3030(txLine, language);
      case 3040:
        return _route3040(txLine, language);
      case 3050:
        return _route3050(areaCode, txLine, language);
      case 3052:
        return _route3052(txLine, language);
      case 3070:
        return _route3070(txLine, language);
      case 3110:
        return _route3110(txLine, language);
      case 3120:
        return _route3120(txLine, language, amountCents, date);
      case 3140:
        return _route3140(txLine, language, date);
      case 3142:
        return _route3142(txLine, language);
      case 3162:
        return _route3162(txLine);
      case 3163:
        return _route3163(txLine);
      case 3316:
        return _route3316(txLine);
      case 3320:
        return _route3320(txLine, language);
      case 3330:
        return _route3330(txLine, language);
      case 3360:
        return _route3360(txLine);
      case 3370:
        return _route3370(txLine, language, date);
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
      case 3660:
      case 3740:
      case 3760:
      case 3790:
      case 4730:
      case 5630:
      case 5920:
      case 6650:
        return _route3660(txLine);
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
        return _route5840(txLine);
      case 5850:
        return _route5850(txLine, language);
      case 6110:
        return _route6110(txLine, language);
      case 6140:
        return _route6140(txLine, language, amountCents);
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
      case 8840:
      case 8940:
        return _route8840(txLine);
      default:
        return null;
    }
  } on FormatException {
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

int _parseRouteInteger(String value, int radix) =>
    _tryParseRouteInteger(value, radix) ??
    (throw FormatException('Invalid route number', value));

int _javaRouteHash(String value) {
  var hash = 0;
  for (final unit in value.codeUnits) {
    hash = (31 * hash + unit).toSigned(32);
  }
  return hash;
}

String _dropRouteStart(String value, int count) =>
    value.substring(count > value.length ? value.length : count);

String _takeRouteStart(String value, int count) =>
    value.substring(0, count > value.length ? value.length : count);

String _takeRouteEnd(String value, int count) =>
    value.substring(count > value.length ? 0 : value.length - count);

String _trimRouteStart(String value, int character) {
  var start = 0;
  while (start < value.length && value.codeUnitAt(start) == character) {
    start++;
  }
  return value.substring(start);
}

// -2 通用分支, 2320 盘锦市
String? _routeGeneric(String txLine) {
  late final slice1to4 = txLine.substring(1, 4);
  if ((txLine.codeUnitAt(0) == 48) && (slice1to4 != "000")) {
    return _trimRouteStart(slice1to4, 48);
  }
  return null;
}

// 1000 北京市
String? _route1000(String txLine, int language) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final label = const ["区间", "區間", " Qujian", "区間"][language - 1];
  late final label2 = const ["快", "快", " Kuai", "快"][language - 1];
  late final label3 = const [
    "快速直达专线",
    "快速直達專線",
    "Kuaisu Zhida ",
    "快速直達専線",
  ][language - 1];
  late final label4 = const ["特", "特", "Te ", "特"][language - 1];
  late final label5 = const ["内", "內", " Nei", "内"][language - 1];
  late final label6 = const ["外", "外", " Wai", "外"][language - 1];
  late final thousands = (routeNumber ~/ 1000);
  late final lastFour = txLine.substring(8, 12);
  late final label7 = const ["兴", "興", "Xing ", "興"][language - 1];
  late final label8 = const ["顺", "順", "Shun ", "順"][language - 1];
  late final label9 = const ["空港", "空港", "Konggang ", "空港"][language - 1];
  String? matchGroup1() {
    if ((lastThreeDigits == 1) || (lastThreeDigits == 2)) {
      return "${const ["兴航城", "興航城", "Xinghangcheng ", "興航城"][language - 1]}$lastThreeDigits";
    }
    if (lastThreeDigits == 36) {
      return const ["兴环一线", "興環一線", "Xinghuan 1", "興環一線"][language - 1];
    }
    if (lastThreeDigits == 60) {
      return const ["兴西环线", "興西環線", "Xingxi Huanxian", "興西環線"][language - 1];
    }
    if (lastThreeDigits == 330) {
      return const ["兴环二线", "興環二線", "Xinghuan 2", "興環二線"][language - 1];
    }
    if (lastThreeDigits == 680) {
      return "${label7}68";
    }
    if (lastThreeDigits == 720) {
      return "${label7}72$label5";
    }
    if (lastThreeDigits == 721) {
      return "${label7}72$label6";
    }
    return "$label7$lastThreeDigits";
  }

  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  switch (_javaRouteHash(lastFour)) {
    case 1477633:
      if (lastFour != "0001") {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      if (thousands == 0) {
        return lastThreeDigits.toString();
      }
      if (thousands == 2) {
        if (lastThreeDigits == 418) {
          return "418$label";
        }
        if (lastThreeDigits == 919) {
          return "919$label";
        }
        return "$lastThreeDigits$label";
      }
      if (thousands == 40) {
        if (lastThreeDigits == 1) {
          return const ["燕郊专线", "燕郊專線", "Yanjiao Zhuanxian", "燕郊専線"][language -
              1];
        }
        if (lastThreeDigits == 113) {
          return const ["集体出行3", "集體出行3", "Jitichuxing 3", "集体出行3"][language -
              1];
        }
        if (lastThreeDigits == 121) {
          return const [
            "北京密码通勤班车",
            "北京密碼通勤班車",
            "Beijing Mima Tongqin",
            "北京密碼通勤班車",
          ][language - 1];
        }
        if (lastThreeDigits == 122) {
          return const ["高家坡班车", "高家坡班車", "Gaojiapo Banche", "高家坡班車"][language -
              1];
        }
        if (lastThreeDigits == 903) {
          return const [
            "北京妇产医院东院专线",
            "北京婦產醫院東院專線",
            "Beijing Fuchanyiyuan Dongyuan Zhuanxian",
            "北京婦産医院東院専線",
          ][language - 1];
        }
        if (lastThreeDigits == 904) {
          return const [
            "少年宫专线",
            "少年宮專線",
            "Children's Palace Zhuanxian",
            "少年宮専線",
          ][language - 1];
        }
        switch (lastThreeDigits) {
          case 404:
            return const [
              "北京朝阳站地铁摆渡车",
              "北京朝陽站地鐵擺渡車",
              "Beijing Chaoyang Station Subway Shuttle",
              "北京朝陽駅地下鉄シャトル",
            ][language - 1];
          case 405:
            return const [
              "北京丰台站夜间摆渡车",
              "北京豐台站夜間擺渡車",
              "Beijing Fengtai Station Night Shuttle",
              "北京豊台駅夜間シャトル",
            ][language - 1];
          case 406:
            return const [
              "副中心三大建筑摆渡车",
              "副中心三大建築擺渡車",
              "Fuzhongxin Shuttle",
              "副中心三大建築シャトル",
            ][language - 1];
          default:
            return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
        }
      }
      if (thousands == 60) {
        return "$lastThreeDigits$label2";
      }
      if (thousands == 62) {
        return "${const ["夜", "夜", "Ye ", "夜"][language - 1]}$lastThreeDigits";
      }
      if (thousands == 37) {
        if (lastThreeDigits == 100) {
          return const [
            "凤河营通勤班车",
            "鳳河營通勤班車",
            "Tongqin Fengheying",
            "通勤鳳河営",
          ][language - 1];
        }
        if (lastThreeDigits == 833) {
          return const [
            "通勤朱家坟",
            "通勤朱家墳",
            "Tongqin Zhujiafen",
            "通勤朱家墳",
          ][language - 1];
        }
        if (lastThreeDigits == 844) {
          return const ["通勤礼贤", "通勤禮賢", "Tongqin Lixian", "通勤礼賢"][language - 1];
        }
        if (lastThreeDigits == 848) {
          return const [
            "通勤海子角",
            "通勤海子角",
            "Tongqin Haizijiao",
            "通勤海子角",
          ][language - 1];
        }
        if (lastThreeDigits == 890) {
          return const [
            "通勤苹果园",
            "通勤蘋果園",
            "Tongqin Pingguoyuan",
            "通勤蘋果園",
          ][language - 1];
        }
        if (lastThreeDigits == 951) {
          return const [
            "通勤石花洞",
            "通勤石花洞",
            "Tongqin Shihuadong",
            "通勤石花洞",
          ][language - 1];
        }
        if (lastThreeDigits == 955) {
          return const [
            "通勤东方太阳城",
            "通勤東方太陽城",
            "Tongqin Dongfangtaiyangcheng",
            "通勤東方太陽城",
          ][language - 1];
        }
        if (lastThreeDigits == 969) {
          return const ["通勤向阳", "通勤向陽", "Tongqin Xiangyang", "通勤向陽"][language -
              1];
        }
        if (lastThreeDigits == 917) {
          return const [
            "通勤东湖港",
            "通勤東湖港",
            "Tongqin Donghugang",
            "通勤東湖港",
          ][language - 1];
        }
        if (lastThreeDigits == 918) {
          return const ["通勤关上", "通勤關上", "Tongqin Guanshang", "通勤関上"][language -
              1];
        }
        return "$lastThreeDigits${const ["通勤快车", "通勤快車", " Commuter Express", "通勤快車"][language - 1]}";
      }
      if (thousands != 38) {
        if (thousands == 42) {
          return "${const ["临", "臨", "Lin ", "臨"][language - 1]}$lastThreeDigits";
        }
        if (thousands == 43) {
          return "$label4$lastThreeDigits";
        }
        switch (thousands) {
          case 11:
            if (lastThreeDigits == 1) {
              return const [
                "雄安高铁巴士1线",
                "雄安高鐵巴士1線",
                "Xiong'an Gaotie Bus 1",
                "雄安高鉄バス1号",
              ][language - 1];
            }
            if (lastThreeDigits == 2) {
              return const [
                "雄安高铁巴士2线",
                "雄安高鐵巴士2線",
                "Xiong'an Gaotie Bus 2",
                "雄安高鉄バス2号",
              ][language - 1];
            }
            if (lastThreeDigits == 52) {
              return const [
                "雄安高铁巴士2线旅游专线",
                "雄安高鐵巴士2線旅遊專線",
                "Xiong'an Gaotie Bus 2 Tourist Line",
                "雄安高鉄バス2号観光線",
              ][language - 1];
            }
            return null;
          case 12:
            return "${const ["通医专线", "通醫專線", "Tongyi Zhuanxian ", "通医専線"][language - 1]}$lastThreeDigits";
          case 13:
            if (lastThreeDigits == 501) {
              return const [
                "朝阳文旅公交专线",
                "朝陽文旅公交專線",
                "Chaoyang Wenlu Bus",
                "朝陽文旅バス",
              ][language - 1];
            }
            if (lastThreeDigits == 502) {
              return const [
                "朝阳文旅公交专线区间",
                "朝陽文旅公交專線區間",
                "Chaoyang Wenlu Bus Qujian",
                "朝陽文旅バス区間",
              ][language - 1];
            }
            return "${const ["通游专线", "通遊專線", "Tongyou Zhuanxian ", "通遊専線"][language - 1]}$lastThreeDigits";
          default:
            switch (thousands) {
              case 21:
                return "C$lastThreeDigits";
              case 22:
                return "F$lastThreeDigits";
              case 23:
                return "X$lastThreeDigits";
              case 24:
                return "${const ["专", "專", "Zhuan ", "専"][language - 1]}$lastThreeDigits";
              default:
                switch (thousands) {
                  case 28:
                    if (lastThreeDigits == 101) {
                      return "S101";
                    }
                    return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
                  case 29:
                    return "T$lastThreeDigits";
                  case 30:
                    return lastThreeDigits.toString();
                  case 31:
                    return "${const ["房", "房", "Fang ", "房"][language - 1]}$lastThreeDigits";
                  case 32:
                    return "Y$lastThreeDigits";
                  case 33:
                    return "M$lastThreeDigits";
                  case 34:
                    return "H$lastThreeDigits";
                  default:
                    switch (thousands) {
                      case 50:
                        return lastThreeDigits.toString();
                      case 51:
                        return "$lastThreeDigits$label5";
                      case 52:
                        return "$lastThreeDigits$label6";
                      default:
                        switch (thousands) {
                          case 55:
                            return "$label4$lastThreeDigits$label5";
                          case 56:
                            return "$label4$lastThreeDigits$label6";
                          case 57:
                            return "$lastThreeDigits$label2$label5";
                          case 58:
                            return "$lastThreeDigits$label2$label6";
                          default:
                            return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
                        }
                    }
                }
            }
        }
      }
      switch (lastThreeDigits) {
        case 21:
          return "${label3}139";
        case 25:
          return "${label3}25";
        case 52:
          return "${label3}52";
        case 61:
          return "${label3}61";
        case 81:
          return "${label3}81";
        case 103:
          return "${label3}21";
        case 104:
          return "${label3}36";
        case 120:
          return "${label3}141";
        case 153:
          return "${label3}153";
        case 157:
          return "${label3}157";
        case 159:
          return "${label3}213";
        case 160:
          return "${label3}160";
        case 161:
          return "${label3}161";
        case 163:
          return "${label3}163";
        case 165:
          return "${label3}165";
        case 183:
          return "${label3}183";
        case 202:
          return "${label3}22";
        case 203:
          return "${label3}23";
        case 207:
          return "${label3}207";
        case 210:
          return "${label3}91";
        case 211:
          return "${label3}211";
        case 213:
          return "${label3}109";
        case 215:
          return "${label3}215";
        case 302:
          return "${label3}24";
        case 305:
          return "${label3}45";
        case 310:
          return "${label3}97";
        case 315:
          return "${label3}120";
        case 318:
          return "${label3}131";
        case 325:
          return "${label3}145";
        case 326:
          return "${label3}146";
        case 329:
          return "${label3}181";
        case 330:
          return "${label3}182";
        case 403:
          return "${label3}26";
        case 404:
          return "${label3}39";
        case 412:
          return "${label3}178";
        case 413:
          return "${label3}179";
        case 503:
          return "${label3}15";
        case 706:
          return "${label3}54";
        case 806:
          return "${label3}58";
        case 807:
          return "${label3}59";
        case 903:
          return "${label3}35";
        case 907:
          return "${label3}94";
        case 908:
          return const [
            "儿研所专线",
            "兒研所專線",
            "Eryansuo Zhuanxian",
            "児研所専線",
          ][language - 1];
        case 911:
          return const [
            "北京后花园临线",
            "北京後花園臨線",
            "Beijing Houhuayuan Linxian",
            "北京後花園臨線",
          ][language - 1];
        case 921:
          return "${label3}201";
        case 923:
          return "${label3}203";
        default:
          return label3;
      }
    case 1477665:
      if (lastFour == "0012") {
        return "T$lastThreeDigits";
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477666:
      if ((lastFour == "0013") && (thousands == 24)) {
        return "${const ["专", "專", "Zhuan ", "専"][language - 1]}$lastThreeDigits";
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477667:
      if (lastFour == "0014") {
        return "${const ["运通", "運通", "Yuntong ", "運通"][language - 1]}$lastThreeDigits";
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477685:
      if (lastFour != "001F") {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      if ((lastThreeDigits < 1) || (lastThreeDigits >= 80)) {
        return "${const ["郊", "郊", "Jiao ", "郊"][language - 1]}$lastThreeDigits";
      }
      return "${const ["密", "密", "Mi ", "密"][language - 1]}$lastThreeDigits";
    case 1477694:
      if (lastFour != "0020") {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      if ((lastThreeDigits < 1) || (lastThreeDigits >= 80)) {
        return "${const ["郊", "郊", "Jiao ", "郊"][language - 1]}$lastThreeDigits";
      }
      return "${const ["密", "密", "Mi ", "密"][language - 1]}$lastThreeDigits";
    case 1477695:
      if (lastFour == "0021") {
        return "${const ["昌", "昌", "Chang ", "昌"][language - 1]}$lastThreeDigits";
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477697:
      if (lastFour == "0023") {
        return matchGroup1();
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477698:
      if (lastFour == "0024") {
        return matchGroup1();
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477701:
      if (lastFour == "0027") {
        return "${const ["通", "通", "Tong ", "通"][language - 1]}$lastThreeDigits";
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477713:
      if (lastFour != "002C") {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      if (routeNumber == 21012) {
        return "${label8}42";
      }
      if (routeNumber == 22074) {
        return const [
          "国门智慧城专线",
          "國門智慧城專線",
          "Guomen Zhihuicheng Zhuanxian",
          "国門智慧城専線",
        ][language - 1];
      }
      if (routeNumber == 57566) {
        return "${label8}73";
      }
      return "$label8$lastThreeDigits";
    case 1477714:
      if (lastFour != "002D") {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      if (routeNumber == 71) {
        return "${label9}10";
      }
      if (routeNumber == 72) {
        return "${label9}15";
      }
      if (routeNumber == 74) {
        return "${label9}11";
      }
      if (routeNumber == 75) {
        return "${label9}5$label";
      }
      if (routeNumber == 83) {
        return "${label9}3$label";
      }
      if ((routeNumber < 61) || (routeNumber >= 100)) {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      return "$label9${(lastThreeDigits + -60)}";
    case 1477715:
      if (lastFour == "002E") {
        return "${const ["平", "平", "Ping ", "平"][language - 1]}$lastThreeDigits";
      }
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
    case 1477716:
      if (lastFour != "002F") {
        return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
      }
      if (routeNumber == 53090) {
        return const ["平谷–三河", "平谷–三河", "Pinggu–Sanhe", "平谷–三河"][language - 1];
      }
      return "${const ["郊", "郊", "Jiao ", "郊"][language - 1]}$lastThreeDigits";
    default:
      return "${const ["其他", "其他", "Other ", "その他"][language - 1]}$lastThreeDigits";
  }
}

// 1121 天津市
String? _route1121(String txLine, int language) {
  late final decimalCode = _tryParseRouteInteger(
    _takeRouteStart(txLine, 4),
    10,
  );
  late final routeNumber = decimalCode!;
  late final label = const ["快速", "快速", "Kuaisu ", "快速"][language - 1];
  late final label2 = const ["观光", "觀光", "Guanguang ", "観光"][language - 1];
  late final lastTwoDigits = routeNumber.remainder(100);
  if ((decimalCode == null) || (routeNumber == 0)) {
    return null;
  }
  if (txLine.substring(8, 12) != "0004") {
    return (routeNumber.remainder(1000)).toString();
  }
  if (routeNumber == 748) {
    return const ["大沙河专线", "大沙河專線", "Dashahe Bus", "大沙河専線"][language - 1];
  }
  if (!(((routeNumber < 7401) || (routeNumber >= 7409)))) {
    return "${const ["宝", "寶", "Bao ", "宝"][language - 1]}${(lastTwoDigits + 1)}";
  }
  if (!(((routeNumber < 7409) || (routeNumber >= 7415)))) {
    return "${const ["蓟", "薊", "Ji ", "薊"][language - 1]}${(lastTwoDigits - 8)}";
  }
  if (routeNumber == 8001) {
    return "${label2}1";
  }
  if (routeNumber == 8002) {
    return "${label2}2";
  }
  if (routeNumber == 8203) {
    return "${label2}3";
  }
  if (routeNumber == 8101) {
    return "${label}1";
  }
  if (routeNumber == 8102) {
    return "${label}2";
  }
  return (routeNumber.remainder(1000)).toString();
}

// 1210 石家庄市
String? _route1210(String txLine, int language) {
  late final label = const ["2环", "2環", "2-huan ", "2環"][language - 1];
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label2 = const ["快", "快", "Kuai ", "快"][language - 1];
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber2 = decimalMiddleFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (routeNumber != 0) {
    if (routeNumber == 725) {
      return "72";
    }
    if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
      return routeNumber.toString();
    }
    if (routeNumber == 5206) {
      return "206";
    }
    if (routeNumber == 5555) {
      return const ["机场公交专线", "機場專線", "Airport Bus", "空港バス"][language - 1];
    }
    if (!(((routeNumber < 5001) || (routeNumber >= 6000)))) {
      return "$label2${routeNumber.remainder(1000)}";
    }
    if (routeNumber == 9901) {
      return "${label}1";
    }
    if (routeNumber == 9902) {
      return "${label}2";
    }
    return null;
  }
  if (decimalMiddleFour == null) {
    return null;
  }
  if (routeNumber2 == 725) {
    return "72";
  }
  if (!(((routeNumber2 < 1) || (routeNumber2 >= 1000)))) {
    return routeNumber2.toString();
  }
  if (routeNumber2 == 5206) {
    return "206";
  }
  if (routeNumber2 == 5555) {
    return const ["机场公交专线", "機場專線", "Airport Bus", "空港バス"][language - 1];
  }
  if (!(((routeNumber2 < 5001) || (routeNumber2 >= 6000)))) {
    return "$label2${routeNumber2.remainder(1000)}";
  }
  if (routeNumber2 == 9901) {
    return "${label}1";
  }
  if (routeNumber2 == 9902) {
    return "${label}2";
  }
  return null;
}

// 1240 唐山市
String? _route1240(String txLine, int language) {
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber = decimalMiddleFour!;
  late final label = const ["游", "遊", "You ", "遊"][language - 1];
  if (decimalMiddleFour == null) {
    return null;
  }
  if (routeNumber == 6013) {
    return "D03";
  }
  if (routeNumber == 6014) {
    return "D02";
  }
  if (routeNumber == 6015) {
    return "D01${const ["支", "支", " Zhi", "支"][language - 1]}";
  }
  if (routeNumber == 8701) {
    return "K3";
  }
  if (routeNumber == 9001) {
    return "D01";
  }
  if (routeNumber == 19) {
    return "${label}5";
  }
  if (routeNumber == 40) {
    return "${label}6";
  }
  if (routeNumber == 63) {
    return "${label}7";
  }
  if ((routeNumber < 1) || (routeNumber >= 1000)) {
    return null;
  }
  return routeNumber.toString();
}

// 1270 邯郸市, 1730 吕梁市, 2240 抚顺市, 2340 朝阳市, 2491 延吉市, 2720 佳木斯市, 3023 宜兴市, 3918 平潭县, 3990 漳州市, 4550 东营市, 4580 潍坊市, 4790 莱芜区, 4960 安阳市, 5230 十堰市, 5540 衡阳市, 5860 汕头市, 6560 攀枝花市, 6620 遂宁市, 6743 阆中市, 6770 雅安市, 6840 西昌市, 7010 贵阳市, 7050 铜仁市, 7310 昆明市, 7530 保山市, 8030 商洛市, 8250 天水市
String? _route1270(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 1340 保定市
String? _route1340(String txLine, int language) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final label = const ["游", "遊", "You ", "遊"][language - 1];
  late final label2 = const ["区间", "區間", " Qujian", "区間"][language - 1];
  late final label3 = const ["雄县", "雄縣", "Xiongxian ", "雄県"][language - 1];
  late final label4 = const ["雄安", "雄安", "Xiong'an ", "雄安"][language - 1];
  late final label5 = const ["新", "新", "Xin ", "新"][language - 1];
  if (hexFirstFour == null) {
    return null;
  }
  if (txLine.substring(8, 11) == "900") {
    if (routeNumber == 0) {
      return null;
    }
    if (routeNumber == 323) {
      return "313";
    }
    if (routeNumber == 317) {
      return "607";
    }
    if (routeNumber == 318) {
      return "608";
    }
    if (routeNumber == 642) {
      return "641$label2";
    }
    if (routeNumber == 643) {
      return "641${const ["夜间", "夜間", " Night", "夜間"][language - 1]}";
    }
    if (routeNumber == 1) {
      return const [
        "雄安公交1号线",
        "雄安公交1號線",
        "Xiong'an Bus Line 1",
        "雄安バス1号線",
      ][language - 1];
    }
    if (!(((routeNumber < 2) || (routeNumber >= 7)))) {
      return "$label3${(routeNumber + 100)}";
    }
    if (routeNumber == 111) {
      return "$label4${label5}1";
    }
    if (routeNumber == 112) {
      return "$label4${label5}2";
    }
    if (routeNumber == 113) {
      return "${label3}201";
    }
    if (routeNumber == 115) {
      return "602";
    }
    return routeNumber.toString();
  }
  if (routeNumber == 10011) {
    return "10$label2";
  }
  if (routeNumber == 113) {
    return "13$label2";
  }
  if (routeNumber == 1001) {
    return "K1";
  }
  if (routeNumber == 2002) {
    return "K2";
  }
  if (routeNumber == 1) {
    return "106";
  }
  if (routeNumber == 4111) {
    return "801";
  }
  if (routeNumber == 7111) {
    return "805";
  }
  if (routeNumber == 2541) {
    return "813";
  }
  if (routeNumber == 11000) {
    return "815";
  }
  if (routeNumber == 8451) {
    return "818";
  }
  if (routeNumber == 10001) {
    return "902";
  }
  if (routeNumber == 7001) {
    return "${label}1";
  }
  if (routeNumber == 7402) {
    return "${label}2";
  }
  if (routeNumber == 7555) {
    return "${label}3";
  }
  if (routeNumber == 25000) {
    return "${label}5";
  }
  if (!(((routeNumber < 11001) || (routeNumber >= 11004)))) {
    return "${const ["阜平", "阜平", "Fuping ", "阜平"][language - 1]}${(lastThreeDigits + 100)}";
  }
  if (lastThreeDigits == 0) {
    return null;
  }
  return lastThreeDigits.toString();
}

// 1380 张家口市
String? _route1380(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 3011) {
    return "301${const ["北", "北", " North", "北"][language - 1]}";
  }
  if (routeNumber == 3012) {
    return "301${const ["南", "南", " South", "南"][language - 1]}";
  }
  if ((routeNumber < 3101) || (routeNumber >= 3104)) {
    return null;
  }
  return "K${routeNumber.remainder(10)}";
}

// 1410 承德市
String? _route1410(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 4001) {
    return "K1";
  }
  return routeNumber.toString();
}

// 1610 太原市
String? _route1610(String txLine, int language) {
  late final label = const ["支", "支", " Zhi", "支"][language - 1];
  switch (txLine.substring(0, 4)) {
    case "0012":
      return "13";
    case "0016":
      return "864";
    case "001B":
      return "1";
    case "001C":
      return "412";
    case "001E":
      return "813";
    case "0022":
      return "57";
    case "0023":
      return "39";
    case "0028":
      return "7";
    case "002A":
      return "16";
    case "002B":
      return "330";
    case "002C":
      return "17";
    case "002D":
      return "803";
    case "002F":
      return "611";
    case "0030":
      return "855";
    case "0034":
      return "822";
    case "0035":
      return "831";
    case "003A":
      return "50";
    case "003B":
      return "52";
    case "003C":
      return "809";
    case "003D":
      return "859";
    case "003E":
      return "72";
    case "0042":
      return "12$label";
    case "0043":
      return "15";
    case "0046":
      return "835";
    case "0048":
      return "80";
    case "0049":
      return "4";
    case "004A":
      return "77";
    case "004B":
      return "817";
    case "004D":
      return "838";
    case "004E":
      return "837";
    case "0052":
      return "840";
    case "0054":
      return "851";
    case "0055":
      return "21";
    case "0056":
      return "816";
    case "0057":
      return "816$label";
    case "0058":
      return "825";
    case "0059":
      return "858";
    case "005A":
      return "58";
    case "005C":
      return "606";
    case "005D":
      return "619";
    case "0060":
      return "618";
    case "0061":
      return "618$label";
    case "0062":
      return "3";
    case "0063":
      return "27";
    case "0064":
      return "65";
    case "0065":
      return "65$label";
    case "0066":
      return "76";
    case "0067":
      return "823";
    case "0068":
      return "870";
    case "0069":
      return "9";
    case "006A":
      return "11";
    case "006B":
      return "23";
    case "006D":
      return "843";
    case "006E":
      return "410";
    case "0070":
      return "814";
    case "0072":
      return "863";
    case "0073":
      return "70";
    case "0076":
      return "820";
    case "0077":
      return "820$label";
    case "0078":
      return "873";
    case "007A":
      return "55";
    case "007B":
      return "19";
    case "007C":
      return "81";
    case "007E":
      return "301";
    case "0081":
      return "318";
    case "0082":
      return "319";
    case "0083":
      return "38";
    case "0084":
      return "849";
    case "0085":
      return "850";
    case "0087":
      return "834";
    case "008A":
      return "2";
    case "008B":
      return "2$label";
    case "008C":
      return "36";
    case "008D":
      return "37";
    case "008E":
    case "008F":
      return "821$label";
    case "0090":
      return "73";
    case "0094":
      return "805";
    case "0095":
      return "610";
    case "0096":
      return "56";
    case "0097":
      return const ["安广专线", "安廣專線", "An Guang Zhuanxian", "安広専線"][language - 1];
    case "0099":
      return "10";
    case "009A":
      return "71";
    case "009C":
      return "6";
    case "009E":
      return "61";
    case "009F":
      return "875";
    case "00A0":
      return "25";
    case "00A3":
      return "877";
    case "00A5":
      return "880";
    case "00A9":
      return "51";
    case "00AA":
      return "824";
    case "00AB":
      return "861";
    case "00AC":
      return "868";
    case "00AE":
      return "103";
    case "00AF":
      return "105";
    case "00B1":
      return "602";
    case "00B2":
      return "869";
    case "00B3":
      return "876";
    case "00B4":
      return "801";
    case "00B5":
      return "808";
    case "00B7":
      return "69";
    case "00B8":
      return "832";
    case "00B9":
      return "615";
    case "00BA":
      return "807";
    case "00BB":
      return "865";
    case "00BC":
      return "827";
    case "00BD":
      return "829";
    case "00BE":
      return "830";
    case "00C3":
      return "839";
    case "00C5":
      return "857";
    case "00C6":
      return "903";
    case "00C7":
      return "903$label";
    case "00C8":
      return "501";
    case "00C9":
      return "905";
    case "00CC":
      return "835$label";
    case "00CD":
      return "K3";
    case "00CF":
      return "310";
    case "00D0":
      return "311";
    case "00D1":
      return "201";
    case "00D6":
      return "901";
    case "00D7":
      return "901$label";
    case "00D8":
      return "902";
    case "00DB":
      return "904";
    case "00DD":
      return "79";
    case "00DE":
      return "308";
    case "00DF":
      return "856";
    case "00E0":
      return "804";
    case "00E3":
      return "K2";
    case "00EA":
      return "502";
    case "00ED":
      return "303";
    case "00EE":
      return "304";
    case "00F0":
      return "306";
    case "00F3":
      return "909";
    case "00F7":
      return "606$label";
    case "00FA":
      return "836";
    case "00FB":
      return "834$label";
    case "0111":
      return "84";
    case "0115":
      return "911";
    case "0119":
      return "910";
    case "011E":
      return "S2";
    case "011F":
      return "S3";
    case "0121":
      return "Y1";
    case "0123":
      return "S4";
    case "0126":
      return "S15";
    case "0127":
      return "Y3";
    case "012B":
      return "914";
    case "012C":
      return "S10";
    case "012D":
      return "S11";
    case "012E":
      return "S14";
    case "012F":
      return "53";
    case "0130":
      return "S7";
    case "0132":
      return "912";
    case "0133":
      return "82";
    case "0134":
      return "56$label";
    case "0138":
      return "333";
    case "0139":
      return "331";
    case "013B":
      return "332";
    case "013C":
      return const [
        "天龙山景区摆渡",
        "天龍山景區擺渡",
        "Tianlongshan Shuttle Bus",
        "天竜山シャトルバス",
      ][language - 1];
    case "013D":
      return "Z003";
    case "013E":
      return "Z004";
    case "013F":
      return "Z005";
    case "0141":
      return "322$label";
    case "0148":
      return "S16";
    case "0149":
      return "916";
    case "014C":
      return "839$label";
    case "014F":
      return "917";
    case "0150":
      return "G1";
    case "0151":
      return "G2";
    case "0152":
      return "G3";
    case "0153":
      return "G4";
    case "0154":
      return "G5";
    case "0155":
      return "G7";
    case "0156":
      return "G6";
    case "015E":
      return "86";
    default:
      return null;
  }
}

// 1660 长治市
String? _route1660(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["游", "遊", "You ", "遊"][language - 1];
  late final label2 = const ["专", "專", "Zhuan ", "専"][language - 1];
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 2003) {
    return "${label}3";
  }
  if (routeNumber == 2005) {
    return const ["五福专线", "五福專線", "Wufu Bus", "五福専線"][language - 1];
  }
  if (routeNumber == 4002) {
    return "${label}2";
  }
  if (routeNumber == 5001) {
    return "${label2}2";
  }
  if (routeNumber == 9030) {
    return "${label}903";
  }
  if (routeNumber == 1001) {
    return "${label}1";
  }
  if (routeNumber == 1002) {
    return "${label2}1";
  }
  return routeNumber.toString();
}

// 1710 忻州市
String? _route1710(String txLine, int language) {
  late final hexCode = _tryParseRouteInteger("2${txLine.substring(0, 4)}", 16);
  late final lastThreeDigits = hexCode!.remainder(1000);
  if ((hexCode == null) || (lastThreeDigits == 0)) {
    return null;
  }
  if (lastThreeDigits == 888) {
    return const ["旅游公交", "旅遊公交", "Tourist Bus", "観光バス"][language - 1];
  }
  if (lastThreeDigits == 999) {
    return const ["度假区公交专线", "度假區公交專線", "Tourist Bus", "観光バス"][language - 1];
  }
  return lastThreeDigits.toString();
}

// 1750 晋中市
String? _route1750(String txLine, int language) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final label = const ["支", "支", " Zhi", "支"][language - 1];
  late final hundreds = (routeNumber ~/ 100);
  late final lastTwoDigits = routeNumber.remainder(100);
  late final label2 = const ["榆社", "榆社", "Yushe ", "楡社"][language - 1];
  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 40) {
    return const ["双休线路", "雙休線路", "Weekend Line", "週末線"][language - 1];
  }
  if (routeNumber == 1903) {
    return "903$label";
  }
  if (routeNumber == 2502) {
    return "25";
  }
  if (routeNumber == 3202) {
    return "202";
  }
  if (routeNumber == 3402) {
    return "34";
  }
  if (routeNumber == 9907) {
    return "801";
  }
  if (routeNumber == 905) {
    return "Z1";
  }
  if (routeNumber == 906) {
    return "Z2";
  }
  if (routeNumber == 8001) {
    return "8";
  }
  if (routeNumber == 8002) {
    return "8$label";
  }
  if (routeNumber == 9011) {
    return "901";
  }
  if (routeNumber == 9012) {
    return "901$label";
  }
  if (hundreds == 99) {
    return "T$lastTwoDigits";
  }
  if (hundreds == 70) {
    return "$label2$lastTwoDigits";
  }
  if (hundreds == 71) {
    return "$label2$lastTwoDigits$label";
  }
  if (routeNumber <= 1000) {
    return routeNumber.toString();
  }
  if (lastTwoDigits == 1) {
    return hundreds.toString();
  }
  if (lastTwoDigits == 2) {
    return "$hundreds$label";
  }
  return routeNumber.toString();
}

// 1770 临汾市, 4660 滨州市, 5150 信阳市, 5280 襄阳市, 5370 荆州市, 6610 广元市, 7030 遵义市
String? _route1770(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 1810 运城市
String? _route1810(String txLine) {
  late final slice0to3 = txLine.substring(0, 3);
  if ((txLine.codeUnitAt(0) == 48) && (slice0to3 != "000")) {
    return _trimRouteStart(slice0to3, 48);
  }
  return null;
}

// 1910 呼和浩特市
String? _route1910(String txLine, int language, int amountCents) {
  late final label = const ["一环", "一環", "Yihuan ", "一環"][language - 1];
  late final label2 = const ["号线", "號線", "", "号線"][language - 1];
  late final hexCode = _tryParseRouteInteger(
    String.fromCharCode(txLine.codeUnitAt(3)),
    16,
  );
  late final routeNumber = hexCode!;
  late final languageIndex = (routeNumber + -1);
  late final label3 = const ["二环", "二環", "Erhuan ", "二環"][language - 1];
  late final label4 = const ["夜间", "夜間", "Yejian ", "夜間"][language - 1];
  switch (_takeRouteStart(txLine, 4)) {
    case "2084":
      if (amountCents == -500) {
        return "113";
      }
      return "${label}1$label2";
    case "2085":
      return "${label}2$label2/114";
    case "2087":
      return "K2/116";
    case "2088":
      return "K3/117";
    case "2089":
      if (amountCents == -500) {
        return "118";
      }
      return "K4";
    case "208A":
      if (amountCents == -500) {
        return "119";
      }
      return "K5";
    case "20C1":
      return "K6/120";
    case "2101":
      return "130";
    case "2102":
      return "S1";
    case "2103":
      return "S2";
    case "2104":
      return "S3";
    case "2105":
      return "S4";
    case "2108":
      return "32";
    case "210A":
      return "S6";
    case "2181":
      return "S5";
    case "2281":
      return "S35";
    case "2282":
      return "S36";
    case "2284":
      return "S38";
    case "2285":
      return "S39";
    case "2287":
      return "S7";
    case "2289":
      return "S9";
    case "3041":
      return "S11";
    case "3042":
      return "201/S12";
    case "3043":
      return "202/S13";
    case "3044":
      return "203/S14";
    case "3046":
      return "205/S16";
    case "3047":
      return "206/S17";
    case "3049":
      return "208/S19";
    case "304A":
      if (amountCents == -500) {
        return "209";
      }
      return "S20";
    case "3082":
      return "S22";
    case "3083":
      return "S23";
    case "3084":
      return "S24";
    case "3085":
      return "S25";
    case "3086":
      return "S26";
    case "3088":
      return "S28";
    case "3089":
      return "S29";
    case "308A":
      return "S30";
    case "30C2":
      return "S43";
    case "30C4":
      return "S32";
    case "30C6":
      return "S41";
    case "30C7":
      return "S34";
    case "3141":
      return "K7";
    case "3142":
      return "K1";
    case "3143":
      return "${label3}1$label2";
    case "3144":
      return "${label3}2$label2";
    case "3145":
      return "${label4}2$label2";
    case "3146":
      return "${label4}1$label2";
    case "3147":
      return "${label4}3$label2";
    case "3148":
      return "${label4}4$label2";
    case "3149":
      return "${label4}5$label2";
    case "314A":
      return "${label4}6$label2";
    case "3181":
      return "${label4}7$label2";
    case "3182":
      return "${label4}8$label2";
    default:
      if ((hexCode == null) || ((routeNumber < 1) || (routeNumber >= 11))) {
        return null;
      }
      switch (_takeRouteStart(txLine, 3)) {
        case "000":
          return languageIndex.toString();
        case "008":
          return "1$languageIndex";
        case "00C":
          return "2$languageIndex";
        case "010":
          return "3$languageIndex";
        case "014":
          return "4$languageIndex";
        case "018":
          return "5$languageIndex";
        case "01C":
          return "6$languageIndex";
        case "020":
          return "7$languageIndex";
        case "024":
          return "8$languageIndex";
        case "028":
          return "9$languageIndex";
        case "204":
          return "10$languageIndex";
        case "208":
          return "11$languageIndex";
        case "20C":
          return "12$languageIndex";
        case "304":
          return "20$languageIndex";
        case "404":
          return "30$languageIndex";
        default:
          return null;
      }
  }
}

// 2011 二连浩特市
String? _route2011(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) ||
      !(((routeNumber != 0) &&
          !(((routeNumber < 1101) || (routeNumber >= 1110)))))) {
    return null;
  }
  return (routeNumber.remainder(10)).toString();
}

// 2030 乌兰察布市, 5220 黄石市, 5410 恩施州
String? _route2030(String txLine) {
  late final decimalFirstByte = _tryParseRouteInteger(
    txLine.substring(0, 2),
    10,
  );
  late final routeNumber = decimalFirstByte!;
  if ((decimalFirstByte == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 2210 沈阳市
String? _route2210(String txLine, int language) {
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber = decimalMiddleFour!;
  late final label = const ["支", "支", " Zhi", "支"][language - 1];
  if ((decimalMiddleFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (!(((routeNumber != 1) && (routeNumber != 2)))) {
    return const ["环路", "環路", "Huanlu", "環路"][language - 1];
  }
  if (routeNumber == 3) {
    return const ["铁西新区一线", "鐵西新區一線", "Tiexi Xinqu 1", "鉄西新区一線"][language - 1];
  }
  if (routeNumber == 4) {
    return const ["铁西新区二线", "鐵西新區二線", "Tiexi Xinqu 2", "鉄西新区二線"][language - 1];
  }
  if (routeNumber == 7) {
    return const ["观光巴士1号线", "觀光巴士1號線", "Tourist Bus 1", "観光バス1号線"][language -
        1];
  }
  if (routeNumber == 8) {
    return const ["浑南新区一线", "渾南新區一線", "Hunnan Xinqu 1", "渾南新区一線"][language - 1];
  }
  if (routeNumber == 9) {
    return const [
      "预备役号专线",
      "預備役號專線",
      "Yubeiyihao Zhuanxian",
      "予備役号専線",
    ][language - 1];
  }
  if (routeNumber == 10) {
    return const [
      "浑河雷锋号南线",
      "渾河雷鋒號南線",
      "Hunhe Leifenghao South",
      "渾河雷鋒号南線",
    ][language - 1];
  }
  if (routeNumber == 1155) {
    return "155$label";
  }
  if (!(((routeNumber < 1100) || (routeNumber >= 1200)))) {
    return "V${routeNumber.remainder(1000)}";
  }
  if (routeNumber == 1800) {
    return "800";
  }
  if (routeNumber == 3128) {
    return "128$label";
  }
  if (routeNumber == 4306) {
    return "306";
  }
  return routeNumber.toString();
}

// 2220 大连市
String? _route2220(String txLine, int language) {
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final hexFirstFour = _parseRouteInteger(firstFour, 16);
  late final label = const ["昌赫", "昌赫", "Changhe ", "昌赫"][language - 1];
  if ((txLine.codeUnitAt(0) != 48) && (decimalFirstFour != null)) {
    if (routeNumber == 1004) {
      return "1108";
    }
    if (routeNumber == 1010) {
      return "1102";
    }
    if (routeNumber == 1015) {
      return "2002";
    }
    if (routeNumber == 1017) {
      return "1301";
    }
    if (routeNumber == 1021) {
      return "2003";
    }
    if (routeNumber == 1023) {
      return "1012";
    }
    if (routeNumber == 1025) {
      return "1025";
    }
    if (routeNumber == 1033) {
      return "2002";
    }
    if (routeNumber == 1034) {
      return "2007";
    }
    if (routeNumber == 1035) {
      return "2002K";
    }
    if (routeNumber == 1101) {
      return "1101";
    }
    if (routeNumber == 1107) {
      return "1107";
    }
    if (routeNumber == 1109) {
      return "1109";
    }
    if (routeNumber == 1112) {
      return "1112";
    }
    if (routeNumber == 1116) {
      return "1116";
    }
    if (routeNumber == 1203) {
      return "1203";
    }
    if ((routeNumber == 1002) ||
        ((routeNumber == 2235) ||
            ((routeNumber == 2238) ||
                ((routeNumber == 2239) || (routeNumber == 2241))))) {
      return "2001";
    }
    if (routeNumber == 2002) {
      return "${const ["开发区", "開發區", "Kaifaqu ", "開発区"][language - 1]}2";
    }
    if (!(((routeNumber < 2901) || (routeNumber >= 2903)))) {
      return const ["开发区公交", "開發區公交", "Kaifaqu Bus", "開発区バス"][language - 1];
    }
    if (routeNumber == 3103) {
      return "${const ["金州", "金州", "Jinzhou ", "金州"][language - 1]}103";
    }
    if (routeNumber == 3113) {
      return "${label}801";
    }
    if (routeNumber == 3114) {
      return "${label}805";
    }
    if (routeNumber == 3115) {
      return "${label}803";
    }
    if (routeNumber == 3116) {
      return const ["金石滩公交", "金石灘公交", "Jinshitan Bus", "金石灘バス"][language - 1];
    }
    if (routeNumber == 3117) {
      return "${label}802";
    }
    if (routeNumber == 3118) {
      return "${label}806";
    }
    if (routeNumber == 3119) {
      return "${label}807";
    }
    if (routeNumber == 3121) {
      return "${label}809";
    }
    if (routeNumber == 3122) {
      return "2004";
    }
    if (routeNumber == 3128) {
      return "2001";
    }
    if (routeNumber == 3811) {
      return "${label}811";
    }
    if ((routeNumber < 5001) || (routeNumber >= 5007)) {
      return routeNumber.toString();
    }
    return const ["旅顺公交", "旅順公交", "Lushun Bus", "旅順バス"][language - 1];
  }
  if (hexFirstFour == 1004) {
    return "1108";
  }
  if (hexFirstFour == 1010) {
    return "1102";
  }
  if (hexFirstFour == 1015) {
    return "2002";
  }
  if (hexFirstFour == 1017) {
    return "1301";
  }
  if (hexFirstFour == 1021) {
    return "2003";
  }
  if (hexFirstFour == 1023) {
    return "1012";
  }
  if (hexFirstFour == 1025) {
    return "1025";
  }
  if (hexFirstFour == 1033) {
    return "2002";
  }
  if (hexFirstFour == 1034) {
    return "2007";
  }
  if (hexFirstFour == 1035) {
    return "2002K";
  }
  if (hexFirstFour == 1101) {
    return "1101";
  }
  if (hexFirstFour == 1107) {
    return "1107";
  }
  if (hexFirstFour == 1109) {
    return "1109";
  }
  if (hexFirstFour == 1112) {
    return "1112";
  }
  if (hexFirstFour == 1116) {
    return "1116";
  }
  if (hexFirstFour == 1203) {
    return "1203";
  }
  if ((hexFirstFour == 1002) ||
      ((hexFirstFour == 2235) ||
          ((hexFirstFour == 2238) ||
              ((hexFirstFour == 2239) || (hexFirstFour == 2241))))) {
    return "2001";
  }
  if (hexFirstFour == 2002) {
    return "${const ["开发区", "開發區", "Kaifaqu ", "開発区"][language - 1]}2";
  }
  if (!(((hexFirstFour < 2901) || (hexFirstFour >= 2903)))) {
    return const ["开发区公交", "開發區公交", "Kaifaqu Bus", "開発区バス"][language - 1];
  }
  if (hexFirstFour == 3103) {
    return "${const ["金州", "金州", "Jinzhou ", "金州"][language - 1]}103";
  }
  if (hexFirstFour == 3113) {
    return "${label}801";
  }
  if (hexFirstFour == 3114) {
    return "${label}805";
  }
  if (hexFirstFour == 3115) {
    return "${label}803";
  }
  if (hexFirstFour == 3116) {
    return const ["金石滩公交", "金石灘公交", "Jinshitan Bus", "金石灘バス"][language - 1];
  }
  if (hexFirstFour == 3117) {
    return "${label}802";
  }
  if (hexFirstFour == 3118) {
    return "${label}806";
  }
  if (hexFirstFour == 3119) {
    return "${label}807";
  }
  if (hexFirstFour == 3121) {
    return "${label}809";
  }
  if (hexFirstFour == 3122) {
    return "2004";
  }
  if (hexFirstFour == 3128) {
    return "2001";
  }
  if (hexFirstFour == 3811) {
    return "${label}811";
  }
  if ((hexFirstFour < 5001) || (hexFirstFour >= 5007)) {
    return hexFirstFour.toString();
  }
  return const ["旅顺公交", "旅順公交", "Lushun Bus", "旅順バス"][language - 1];
}

// 2280 营口市
String? _route2280(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final decimalFirstByte = _tryParseRouteInteger(
    txLine.substring(0, 2),
    10,
  );
  late final routeNumber2 = decimalFirstByte!;
  if (txLine.substring(4, 8) == "0000") {
    if ((decimalFirstByte == null) || (routeNumber2 == 0)) {
      return null;
    }
    return routeNumber2.toString();
  }
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 2330 铁岭市
String? _route2330(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (!(((routeNumber < 1) || (routeNumber >= 6)))) {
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
  late final firstFour = txLine.substring(0, 4);
  late final hexFirstFour = _tryParseRouteInteger(firstFour, 16);
  late final routeNumber = hexFirstFour!;
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber2 = decimalFirstFour!;
  if (secondaryAreaCode == 2420) {
    if ((hexFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    return (routeNumber.remainder(1000)).toString();
  }
  if ((decimalFirstFour == null) || (routeNumber2 == 0)) {
    return null;
  }
  return routeNumber2.toString();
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
String? _route2430(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final lastThreeDigits = routeNumber.remainder(1000);
  if ((hexFirstFour == null) || (lastThreeDigits == 0)) {
    return null;
  }
  if (routeNumber == 10129) {
    return "129/202";
  }
  if (routeNumber == 30105) {
    return "105/109";
  }
  if (routeNumber == 60103) {
    return "102/103";
  }
  return lastThreeDigits.toString();
}

// 2640 齐齐哈尔市
String? _route2640(String txLine, DateTime date) {
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final hexFirstFour = _tryParseRouteInteger(firstFour, 16);
  late final routeNumber2 = hexFirstFour!;
  late final decimalSecondAndThirdBytes = _tryParseRouteInteger(
    txLine.substring(2, 6),
    10,
  );
  late final routeNumber3 = decimalSecondAndThirdBytes!;
  late final middleFour = txLine.substring(4, 8);
  if (middleFour == "0000") {
    if (date.millisecondsSinceEpoch < 1640995200000) {
      if ((decimalFirstFour == null) || (routeNumber == 0)) {
        return null;
      }
      return routeNumber.toString();
    }
    if ((hexFirstFour == null) || (routeNumber2 == 0)) {
      return null;
    }
    return routeNumber2.toString();
  }
  if (middleFour == "0001") {
    if ((hexFirstFour == null) || (routeNumber2 == 0)) {
      return null;
    }
    return routeNumber2.toString();
  }
  if ((decimalSecondAndThirdBytes == null) || (routeNumber3 == 0)) {
    return null;
  }
  return routeNumber3.toString();
}

// 2690 大庆市
String? _route2690(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["快", "快", "Kuai ", "快"][language - 1];
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 701) {
    return "${label}1";
  }
  if (routeNumber == 706) {
    return "${label}6";
  }
  if (routeNumber == 77) {
    return "${label}7";
  }
  if (routeNumber == 94) {
    return const [
      "机场巴士1号专线",
      "機場巴士1號專線",
      "Airport Bus 1 Zhuanxian",
      "空港バス1号専線",
    ][language - 1];
  }
  if (routeNumber == 98) {
    return "${label}8";
  }
  if (routeNumber == 99) {
    return "${label}9";
  }
  if ((routeNumber < 901) || (routeNumber >= 910)) {
    return routeNumber.toString();
  }
  return "${const ["环", "環", "Huan ", "環"][language - 1]}${routeNumber.remainder(10)}";
}

// 2900 上海市
String? _route2900(
  String txLine,
  int language,
  DateTime date,
  String? Function(int, int) shanghaiRouteName,
) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final mappedName = shanghaiRouteName(routeNumber, language);
  late final routeName = mappedName!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 1) {
    return "01";
  }
  if (routeNumber == 835) {
    if (date.millisecondsSinceEpoch < 1572033600000) {
      return "835";
    }
    return "71 T2";
  }
  if (routeNumber == 3719) {
    if (date.millisecondsSinceEpoch >= 1565380800000) {
      return const ["浦东73", "浦東73", "Pudong 73", "浦東73"][language - 1];
    }
    if (mappedName == null) {
      return null;
    }
    return routeName;
  }
  if ((routeNumber < 1) || (routeNumber >= 2000)) {
    if (mappedName == null) {
      return null;
    }
    return routeName;
  }
  if (mappedName == null) {
    return routeNumber.toString();
  }
  return routeName;
}

// 3010 南京市
String? _route3010(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["仪征", "儀徵", "Yizheng ", "儀徵"][language - 1];
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final label2 = const ["溧水", "溧水", "Lishui ", "溧水"][language - 1];
  late final label3 = const ["句容", "句容", "Jurong ", "句容"][language - 1];
  late final label4 = const ["拥军", "擁軍", "Yongjun ", "擁軍"][language - 1];
  late final label5 = const ["线", "線", "", "線"][language - 1];
  late final label6 = const ["区间", "區間", " Qujian", "区間"][language - 1];
  late final lastFour = txLine.substring(8, 12);
  late final label7 = const ["镇江", "鎮江", "Zhenjiang ", "鎮江"][language - 1];
  String? matchGroup1() {
    if (routeNumber == 315) {
      return "$label${const ["青东线", "青東線", "Qing Dong Xian", "青東線"][language - 1]}";
    }
    if ((routeNumber < 1) || (routeNumber >= 1000)) {
      return null;
    }
    return "$label$routeNumber";
  }

  String? matchGroup2() {
    if (routeNumber == 9901) {
      return "D1";
    }
    if (routeNumber == 9905) {
      return "K1";
    }
    if (routeNumber == 9906) {
      return "K2";
    }
    if (routeNumber == 9907) {
      return "D9";
    }
    if (routeNumber == 9908) {
      return "D12";
    }
    if (routeNumber == 9910) {
      return "D16";
    }
    if (routeNumber == 9911) {
      return "D5";
    }
    if (routeNumber == 9912) {
      return "D19";
    }
    if (!(((routeNumber < 6001) || (routeNumber >= 7000)))) {
      return "Y$lastThreeDigits";
    }
    if (!(((routeNumber < 7001) || (routeNumber >= 7003)))) {
      return "K$lastThreeDigits";
    }
    if (!(((routeNumber < 7003) || (routeNumber >= 8000)))) {
      return "G$lastThreeDigits";
    }
    if (!(((routeNumber < 8001) || (routeNumber >= 9000)))) {
      return "D$lastThreeDigits";
    }
    if (routeNumber < 5001) {
      if ((routeNumber < 9001) || (routeNumber >= 10000)) {
        return matchGroup1();
      }
      return lastThreeDigits.toString();
    }
    if ((routeNumber >= 6000) &&
        ((routeNumber < 9001) || (routeNumber >= 10000))) {
      return matchGroup1();
    }
    return lastThreeDigits.toString();
  }

  String? matchGroup3() {
    if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
      return "$label3$routeNumber";
    }
    if ((routeNumber < 9001) || (routeNumber >= 10000)) {
      return null;
    }
    return "$label3$lastThreeDigits";
  }

  if (decimalFirstFour == null) {
    return null;
  }
  if (routeNumber == 1489) {
    return const [
      "南京环城游观光巴士",
      "南京環城遊觀光巴士",
      "Nanjing City Sightseeing Bus",
      "南京環城遊観光バス",
    ][language - 1];
  }
  switch (_javaRouteHash(lastFour)) {
    case 1477633:
      if (lastFour == "0001") {
        return matchGroup2();
      }
      return null;
    case 1477637:
      if (lastFour != "0005") {
        return null;
      }
      if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
        return routeNumber.toString();
      }
      if (!(((routeNumber < 7001) || (routeNumber >= 8000)))) {
        return "G$lastThreeDigits";
      }
      if (!(((routeNumber < 8001) || (routeNumber >= 9000)))) {
        return "D$lastThreeDigits";
      }
      if (routeNumber < 5001) {
        if ((routeNumber < 9001) || (routeNumber >= 10000)) {
          return null;
        }
        return lastThreeDigits.toString();
      }
      if ((routeNumber >= 6000) &&
          ((routeNumber < 9001) || (routeNumber >= 10000))) {
        return null;
      }
      return lastThreeDigits.toString();
    case 1477638:
      if (lastFour == "0006") {
        return matchGroup2();
      }
      return null;
    case 1477639:
      if (lastFour != "0007") {
        return null;
      }
      if (!(((routeNumber < 6001) || (routeNumber >= 6010)))) {
        return "$label2${const ["游", "遊", "You ", "遊"][language - 1]}${routeNumber.remainder(10)}";
      }
      if (routeNumber == 9016) {
        return "$label2${const ["恒大线", "恆大線", " Hengda Line", "恒大線"][language - 1]}";
      }
      if (routeNumber == 9902) {
        return "${label2}17";
      }
      if (!(((routeNumber < 9001) || (routeNumber >= 9900)))) {
        return "$label2$lastThreeDigits";
      }
      if ((routeNumber < 9900) || (routeNumber >= 10000)) {
        return null;
      }
      return "$label2${const ["镇村公交", "鎮村公交", "Suburban Bus", "鎮村バス"][language - 1]}";
    case 1477663:
      if (lastFour != "0010") {
        return null;
      }
      if (routeNumber == 6732) {
        return const [
          "句容西站–句容客运中心",
          "句容西站–句容客運中心",
          "Jurong West Station–Bus Center",
          "句容西駅–句容バスセンター",
        ][language - 1];
      }
      if (routeNumber == 9730) {
        return "$label3$label4$label5";
      }
      if (routeNumber == 9731) {
        return "$label3${label4}2$label5";
      }
      if (routeNumber < 701) {
        if ((routeNumber < 9701) || (routeNumber >= 9721)) {
          return matchGroup3();
        }
        return "$label3${routeNumber.remainder(100)}";
      }
      if ((routeNumber >= 721) &&
          ((routeNumber < 9701) || (routeNumber >= 9721))) {
        return matchGroup3();
      }
      return "$label3${routeNumber.remainder(100)}";
    case 1477664:
      if (lastFour != "0011") {
        return null;
      }
      if (routeNumber == 6038) {
        return "510";
      }
      if (routeNumber == 9508) {
        return "512$label6";
      }
      if (routeNumber == 9692) {
        return "612$label6";
      }
      if (!(((routeNumber < 6001) || (routeNumber >= 7000)))) {
        return "Y$lastThreeDigits";
      }
      if (!(((routeNumber < 7001) || (routeNumber >= 8000)))) {
        return "G$lastThreeDigits";
      }
      if (!(((routeNumber < 8001) || (routeNumber >= 9000)))) {
        return "D$lastThreeDigits";
      }
      if ((routeNumber < 9001) || (routeNumber >= 10000)) {
        return null;
      }
      return lastThreeDigits.toString();
    case 1477665:
      if (lastFour == "0012") {
        return matchGroup2();
      }
      return null;
    case 1477666:
      if (lastFour == "0013") {
        return const ["高淳公交", "高淳公交", "Gaochun Bus", "高淳バス"][language - 1];
      }
      return null;
    case 1477671:
      if (lastFour != "0018") {
        return null;
      }
      if (routeNumber == 9606) {
        return "${label7}606${const ["延伸线", "延伸線", " Extension", "延伸線"][language - 1]}";
      }
      if (routeNumber == 9607) {
        return "${label7}605${const ["营防线", "營防線", " Yingfang Line", "営防線"][language - 1]}";
      }
      if ((routeNumber < 9001) || (routeNumber >= 10000)) {
        return null;
      }
      return "$label7$lastThreeDigits";
    case 1477672:
      if (lastFour != "0019") {
        return null;
      }
      if (routeNumber == 9100) {
        return "$label3${const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1]}";
      }
      if (routeNumber < 1) {
        if ((routeNumber < 9001) || (routeNumber >= 10000)) {
          return "$label3${const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1]}";
        }
        return "$label3$lastThreeDigits";
      }
      if ((routeNumber >= 1000) &&
          ((routeNumber < 9001) || (routeNumber >= 10000))) {
        return "$label3${const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1]}";
      }
      return "$label3$lastThreeDigits";
    case 1477695:
      if (lastFour == "0021") {
        return matchGroup2();
      }
      return null;
    case 1477696:
      if (lastFour == "0022") {
        return matchGroup2();
      }
      return null;
    case 1477697:
      if (lastFour == "0023") {
        return matchGroup2();
      }
      return null;
    case 1477698:
      if (lastFour == "0024") {
        return matchGroup2();
      }
      return null;
    case 1477919:
      if ((lastFour == "0098") &&
          ((routeNumber == 5001) || (routeNumber == 9001))) {
        return const [
          "中山陵旅游专线",
          "中山陵旅遊專線",
          "Sun Yat-sen Mausoleum Tourist Line",
          "中山陵観光専線",
        ][language - 1];
      }
      return null;
    default:
      return null;
  }
}

// 3020 无锡市
String? _route3020(String txLine, int language) {
  late final label = const ["宜兴", "宜興", "Yixing ", "宜興"][language - 1];
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  String? matchGroup1() {
    if (!(((routeNumber < 200) || (routeNumber >= 1000)))) {
      return "$label$routeNumber";
    }
    if (routeNumber == 2661) {
      return "${label}266${const ["溧阳高铁站", "溧陽高鐵站", " Liyang CRH", "溧陽高鉄駅"][language - 1]}";
    }
    if ((routeNumber < 2001) || (routeNumber >= 3000)) {
      return null;
    }
    return "$label${(routeNumber ~/ 10)}-${routeNumber.remainder(10)}";
  }

  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber < 2) {
    if ((routeNumber < 8001) || (routeNumber >= 8100)) {
      return matchGroup1();
    }
    return "${const ["江阴", "江陰", "Jiangyin ", "江陰"][language - 1]}${routeNumber.remainder(1000)}";
  }
  if ((routeNumber >= 100) && ((routeNumber < 8001) || (routeNumber >= 8100))) {
    return matchGroup1();
  }
  return "${const ["江阴", "江陰", "Jiangyin ", "江陰"][language - 1]}${routeNumber.remainder(1000)}";
}

// 3030 徐州市
String? _route3030(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final decimalSlice1to4 = _tryParseRouteInteger(
    txLine.substring(1, 4),
    10,
  );
  late final routeNumber2 = decimalSlice1to4!;
  late final lastTwoDigits = routeNumber.remainder(100);
  late final label = const ["附", "附", " Fu", "附"][language - 1];
  late final lastFour = txLine.substring(8, 12);
  late final groupHash = _javaRouteHash(lastFour);
  String? matchGroup1() {
    if (routeNumber == 1003) {
      return "3$label";
    }
    if (!(((routeNumber < 401) || (routeNumber >= 404)))) {
      return "${const ["游", "遊", "You ", "遊"][language - 1]}${routeNumber.remainder(10)}";
    }
    if (!(((routeNumber < 404) || (routeNumber >= 500)))) {
      return "$lastTwoDigits$label";
    }
    if (!(((routeNumber < 501) || (routeNumber >= 600)))) {
      return "$lastTwoDigits${const ["支", "支", " Zhi", "支"][language - 1]}";
    }
    if (!(((routeNumber < 711) || (routeNumber >= 800)))) {
      return "$lastTwoDigits${const ["快", "快", " Kuai", "快"][language - 1]}";
    }
    if ((routeNumber < 1) || (routeNumber >= 1000)) {
      return null;
    }
    return routeNumber.toString();
  }

  if (groupHash == 1477818) {
    if ((lastFour == "0060") &&
        !(((decimalSlice1to4 == null) || (routeNumber2 == 0)))) {
      return "${const ["沛县", "沛縣", "Peixian ", "沛県"][language - 1]}$routeNumber2";
    }
    return null;
  }
  if (groupHash == 1478593) {
    if ((lastFour == "0100") &&
        !(((decimalFirstFour == null) || (routeNumber == 0)))) {
      return "${const ["邳州", "邳州", "Pizhou ", "邳州"][language - 1]}$routeNumber";
    }
    return null;
  }
  switch (groupHash) {
    case 1477633:
      if ((lastFour == "0001") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477634:
      if ((lastFour == "0002") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477635:
      if ((lastFour == "0003") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477636:
      if ((lastFour == "0004") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477637:
      if ((lastFour == "0005") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477638:
      if ((lastFour == "0006") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477639:
      if ((lastFour == "0007") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477640:
      if ((lastFour == "0008") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    case 1477641:
      if ((lastFour == "0009") && (decimalFirstFour != null)) {
        return matchGroup1();
      }
      return null;
    default:
      return null;
  }
}

// 3040 常州市
String? _route3040(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (!(((routeNumber < 81) || (routeNumber >= 83)))) {
    return "B${routeNumber.remainder(10)}";
  }
  if (!(((routeNumber < 810) || (routeNumber >= 830)))) {
    return "B${routeNumber.remainder(100)}";
  }
  if (routeNumber == 101) {
    return "H1";
  }
  if (routeNumber == 102) {
    return "H2";
  }
  if (routeNumber == 103) {
    return "Y1";
  }
  if (routeNumber == 104) {
    return "Y2";
  }
  if (routeNumber == 105) {
    return "H3";
  }
  if (routeNumber == 106) {
    return "H4";
  }
  if (routeNumber == 113) {
    return "K3";
  }
  if (routeNumber == 451) {
    return "K1";
  }
  if (routeNumber == 403) {
    return "T100";
  }
  if (routeNumber == 405) {
    return "K5";
  }
  if (routeNumber == 999) {
    return "J201";
  }
  if (routeNumber == 998) {
    return "J202";
  }
  if (routeNumber == 997) {
    return "J203";
  }
  if (routeNumber == 996) {
    return "J204";
  }
  if (routeNumber == 995) {
    return "J205";
  }
  if (routeNumber == 9001) {
    return const ["常金巴士", "常金巴士", "Chang Jin Bus", "常金バス"][language - 1];
  }
  return routeNumber.toString();
}

// 3050 苏州市
String? _route3050(int areaCode, String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber2 = decimalMiddleFour!;
  late final decimalSecondAndThirdBytes = _tryParseRouteInteger(
    txLine.substring(2, 6),
    10,
  );
  late final routeNumber3 = decimalSecondAndThirdBytes!;
  late final label = const ["夜", "夜", "Ye ", "夜"][language - 1];
  late final firstByte = txLine.substring(0, 2);
  late final label2 = const ["游", "遊", "You ", "遊"][language - 1];
  late final label3 = const ["通学", "通學", "Tongxue ", "通学"][language - 1];
  late final label4 = const [
    "湖滨市集",
    "湖濱市集",
    "Hubin Shiji ",
    "湖畔マーケット",
  ][language - 1];
  late final label5 = const ["号线", "號線", "", "号線"][language - 1];
  late final label6 = const ["购物", "購物", "Gouwu ", "買物"][language - 1];
  late final lastDigit = routeNumber3.remainder(10);
  late final label7 = const ["假日", "假日", "Jiari ", "休日"][language - 1];
  late final label8 = const ["快", "快", "Kuai ", "快"][language - 1];
  late final label9 = const ["高峰", "高峰", "Gaofeng ", "高峰"][language - 1];
  late final label10 = const ["示范区", "示範區", "Shifanqu ", "示範区"][language - 1];
  late final label11 = const ["夜专", "夜專", "Ye Zhuan ", "夜専"][language - 1];
  late final slice0to0 = txLine.substring(0, 0);
  late final lastDigit2 = routeNumber.remainder(10);
  late final groupHash = _javaRouteHash(firstByte);
  late final groupHash2 = _javaRouteHash(slice0to0);
  if (!(((areaCode == 3052) || (txLine.substring(0, 3) != "004")))) {
    if ((decimalMiddleFour == null) || (routeNumber2 == 0)) {
      return null;
    }
    if (routeNumber2 == 7307) {
      return "7307/${label10}4";
    }
    if (routeNumber2 == 7618) {
      return "7618/${label10}2";
    }
    if (routeNumber2 == 7619) {
      return "7619/${label10}5";
    }
    switch (routeNumber2) {
      case 6011:
        return const [
          "730/吴江临沪专线",
          "730/吳江臨滬專線",
          "730/Wujiang Linhu Line",
          "730/呉江臨滬専線",
        ][language - 1];
      case 6012:
        return const [
          "729/吴江黎里专线",
          "729/吳江黎里專線",
          "729/Wujiang Lili Line",
          "729/呉江黎里専線",
        ][language - 1];
      case 6013:
        return const [
          "728/吴江盛泽专线",
          "728/吳江盛澤專線",
          "728/Wujiang Shengze Line",
          "728/呉江盛沢専線",
        ][language - 1];
      default:
        switch (routeNumber2) {
          case 6015:
            return const [
              "779/吴江桃源专线",
              "779/吳江桃源專線",
              "779/Wujiang Taoyuan Line",
              "779/呉江桃源専線",
            ][language - 1];
          case 6016:
            return const [
              "778/吴江震泽专线",
              "778/吳江震澤專線",
              "778/Wujiang Zhenze Line",
              "778/呉江震沢専線",
            ][language - 1];
          case 6017:
            return const [
              "780/吴江七都专线",
              "780/吳江七都專線",
              "780/Wujiang Qidu Line",
              "780/呉江七都専線",
            ][language - 1];
          default:
            return routeNumber2.toString();
        }
    }
  }
  if (txLine.substring(0, 6) == "0024C9") {
    return const [
      "半岛旅游线",
      "半島旅遊線",
      "Peninsula Tourist Line",
      "半島観光線",
    ][language - 1];
  }
  if (areaCode == 3052) {
    if ((decimalFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    if (routeNumber == 6802) {
      return "2";
    }
    if (routeNumber == 9002) {
      return "9002/${label11}2";
    }
    if (!(((routeNumber < 9801) || (routeNumber >= 9810)))) {
      return "$label11${routeNumber.remainder(100)}";
    }
    if (groupHash2 == 1544) {
      if (slice0to0 == "08") {
        return "$label$routeNumber";
      }
      return routeNumber.toString();
    }
    switch (groupHash2) {
      case 1536:
        return routeNumber.toString();
      case 1537:
        if (slice0to0 != "01") {
          return routeNumber.toString();
        }
        if (!(((routeNumber < 1001) || (routeNumber >= 1010)))) {
          return "$label7$lastDigit2";
        }
        if (routeNumber == 2001) {
          return "$label6$lastDigit2";
        }
        if (!(((routeNumber < 2006) || (routeNumber >= 2010)))) {
          return "$label4${(routeNumber - 2005)}$label5";
        }
        if (routeNumber == 3003) {
          return const [
            "穹窿山光福专线",
            "穹窿山光福專線",
            "Qionglongshan Guangfu Line",
            "穹窿山光福専線",
          ][language - 1];
        }
        if (routeNumber == 5301) {
          return "${label3}4";
        }
        if (routeNumber == 5401) {
          return "${label3}15";
        }
        if (routeNumber == 5402) {
          return "${label3}16";
        }
        if (routeNumber == 5403) {
          return "${label3}17";
        }
        if (routeNumber == 5501) {
          return "${label3}1";
        }
        if (routeNumber == 5502) {
          return "${label3}18";
        }
        if (routeNumber == 6501) {
          return const ["苏锡公交1号", "蘇錫公交1號", "Su Xi Bus 1", "蘇錫バス1号"][language -
              1];
        }
        return "$label2$routeNumber";
      case 1538:
        if (slice0to0 == "02") {
          return "$label8$routeNumber";
        }
        return routeNumber.toString();
      case 1539:
        if (slice0to0 == "03") {
          return "$label9${_dropRouteStart(routeNumber.toString(), 1)}";
        }
        return routeNumber.toString();
      default:
        switch (slice0to0) {
          case "0A":
          case "0B":
          case "0C":
            if (routeNumber == 7307) {
              return "7307/${label10}4";
            }
            if (routeNumber == 7618) {
              return "7618/${label10}2";
            }
            if (routeNumber == 7619) {
              return "7619/${label10}5";
            }
            switch (routeNumber) {
              case 728:
                return const [
                  "728/吴江盛泽专线",
                  "728/吳江盛澤專線",
                  "728/Wujiang Shengze Line",
                  "728/呉江盛沢専線",
                ][language - 1];
              case 729:
                return const [
                  "729/吴江黎里专线",
                  "729/吳江黎里專線",
                  "729/Wujiang Lili Line",
                  "729/呉江黎里専線",
                ][language - 1];
              case 730:
                return const [
                  "730/吴江临沪专线",
                  "730/吳江臨滬專線",
                  "730/Wujiang Linhu Line",
                  "730/呉江臨滬専線",
                ][language - 1];
              default:
                switch (routeNumber) {
                  case 778:
                    return const [
                      "778/吴江震泽专线",
                      "778/吳江震澤專線",
                      "778/Wujiang Zhenze Line",
                      "778/呉江震沢専線",
                    ][language - 1];
                  case 779:
                    return const [
                      "779/吴江桃源专线",
                      "779/吳江桃源專線",
                      "779/Wujiang Taoyuan Line",
                      "779/呉江桃源専線",
                    ][language - 1];
                  case 780:
                    return const [
                      "780/吴江七都专线",
                      "780/吳江七都專線",
                      "780/Wujiang Qidu Line",
                      "780/呉江七都専線",
                    ][language - 1];
                  default:
                    return routeNumber.toString();
                }
            }
          default:
            return routeNumber.toString();
        }
    }
  }
  if ((decimalSecondAndThirdBytes == null) || (routeNumber3 == 0)) {
    return null;
  }
  if (routeNumber3 == 6802) {
    return "2";
  }
  if (routeNumber3 == 9002) {
    return "9002/${label11}2";
  }
  if (!(((routeNumber3 < 9801) || (routeNumber3 >= 9810)))) {
    return "$label11${routeNumber3.remainder(100)}";
  }
  if (groupHash == 1544) {
    if (firstByte == "08") {
      return "$label$routeNumber3";
    }
    return routeNumber3.toString();
  }
  switch (groupHash) {
    case 1536:
      return routeNumber3.toString();
    case 1537:
      if (firstByte != "01") {
        return routeNumber3.toString();
      }
      if (!(((routeNumber3 < 1001) || (routeNumber3 >= 1010)))) {
        return "$label7$lastDigit";
      }
      if (routeNumber3 == 2001) {
        return "$label6$lastDigit";
      }
      if (!(((routeNumber3 < 2006) || (routeNumber3 >= 2010)))) {
        return "$label4${(routeNumber3 - 2005)}$label5";
      }
      if (routeNumber3 == 3003) {
        return const [
          "穹窿山光福专线",
          "穹窿山光福專線",
          "Qionglongshan Guangfu Line",
          "穹窿山光福専線",
        ][language - 1];
      }
      if (routeNumber3 == 5301) {
        return "${label3}4";
      }
      if (routeNumber3 == 5401) {
        return "${label3}15";
      }
      if (routeNumber3 == 5402) {
        return "${label3}16";
      }
      if (routeNumber3 == 5403) {
        return "${label3}17";
      }
      if (routeNumber3 == 5501) {
        return "${label3}1";
      }
      if (routeNumber3 == 5502) {
        return "${label3}18";
      }
      if (routeNumber3 == 6501) {
        return const ["苏锡公交1号", "蘇錫公交1號", "Su Xi Bus 1", "蘇錫バス1号"][language -
            1];
      }
      return "$label2$routeNumber3";
    case 1538:
      if (firstByte == "02") {
        return "$label8$routeNumber3";
      }
      return routeNumber3.toString();
    case 1539:
      if (firstByte == "03") {
        return "$label9${_dropRouteStart(routeNumber3.toString(), 1)}";
      }
      return routeNumber3.toString();
    default:
      switch (firstByte) {
        case "0A":
        case "0B":
        case "0C":
          if (routeNumber3 == 7307) {
            return "7307/${label10}4";
          }
          if (routeNumber3 == 7618) {
            return "7618/${label10}2";
          }
          if (routeNumber3 == 7619) {
            return "7619/${label10}5";
          }
          switch (routeNumber3) {
            case 728:
              return const [
                "728/吴江盛泽专线",
                "728/吳江盛澤專線",
                "728/Wujiang Shengze Line",
                "728/呉江盛沢専線",
              ][language - 1];
            case 729:
              return const [
                "729/吴江黎里专线",
                "729/吳江黎里專線",
                "729/Wujiang Lili Line",
                "729/呉江黎里専線",
              ][language - 1];
            case 730:
              return const [
                "730/吴江临沪专线",
                "730/吳江臨滬專線",
                "730/Wujiang Linhu Line",
                "730/呉江臨滬専線",
              ][language - 1];
            default:
              switch (routeNumber3) {
                case 778:
                  return const [
                    "778/吴江震泽专线",
                    "778/吳江震澤專線",
                    "778/Wujiang Zhenze Line",
                    "778/呉江震沢専線",
                  ][language - 1];
                case 779:
                  return const [
                    "779/吴江桃源专线",
                    "779/吳江桃源專線",
                    "779/Wujiang Taoyuan Line",
                    "779/呉江桃源専線",
                  ][language - 1];
                case 780:
                  return const [
                    "780/吴江七都专线",
                    "780/吳江七都專線",
                    "780/Wujiang Qidu Line",
                    "780/呉江七都専線",
                  ][language - 1];
                default:
                  return routeNumber3.toString();
              }
          }
        default:
          return routeNumber3.toString();
      }
  }
}

// 3052 昆山市
String? _route3052(String txLine, int language) {
  late final decimalCode = _tryParseRouteInteger(
    _takeRouteStart(_dropRouteStart(txLine, 2), 4),
    10,
  );
  late final routeNumber = decimalCode!;
  late final label = const ["微巴", "微巴", "Minibus ", "ミニバス"][language - 1];
  late final label2 = const ["号线", "號線", "", "号線"][language - 1];
  late final decimalCode2 = _tryParseRouteInteger(
    _takeRouteStart(_dropRouteStart(txLine, 0), 4),
    10,
  );
  late final routeNumber2 = decimalCode2!;
  if (txLine.substring(4, 12) == "00003052") {
    if (decimalCode2 == null) {
      return null;
    }
    if (routeNumber2 == 401) {
      return "C1";
    }
    if (routeNumber2 == 444) {
      return "C2";
    }
    if (routeNumber2 == 701) {
      return "T1";
    }
    if (!(((routeNumber2 < 1) || (routeNumber2 >= 1000)))) {
      return routeNumber2.toString();
    }
    if (routeNumber2 == 2101) {
      return "210a";
    }
    if (!(((routeNumber2 < 3201) || (routeNumber2 >= 3210)))) {
      return "$label${routeNumber2.remainder(10)}$label2";
    }
    if (!(((routeNumber2 < 3501) || (routeNumber2 >= 3600)))) {
      return "W${routeNumber2.remainder(1000)}";
    }
    if (routeNumber2 == 3906) {
      return "${const ["示范区", "示範區", "Shifanqu ", "示範区"][language - 1]}6";
    }
    if (!(((routeNumber2 < 5001) || (routeNumber2 >= 5011)))) {
      return "C${routeNumber2.remainder(100)}";
    }
    if (routeNumber2 == 9001) {
      return "1${const ["区间", "區間", " Qujian", "区間"][language - 1]}";
    }
    return null;
  }
  if (decimalCode == null) {
    return null;
  }
  if (routeNumber == 401) {
    return "C1";
  }
  if (routeNumber == 444) {
    return "C2";
  }
  if (routeNumber == 701) {
    return "T1";
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 2101) {
    return "210a";
  }
  if (!(((routeNumber < 3201) || (routeNumber >= 3210)))) {
    return "$label${routeNumber.remainder(10)}$label2";
  }
  if (!(((routeNumber < 3501) || (routeNumber >= 3600)))) {
    return "W${routeNumber.remainder(1000)}";
  }
  if (routeNumber == 3906) {
    return "${const ["示范区", "示範區", "Shifanqu ", "示範区"][language - 1]}6";
  }
  if (!(((routeNumber < 5001) || (routeNumber >= 5011)))) {
    return "C${routeNumber.remainder(100)}";
  }
  if (routeNumber == 9001) {
    return "1${const ["区间", "區間", " Qujian", "区間"][language - 1]}";
  }
  return null;
}

// 3070 连云港市
String? _route3070(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 222) {
    return "${const ["游", "遊", "You ", "遊"][language - 1]}2";
  }
  if (routeNumber == 700) {
    return const ["农公客运班线", "農公客運班線", "Nong Gong Bus", "農公バス"][language - 1];
  }
  if (routeNumber == 800) {
    return "B1K";
  }
  if ((routeNumber < 1) || (routeNumber >= 1000)) {
    return null;
  }
  return routeNumber.toString();
}

// 3110 盐城市
String? _route3110(String txLine, int language) {
  late final hexFirstByte = _tryParseRouteInteger(txLine.substring(0, 2), 16);
  late final routeNumber = hexFirstByte!;
  late final label = const ["支", "支", " Zhi ", "支"][language - 1];
  if ((hexFirstByte == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 81) {
    return "B1";
  }
  if (routeNumber == 82) {
    return "B2";
  }
  if (routeNumber == 43) {
    return "B${label}1";
  }
  if (routeNumber == 44) {
    return "B${label}3";
  }
  if (routeNumber == 47) {
    return "B${label}5";
  }
  if (routeNumber == 48) {
    return "B${label}6";
  }
  if (routeNumber == 50) {
    return "B${label}8";
  }
  if (routeNumber == 25) {
    return "K5";
  }
  if (routeNumber == 143) {
    return "H1";
  }
  if (routeNumber == 52) {
    return "K501";
  }
  if ((routeNumber < 41) || (routeNumber >= 50)) {
    return routeNumber.toString();
  }
  return "B$label";
}

// 3120 扬州市
String? _route3120(
  String txLine,
  int language,
  int amountCents,
  DateTime date,
) {
  late final label = const ["游", "遊", "You ", "遊"][language - 1];
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final routeQuotient = (routeNumber ~/ 10);
  late final label2 = const ["宝应", "寶應", "Baoying ", "宝応"][language - 1];
  late final label3 = const ["晚", "晚", " Wan", "晚"][language - 1];
  late final label4 = const ["区间", "區間", " Qujian", "区間"][language - 1];
  late final lastDigit = routeNumber.remainder(10);
  late final label5 = const ["高邮", "高郵", "Gaoyou ", "高郵"][language - 1];
  late final label6 = const ["仪征", "儀徵", "Yizheng ", "儀徵"][language - 1];
  late final label7 = const ["江都", "江都", "Jiangdu ", "江都"][language - 1];
  late final character10 = txLine.codeUnitAt(10);
  if (!(((character10 < 48) || (character10 >= 52)))) {
    switch (firstFour) {
      case "0290":
        if ((amountCents == -300) || (amountCents == -240)) {
          return "${label6}K29";
        }
        return "29";
      case "0460":
        return "${label}3";
      case "0470":
        return "${label}2";
      case "0480":
        return "${label}1";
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
        if (date.millisecondsSinceEpoch < 1682625600000) {
          return "205";
        }
        return "${label}5";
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
        if (date.millisecondsSinceEpoch < 1706212800000) {
          return "K6";
        }
        return "Z6";
      default:
        if ((decimalFirstFour == null) || (routeQuotient == 0)) {
          return null;
        }
        if (lastDigit == 0) {
          return routeQuotient.toString();
        }
        if (lastDigit == 1) {
          return "$routeQuotient$label3";
        }
        if (lastDigit == 2) {
          return "$routeQuotient$label4";
        }
        return null;
    }
  }
  if (character10 == 52) {
    if ((decimalFirstFour == null) || (routeQuotient == 0)) {
      return null;
    }
    if (lastDigit == 0) {
      return "$label7$routeQuotient";
    }
    if (lastDigit == 1) {
      return "$label7$routeQuotient$label3";
    }
    if (lastDigit == 2) {
      return "$label7$routeQuotient$label4";
    }
    return null;
  }
  if (character10 == 55) {
    if (decimalFirstFour == null) {
      return null;
    }
    if ((routeNumber < 7001) || (routeNumber >= 7100)) {
      return const ["仪征公交", "儀徵公交", "Yizheng Bus", "儀徵バス"][language - 1];
    }
    return "${label6}K${routeNumber.remainder(100)}";
  }
  if (character10 == 56) {
    if ((decimalFirstFour == null) || (routeQuotient == 0)) {
      return null;
    }
    if (routeNumber == 511) {
      return "${label5}K21";
    }
    if (routeNumber == 880) {
      return const [
        "送桥/郭集专线",
        "送橋/郭集專線",
        "Songqiao/Guoji Line",
        "送橋/郭集専線",
      ][language - 1];
    }
    if (routeNumber == 890) {
      return const ["邮扬新干线", "郵揚新幹線", "You Yang Express", "郵揚新幹線"][language -
          1];
    }
    return "$label5$routeQuotient";
  }
  if ((character10 != 57) ||
      ((decimalFirstFour == null) || (routeQuotient == 0))) {
    return null;
  }
  if (lastDigit == 0) {
    return "$label2$routeQuotient";
  }
  if (lastDigit == 1) {
    return "$label2$routeQuotient$label3";
  }
  if (lastDigit == 2) {
    return "$label2$routeQuotient$label4";
  }
  return null;
}

// 3140 镇江市
String? _route3140(String txLine, int language, DateTime date) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const [
    "定制公交",
    "定製公交",
    "Dingzhi Bus Line ",
    "定製バス",
  ][language - 1];
  late final label2 = const ["号线", "號線", "", "号線"][language - 1];
  late final label3 = const [
    "快速通勤",
    "快速通勤",
    "Commuter Express ",
    "快速通勤",
  ][language - 1];
  late final label4 = const [
    "长青园公墓定制",
    "長青園公墓定製",
    "Changqingyuan Cemetery ",
    "長青園公墓定製",
  ][language - 1];
  late final label5 = const [
    "栗子山公墓定制",
    "栗子山公墓定製",
    "Lizishan Cemetery ",
    "栗子山公墓定製",
  ][language - 1];
  late final label6 = const ["新", "新", "Xin ", "新"][language - 1];
  if (decimalFirstFour == null) {
    return null;
  }
  if (!(((routeNumber < 510) || (routeNumber >= 519)))) {
    return const ["机动车", "機動車", "Reserve", "機動車"][language - 1];
  }
  if (routeNumber == 520) {
    return "520/${label3}2";
  }
  if (routeNumber == 602) {
    return "218";
  }
  if (routeNumber == 707) {
    return "${label6}K007/${const ["快", "快", "Kuai ", "快"][language - 1]}1";
  }
  if (!(((routeNumber < 701) || (routeNumber >= 712)))) {
    return "${label6}K0${_takeRouteEnd(routeNumber.toString(), 2)}";
  }
  if (!(((routeNumber < 721) || (routeNumber >= 726)))) {
    return "${label6}K10${_takeRouteEnd(routeNumber.toString(), 1)}";
  }
  if (routeNumber == 726) {
    return "${label6}K2";
  }
  if (!(((routeNumber < 701) || (routeNumber >= 730)))) {
    return const ["新区公交", "新區公交", "Xinqu Bus", "新区バス"][language - 1];
  }
  if (routeNumber == 751) {
    return "601";
  }
  if (routeNumber == 752) {
    return "602";
  }
  if (routeNumber == 753) {
    return "603";
  }
  if (routeNumber == 754) {
    return const [
      "镇扬城际公交",
      "鎮揚城際公交",
      "Zhenjiang–Yangzhou Intercity",
      "鎮揚インターシティ線",
    ][language - 1];
  }
  if (routeNumber == 756) {
    return "605";
  }
  if (!(((routeNumber != 755) && (routeNumber != 766)))) {
    return "606";
  }
  if (routeNumber == 757) {
    return "606${const ["延伸线", "延伸線", " Extension", "延伸線"][language - 1]}";
  }
  if (routeNumber == 758) {
    return "611";
  }
  if (routeNumber == 759) {
    return "622";
  }
  if (routeNumber == 760) {
    return "616";
  }
  if (routeNumber == 761) {
    return "Y001";
  }
  if (routeNumber == 763) {
    return "605${const ["营防线", "營防線", " Yingfang Line", "営防線"][language - 1]}";
  }
  if (routeNumber == 801) {
    return const [
      "润扬大桥公园循环线",
      "潤揚大橋公園循環線",
      "Runyang Bridge Park Circle Line",
      "潤揚大橋公園環状線",
    ][language - 1];
  }
  if (!(((routeNumber != 805) && (routeNumber != 1999)))) {
    return const [
      "假日旅游专线",
      "假日旅遊專線",
      "Holiday Tourist Line",
      "休日観光専線",
    ][language - 1];
  }
  if (routeNumber == 814) {
    return "${const ["瑞康医院专线", "瑞康醫院專線", "Ruikang Hospital Line", "瑞康医院専線"][language - 1]}/${label}7$label2";
  }
  if (routeNumber == 816) {
    return const [
      "2号假日旅游专线",
      "2號假日旅遊專線",
      "No.2 Holiday Tourist Line",
      "2号休日観光専線",
    ][language - 1];
  }
  if (routeNumber == 818) {
    return const [
      "1号假日旅游专线",
      "1號假日旅遊專線",
      "No.1 Holiday Tourist Line",
      "1号休日観光専線",
    ][language - 1];
  }
  if (routeNumber == 901) {
    return "K301";
  }
  if (routeNumber == 903) {
    return "K303";
  }
  if (routeNumber == 907) {
    return "K304";
  }
  if (routeNumber == 904) {
    return "K305";
  }
  if (routeNumber == 908) {
    return "K306";
  }
  if (routeNumber == 909) {
    return "K307";
  }
  if (routeNumber == 910) {
    if (date.millisecondsSinceEpoch < 1687204800000) {
      return "K10";
    }
    return "K308";
  }
  if (routeNumber == 911) {
    return "K309";
  }
  if (routeNumber == 912) {
    return "K310";
  }
  if (routeNumber == 914) {
    return "K311";
  }
  if (routeNumber == 915) {
    return "K312";
  }
  if (routeNumber == 916) {
    return "K313";
  }
  if (routeNumber == 917) {
    return "K314";
  }
  if (routeNumber == 918) {
    return "K315";
  }
  if (routeNumber == 919) {
    return "K316";
  }
  if (routeNumber == 920) {
    return "K317";
  }
  if (routeNumber == 921) {
    return "K318";
  }
  if (routeNumber == 922) {
    return "K319";
  }
  if (routeNumber == 923) {
    return "K320";
  }
  if (routeNumber == 924) {
    return "K321";
  }
  if (routeNumber == 925) {
    return "K322";
  }
  if (routeNumber == 926) {
    return "K323";
  }
  if (routeNumber == 927) {
    return "K326";
  }
  if (routeNumber == 928) {
    return "K327";
  }
  if (routeNumber == 913) {
    return "K328";
  }
  if (routeNumber == 902) {
    return "K332";
  }
  if (routeNumber == 906) {
    return "K333";
  }
  if (routeNumber == 905) {
    return "K335";
  }
  if (routeNumber == 971) {
    return "71";
  }
  if (routeNumber == 983) {
    return "K83";
  }
  if (routeNumber == 2132) {
    return const [
      "高桥短驳线",
      "高橋短駁線",
      "Gaoqiao Shuttle Line",
      "高橋シャトル線",
    ][language - 1];
  }
  if (routeNumber == 2152) {
    return const [
      "江心洲短驳线",
      "江心洲短駁線",
      "Jiangxinzhou Shuttle Line",
      "江心洲シャトル線",
    ][language - 1];
  }
  if (routeNumber == 2162) {
    return const ["216绕行线", "216繞行線", "216 Detour", "216迂回線"][language - 1];
  }
  if (routeNumber == 6011) {
    return "${label5}1$label2";
  }
  if (routeNumber == 6021) {
    return "${label5}2$label2";
  }
  if (routeNumber == 6031) {
    return "${label5}3$label2";
  }
  if (routeNumber == 6041) {
    return "${label5}4$label2";
  }
  if (routeNumber == 6051) {
    return "${label5}5$label2";
  }
  if (routeNumber == 6061) {
    return "${label5}6$label2";
  }
  if (routeNumber == 6071) {
    return "${label4}1$label2";
  }
  if (routeNumber == 6081) {
    return "${label4}2$label2";
  }
  if (routeNumber == 8811) {
    return "${label3}1";
  }
  if (routeNumber == 8841) {
    return "${label}1$label2";
  }
  if (routeNumber == 8844) {
    return "${label}2$label2";
  }
  if (routeNumber == 8845) {
    return "${label}3$label2";
  }
  if (routeNumber == 3602) {
    return "${label}4$label2";
  }
  if (routeNumber == 3603) {
    return "${label}5$label2";
  }
  if (routeNumber == 3601) {
    return "${label}6$label2";
  }
  if (routeNumber == 815) {
    return "${label}7$label2";
  }
  if (routeNumber == 8846) {
    return "${label}8$label2";
  }
  if (routeNumber == 8847) {
    return "${label}9$label2";
  }
  if (routeNumber == 8848) {
    return "${label}10$label2";
  }
  if (routeNumber == 8849) {
    return "${label}11$label2";
  }
  if (routeNumber == 8850) {
    return "${label}12$label2";
  }
  if (routeNumber == 8851) {
    return "${label}13$label2";
  }
  if (routeNumber == 8852) {
    return "${label}14$label2";
  }
  if (routeNumber == 8853) {
    return "${label}15$label2";
  }
  if (routeNumber == 8854) {
    return "${label}16$label2";
  }
  if ((routeNumber < 1) || (routeNumber >= 1000)) {
    return null;
  }
  return routeNumber.toString();
}

// 3142 句容市
String? _route3142(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["拥军", "擁軍", "Yongjun ", "擁軍"][language - 1];
  late final label2 = const ["线", "線", "", "線"][language - 1];
  late final lastFour = txLine.substring(8, 12);
  String? matchGroup1() {
    if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
      return routeNumber.toString();
    }
    if ((routeNumber < 9001) || (routeNumber >= 10000)) {
      return null;
    }
    return (routeNumber.remainder(1000)).toString();
  }

  if (decimalFirstFour == null) {
    return null;
  }
  if (lastFour != "0010") {
    if (lastFour != "0019") {
      return null;
    }
    if (routeNumber == 9100) {
      return const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1];
    }
    if (routeNumber < 1) {
      if ((routeNumber < 9001) || (routeNumber >= 10000)) {
        return const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1];
      }
      return (routeNumber.remainder(1000)).toString();
    }
    if ((routeNumber >= 1000) &&
        ((routeNumber < 9001) || (routeNumber >= 10000))) {
      return const ["城乡公交", "城鄉公交", "Suburban Bus", "郊外バス"][language - 1];
    }
    return (routeNumber.remainder(1000)).toString();
  }
  if (routeNumber == 6732) {
    return const [
      "句容西站–句容客运中心",
      "句容西站–句容客運中心",
      "Jurong West Station–Bus Center",
      "句容西駅–句容バスセンター",
    ][language - 1];
  }
  if (routeNumber == 9730) {
    return "$label$label2";
  }
  if (routeNumber == 9731) {
    return "${label}2$label2";
  }
  if (routeNumber < 701) {
    if ((routeNumber < 9701) || (routeNumber >= 9721)) {
      return matchGroup1();
    }
    return (routeNumber.remainder(100)).toString();
  }
  if ((routeNumber >= 721) && ((routeNumber < 9701) || (routeNumber >= 9721))) {
    return matchGroup1();
  }
  return (routeNumber.remainder(100)).toString();
}

// 3162 靖江市
String? _route3162(String txLine) {
  late final hexCode = _tryParseRouteInteger(_takeRouteStart(txLine, 4), 16);
  late final routeNumber = hexCode!;
  if ((hexCode == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 3163 泰兴市
String? _route3163(String txLine) {
  late final decimalCode = _tryParseRouteInteger(
    _takeRouteStart(txLine, 4),
    10,
  );
  late final routeNumber = decimalCode!;
  if ((decimalCode == null) || (routeNumber < 100)) {
    return null;
  }
  return routeNumber.toString();
}

// 3316 淳安县
String? _route3316(String txLine) {
  late final decimalCode = _tryParseRouteInteger(
    _takeRouteStart(txLine, 4),
    10,
  );
  late final routeNumber = decimalCode!;
  if ((decimalCode == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 3320 宁波市
String? _route3320(String txLine, int language) {
  late final decimalCode = _tryParseRouteInteger(
    _takeRouteStart(txLine, 3),
    10,
  );
  late final routeNumber = decimalCode!;
  late final character3 = txLine.codeUnitAt(3);
  late final prefix = _takeRouteStart(txLine, 5);
  if ((prefix == "09201") ||
      !(((prefix != "09202") &&
          !(((decimalCode == null) || (routeNumber == 0)))))) {
    return null;
  }
  if (routeNumber == 498) {
    return "${const ["定制", "定製", "Dingzhi ", "定製"][language - 1]}8${const ["号线", "號線", "", "号線"][language - 1]}";
  }
  if (routeNumber == 7001) {
    return const ["区际快线一", "區際快線一", "Quji Kuaixian 1", "区際快線一"][language - 1];
  }
  if (routeNumber == 7003) {
    return const ["区际快线三", "區際快線三", "Quji Kuaixian 3", "区際快線三"][language - 1];
  }
  if (character3 == 48) {
    return routeNumber.toString();
  }
  return "$routeNumber-${String.fromCharCode(character3)}";
}

// 3330 温州市
String? _route3330(String txLine, int language) {
  late final label = const ["洞头", "洞頭", "Dongtou ", "洞頭"][language - 1];
  late final decimalCode = _tryParseRouteInteger(
    _takeRouteStart(txLine, 4),
    10,
  );
  late final routeNumber = decimalCode!;
  late final label2 = const [
    "社区巴士",
    "社區巴士",
    "Community Bus",
    "コミュニティバス",
  ][language - 1];
  late final label3 = const ["瓯江口", "甌江口", "　Oujiangkou ", "甌江口"][language - 1];
  late final label4 = const ["月光", "月光", "Yueguang ", "月光"][language - 1];
  late final label5 = const ["号线", "號線", "", "号線"][language - 1];
  late final characterText = String.fromCharCode(txLine.codeUnitAt(3));
  if ((decimalCode == null) || (routeNumber == 0)) {
    return null;
  }
  if (!(((routeNumber < 9901) || (routeNumber >= 9910)))) {
    return "B$characterText";
  }
  if (!(((routeNumber < 9911) || (routeNumber >= 9920)))) {
    return "B10$characterText";
  }
  if (!(((routeNumber < 9961) || (routeNumber >= 9964)))) {
    return "B11$characterText";
  }
  if (!(((routeNumber < 2901) || (routeNumber >= 2906)))) {
    return "${const ["泰顺", "泰順", "Taishun ", "泰順"][language - 1]}$characterText";
  }
  if (routeNumber == 9920) {
    return "B2${const ["站台线", "站台線", " Zhantai", "ホーム"][language - 1]}";
  }
  if (routeNumber == 9921) {
    return "B201";
  }
  if (routeNumber == 9969) {
    return "B301";
  }
  if (routeNumber == 9951) {
    return "B501";
  }
  if (routeNumber == 9972) {
    return "B702";
  }
  if (routeNumber == 9996) {
    return const ["三江立体城公交专线", "三江立體城公交專線", "Sanjing Bus", "三江立体城バス"][language -
        1];
  }
  if (routeNumber == 1001) {
    return "1";
  }
  if (routeNumber == 1201) {
    return "3";
  }
  if (routeNumber == 1202) {
    return "4";
  }
  if (routeNumber == 1101) {
    return "5";
  }
  if (routeNumber == 1004) {
    return "6";
  }
  if (routeNumber == 1102) {
    return "7";
  }
  if (routeNumber == 1103) {
    return "8";
  }
  if (routeNumber == 2005) {
    return "9";
  }
  if (routeNumber == 1105) {
    return "10";
  }
  if (routeNumber == 2006) {
    return "11";
  }
  if (routeNumber == 2007) {
    return "11${const ["区间", "區間", " Qujian", "区間"][language - 1]}";
  }
  if (routeNumber == 1108) {
    return "14";
  }
  if (routeNumber == 1109) {
    return "23";
  }
  if (routeNumber == 1110) {
    return "15";
  }
  if (routeNumber == 1125) {
    return "16";
  }
  if (routeNumber == 2008) {
    return "18";
  }
  if (routeNumber == 2009) {
    return "21";
  }
  if (routeNumber == 1015) {
    return "24";
  }
  if (routeNumber == 1115) {
    return "26";
  }
  if (routeNumber == 1116) {
    return "28";
  }
  if (routeNumber == 1011) {
    return "31";
  }
  if (routeNumber == 1031) {
    return "35";
  }
  if (routeNumber == 1013) {
    return "36";
  }
  if (routeNumber == 1014) {
    return "40";
  }
  if (routeNumber == 1017) {
    return "43";
  }
  if (routeNumber == 1212) {
    return "44";
  }
  if (routeNumber == 2041) {
    return "47";
  }
  if (routeNumber == 2023) {
    return "48";
  }
  if (routeNumber == 2024) {
    return "49";
  }
  if (!(((routeNumber != 2103) && (routeNumber != 3301)))) {
    return "50";
  }
  if (routeNumber == 3302) {
    return "51";
  }
  if (routeNumber == 1020) {
    return "52";
  }
  if (routeNumber == 1030) {
    return "54";
  }
  if (routeNumber == 1003) {
    return "55";
  }
  if (routeNumber == 1124) {
    return "58";
  }
  if (routeNumber == 1019) {
    return "59";
  }
  if (routeNumber == 2062) {
    return "62";
  }
  if (routeNumber == 1021) {
    return "63";
  }
  if (routeNumber == 1208) {
    return "64";
  }
  if (routeNumber == 1025) {
    return "68";
  }
  if (routeNumber == 2101) {
    return "70";
  }
  if (routeNumber == 2026) {
    return "71";
  }
  if (routeNumber == 1139) {
    return "73";
  }
  if (routeNumber == 1213) {
    return "77";
  }
  if (routeNumber == 1037) {
    return "82";
  }
  if (routeNumber == 1040) {
    return "85";
  }
  if (routeNumber == 1502) {
    return "87";
  }
  if (routeNumber == 1503) {
    return "88";
  }
  if (routeNumber == 1519) {
    return "89";
  }
  if (routeNumber == 1142) {
    return "90";
  }
  if (routeNumber == 1214) {
    return "91";
  }
  if (routeNumber == 1504) {
    return "92";
  }
  if (routeNumber == 1506) {
    return "94";
  }
  if (routeNumber == 1520) {
    return "98";
  }
  if (routeNumber == 1511) {
    return "100";
  }
  if (routeNumber == 1217) {
    return "101";
  }
  if (routeNumber == 1218) {
    return "102";
  }
  if (routeNumber == 1219) {
    return "103";
  }
  if (routeNumber == 1220) {
    return "105";
  }
  if (routeNumber == 1209) {
    return "108";
  }
  if (routeNumber == 1251) {
    return "108${const ["加", "加", " Jia", "加"][language - 1]}";
  }
  if (routeNumber == 1223) {
    return "109";
  }
  if (routeNumber == 1224) {
    return "111";
  }
  if (routeNumber == 1226) {
    return "115";
  }
  if (routeNumber == 1227) {
    return "116";
  }
  if (routeNumber == 1071) {
    return "118";
  }
  if (routeNumber == 1050) {
    return "123";
  }
  if (routeNumber == 2051) {
    return "124";
  }
  if (routeNumber == 1150) {
    return "127";
  }
  if (routeNumber == 2052) {
    return "130";
  }
  if (routeNumber == 1233) {
    return "131";
  }
  if (routeNumber == 2040) {
    return "141";
  }
  if (routeNumber == 2065) {
    return "151";
  }
  if (routeNumber == 1147) {
    return "160";
  }
  if (routeNumber == 1259) {
    return "162";
  }
  if (!(((routeNumber != 1532) && (routeNumber != 2014)))) {
    return "163";
  }
  if (routeNumber == 1055) {
    return "165";
  }
  if (routeNumber == 1195) {
    return "K15";
  }
  if (routeNumber == 1263) {
    return "K103";
  }
  if (routeNumber == 1269) {
    return "K105";
  }
  if (routeNumber == 1264) {
    return "${label4}2$label5";
  }
  if (routeNumber == 1534) {
    return "${label4}3$label5";
  }
  if (routeNumber == 1122) {
    return "${const ["龙霞", "龍霞", "Longxia ", "竜霞"][language - 1]}$label2";
  }
  if (routeNumber == 1160) {
    return "${const ["九山", "九山", "Jiushan ", "九山"][language - 1]}$label2";
  }
  if (routeNumber == 1529) {
    return const [
      "S1惠民路专线",
      "S1惠民路專線",
      "S1 Huimin Road Line",
      "S1恵民路専線",
    ][language - 1];
  }
  if (routeNumber == 1574) {
    return "${const ["江滨", "江濱", "Jiangbin ", "江浜"][language - 1]}$label2";
  }
  if (routeNumber == 1575) {
    return "${const ["南浦", "南浦", "Nanpu ", "南浦"][language - 1]}$label2";
  }
  if (routeNumber == 1589) {
    return const ["上陡门微公交", "上陡門微公交", "Shangdoumen Bus", "上陡門バス"][language - 1];
  }
  if (routeNumber == 1593) {
    return const ["七都微公交", "七都微公交", "Qidu Bus", "七都バス"][language - 1];
  }
  if (routeNumber == 1595) {
    return "$label2$label3${const ["3号A线", "3號A線", "Line 3A", "3号A線"][language - 1]}";
  }
  if (routeNumber == 1596) {
    return "$label2$label3${const ["3号B线", "3號B線", "Line 3B", "3号B線"][language - 1]}";
  }
  if (routeNumber == 6401) {
    return "${label}1";
  }
  if (routeNumber == 6404) {
    return "${label}6";
  }
  if (routeNumber == 6405) {
    return "${label}3";
  }
  if (routeNumber == 6433) {
    return "${label}9";
  }
  return null;
}

// 3360 湖州市
String? _route3360(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((txLine.substring(4, 8) != "0000") ||
      ((decimalFirstFour == null) || (routeNumber == 0))) {
    return null;
  }
  return routeNumber.toString();
}

// 3370 绍兴市
String? _route3370(String txLine, int language, DateTime date) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["快", "快", "Kuai ", "快"][language - 1];
  late final decimalMiddleSix = _tryParseRouteInteger(
    txLine.substring(2, 8),
    10,
  );
  late final routeNumber2 = decimalMiddleSix!;
  late final label2 = const ["微", "微", "Wei ", "微"][language - 1];
  late final label3 = const ["专", "專", "Zhuan ", "専"][language - 1];
  late final label4 = const ["区间", "區間", " Qujian", "区間"][language - 1];
  if (txLine.substring(8, 12) != "0000") {
    if ((decimalFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    return routeNumber.toString();
  }
  if ((decimalMiddleSix == null) || (routeNumber2 == 0)) {
    return null;
  }
  if (routeNumber2 == 3) {
    return "3A";
  }
  if (routeNumber2 == 991) {
    return "B1";
  }
  if (routeNumber2 == 993) {
    return const ["大禹号/B3", "大禹號/B3", "Dayuhao / B3", "大禹号/B3"][language - 1];
  }
  if (routeNumber2 == 995) {
    return "B5";
  }
  if (routeNumber2 == 9999) {
    return "${label}88";
  }
  if (routeNumber2 == 10003) {
    return "3B";
  }
  if (routeNumber2 == 10005) {
    return "5B";
  }
  if (routeNumber2 == 10022) {
    return "22A";
  }
  if (routeNumber2 == 10052) {
    return "52A";
  }
  if (routeNumber2 == 10866) {
    return "866$label4";
  }
  if (routeNumber2 == 11310) {
    return "310A";
  }
  if (routeNumber2 == 19001) {
    return const ["兰漓专线", "蘭漓專線", "Lanli Zhuanxian", "蘭漓専線"][language - 1];
  }
  if (!(((routeNumber2 != 19003) && (routeNumber2 != 19004)))) {
    return "D0001";
  }
  if (routeNumber2 == 19005) {
    return "D0002";
  }
  if (routeNumber2 == 19006) {
    return "D0003";
  }
  if (routeNumber2 == 19007) {
    return "D0004";
  }
  if (routeNumber2 == 19011) {
    return const [
      "鲁迅外婆家景区旅游专线",
      "魯迅外婆家景區旅遊專線",
      "Lu Xun Grandma's House Tourist Line",
      "魯迅おばあちゃんち観光線",
    ][language - 1];
  }
  if (routeNumber2 == 19016) {
    return const [
      "黄酒小镇旅游专线",
      "黃酒小鎮旅遊專線",
      "Huangjiu Xiaozhen Tourist Line",
      "黄酒小鎮観光線",
    ][language - 1];
  }
  if (!(((routeNumber2 < 19020) || (routeNumber2 >= 19024)))) {
    return const ["袍江灵活公交", "袍江靈活公交", "Paojiang Bus", "袍江バス"][language - 1];
  }
  if (routeNumber2 == 19024) {
    return const [
      "地铁1号线支线接驳专线",
      "地鐵1號線支線接駁專線",
      "Metro Line 1 Branch Shuttle",
      "地下鉄1号線支線シャトル",
    ][language - 1];
  }
  if (routeNumber2 == 19967) {
    return "D0006";
  }
  if (routeNumber2 == 20805) {
    return "805A";
  }
  if (routeNumber2 == 20862) {
    return "862A";
  }
  if (routeNumber2 == 21101) {
    return "${label2}1101";
  }
  if (routeNumber2 == 21102) {
    return "${label2}1102";
  }
  if (routeNumber2 == 21103) {
    return "${label2}1103";
  }
  if (routeNumber2 == 21861) {
    return "861$label4";
  }
  if (routeNumber2 == 29001) {
    return const ["平王专线", "平王專線", "Pingwang Zhuanxian", "平王専線"][language - 1];
  }
  if (routeNumber2 == 29002) {
    return const ["钱塘区专线", "錢塘區專線", "Qiantang Zhuanxian", "銭塘区専線"][language -
        1];
  }
  if (routeNumber2 == 29003) {
    return const [
      "下沙大学城专线",
      "下沙大學城專線",
      "Xiasha Univ Town Zhuanxian",
      "下沙大学城専線",
    ][language - 1];
  }
  if (routeNumber2 == 29004) {
    return "D1001";
  }
  if (routeNumber2 == 29006) {
    return const ["鉴湖号专线", "鑑湖號專線", "Jianhuhao Zhuanxian", "鑑湖号専線"][language -
        1];
  }
  if (routeNumber2 == 29009) {
    return const ["香林号专线", "香林號專線", "Xianglinhao Zhuanxian", "香林号専線"][language -
        1];
  }
  if (routeNumber2 == 29015) {
    return const ["柯桥灵活公交", "柯橋靈活公交", "Keqiao Bus", "柯橋バス"][language - 1];
  }
  if (routeNumber2 == 29017) {
    return const [
      "柯桥湖畔花海季环湖专线",
      "柯橋湖畔花海季環湖專線",
      "Keqiao Huanhu Bus",
      "柯橋環湖バス",
    ][language - 1];
  }
  if (routeNumber2 == 100005) {
    return "${label}5A";
  }
  if (routeNumber2 == 100007) {
    return "${label}7";
  }
  if (routeNumber2 == 100024) {
    return "24A";
  }
  if (routeNumber2 == 200005) {
    return "${label}5";
  }
  if (routeNumber2 == 300003) {
    return "3";
  }
  if (routeNumber2 == 500007) {
    return "${label}7";
  }
  if (routeNumber2 == 702001) {
    return "D2001";
  }
  if (routeNumber2 == 701010) {
    return "${label}10";
  }
  if (routeNumber2 == 710005) {
    return "${label3}2668";
  }
  if (routeNumber2 == 900259) {
    return "${label3}0005";
  }
  if (routeNumber2 == 900270) {
    if (date.millisecondsSinceEpoch < 1624852800000) {
      return const [
        "杭州地铁5号线专线",
        "杭州地鐵5號線專線",
        "Hangzhou Metro Line 5 Special",
        "杭州地下鉄5号線専線",
      ][language - 1];
    }
    return const [
      "地铁1号线专线",
      "地鐵1號線專線",
      "Metro Line 1 Special",
      "地下鉄1号線専線",
    ][language - 1];
  }
  if (routeNumber2 == 900271) {
    return "${label2}0001";
  }
  if (routeNumber2 == 900277) {
    return "${const ["越城灵活公交/", "越城靈活公交/", "Yuecheng Bus / ", "越城バス/"][language - 1]}${label2}0002";
  }
  return (routeNumber2.remainder(10000)).toString();
}

// 3380 金华市
String? _route3380(String txLine, int language) {
  late final decimalSlice1to4 = _tryParseRouteInteger(
    txLine.substring(1, 4),
    10,
  );
  late final routeNumber = decimalSlice1to4!;
  late final lastDigit = routeNumber.remainder(10);
  if ((decimalSlice1to4 == null) || (routeNumber == 0)) {
    return null;
  }
  if (!(((routeNumber < 81) || (routeNumber >= 86)))) {
    return "B$lastDigit";
  }
  if (!(((routeNumber < 601) || (routeNumber >= 610)))) {
    return "Y$lastDigit";
  }
  if (routeNumber == 810) {
    return const ["金兰快线", "金蘭快線", "Jin Lan Express", "金蘭快線"][language - 1];
  }
  if (routeNumber == 811) {
    return const ["金武快线", "金武快線", "Jin Wu Express", "金武快線"][language - 1];
  }
  return routeNumber.toString();
}

// 3410 衢州市
String? _route3410(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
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
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 61) {
    return "Y1";
  }
  return routeNumber.toString();
}

// 3450 台州市
String? _route3450(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) ||
      ((routeNumber == 0) || (txLine.substring(4, 8) != "0000"))) {
    return null;
  }
  if (routeNumber == 1007) {
    return "K7";
  }
  return routeNumber.toString();
}

// 3610 合肥市
String? _route3610(String txLine) {
  late final trimmedCode = _trimRouteStart(txLine.substring(1, 4), 48);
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
  if (character0 == 49) {
    return "B$trimmedCode";
  }
  if (character0 == 56) {
    return "H$trimmedCode";
  }
  if (character0 == 57) {
    return "C$trimmedCode";
  }
  return null;
}

// 3615 巢湖市, 6630 内江市, 6690 广安市
String? _route3615(String txLine) {
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber = decimalMiddleFour!;
  if ((decimalMiddleFour == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 3630 蚌埠市
String? _route3630(String txLine, int language) {
  late final trimmedCode = _trimRouteStart(txLine.substring(1, 4), 48);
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
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 25) {
    return "5${const ["区间", "區間", " Qujian", "区間"][language - 1]}";
  }
  if (routeNumber == 40) {
    return "35F";
  }
  if (routeNumber == 45) {
    return "29F";
  }
  if (routeNumber == 62) {
    return "${const ["夜", "夜", "Ye ", "夜"][language - 1]}5";
  }
  if (routeNumber == 501) {
    return "Y1";
  }
  if (routeNumber == 50) {
    return "34F";
  }
  if (routeNumber == 51) {
    return "G3";
  }
  if (routeNumber == 708) {
    return "704F";
  }
  if (routeNumber == 709) {
    return "1F";
  }
  if (routeNumber == 901) {
    return "G1";
  }
  if (routeNumber == 902) {
    return "G2";
  }
  switch (routeNumber) {
    case 53:
      return "K20";
    case 54:
      return "K21";
    case 55:
      return "Y18";
    case 56:
      return "K29";
    case 57:
      return "K121";
    case 58:
      return "1B";
    case 59:
      return "K33";
    case 60:
      return "K22";
    default:
      return routeNumber.toString();
  }
}

// 3650 马鞍山市
String? _route3650(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (routeNumber == 604) {
    return const [
      "博望–S9石湫专线",
      "博望–S9石湫專線",
      "Bowang–S9 Shiqiu Line",
      "博望–S9石湫専線",
    ][language - 1];
  }
  if ((routeNumber < 1) || (routeNumber >= 1000)) {
    return null;
  }
  return routeNumber.toString();
}

// 3660 淮北市, 3740 宿州市, 3760 六安市, 3790 池州市, 4730 临沂市, 5630 郴州市, 5920 茂名市, 6650 乐山市
String? _route3660(String txLine) {
  late final slice1to4 = txLine.substring(1, 4);
  if ((txLine.codeUnitAt(0) != 48) || (slice1to4 == "000")) {
    return null;
  }
  return _trimRouteStart(slice1to4, 48);
}

// 3670 铜陵市, 5910 湛江市, 7950 咸阳市
String? _route3670(String txLine) {
  late final firstByte = txLine.substring(0, 2);
  if (firstByte == "00") {
    return null;
  }
  return _trimRouteStart(firstByte, 48);
}

// 3710 黄山市, 4980 新乡市
String? _route3710(String txLine) {
  late final hexFirstByte = _tryParseRouteInteger(txLine.substring(0, 2), 16);
  late final routeNumber = hexFirstByte!;
  if ((hexFirstByte == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 3720 阜阳市
String? _route3720(String txLine, int language) {
  late final hexFirstByte = _tryParseRouteInteger(txLine.substring(0, 2), 16);
  late final routeNumber = hexFirstByte!;
  late final label = const ["夜", "夜", "Ye ", "夜"][language - 1];
  if ((hexFirstByte == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 70) {
    return "K101";
  }
  if (routeNumber == 79) {
    return "${label}1";
  }
  if (routeNumber == 82) {
    return "${label}2";
  }
  return routeNumber.toString();
}

// 3750 滁州市
String? _route3750(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final middleFour = txLine.substring(4, 8);
  if (decimalFirstFour == null) {
    return null;
  }
  if (middleFour != "0000") {
    if ((middleFour != "0001") || (routeNumber == 0)) {
      return null;
    }
    return "${const ["全椒", "全椒", "Quanjiao ", "全椒"][language - 1]}$routeNumber";
  }
  if (routeNumber == 0) {
    return null;
  }
  if (routeNumber == 901) {
    return "K1";
  }
  return routeNumber.toString();
}

// 3770 宣城市
String? _route3770(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 901) {
    return "${const ["狸高", "狸高", "Ligao ", "狸高"][language - 1]}1";
  }
  return routeNumber.toString();
}

// 3810 亳州市
String? _route3810(String txLine) {
  late final hexCode = _tryParseRouteInteger(_takeRouteStart(txLine, 2), 16);
  late final routeNumber = hexCode!;
  if (hexCode == null) {
    return null;
  }
  if (!(((routeNumber < 311) || (routeNumber >= 320)))) {
    return "Y${routeNumber.remainder(10)}";
  }
  if ((routeNumber < 1) || (routeNumber >= 1000)) {
    return null;
  }
  return routeNumber.toString();
}

// 3910 福州市
String? _route3910(String txLine) {
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber = decimalMiddleFour!;
  if ((decimalMiddleFour == null) || (routeNumber == 0)) {
    return null;
  }
  if ((routeNumber < 1001) || (routeNumber >= 1010)) {
    return routeNumber.toString();
  }
  return "K${routeNumber.remainder(10)}";
}

// 3930 厦门市
String? _route3930(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 9994) {
    return "${const ["集游", "集遊", "Ji You ", "集遊"][language - 1]}1";
  }
  return routeNumber.toString();
}

// 3950 三明市
String? _route3950(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if ((routeNumber < 101) || (routeNumber >= 110)) {
    return routeNumber.toString();
  }
  return "K$routeNumber";
}

// 4210 南昌市
String? _route4210(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final lastThreeDigits = routeNumber.remainder(1000);
  late final label = const ["长", "長", " Chang", "長"][language - 1];
  late final label2 = const ["区间", "區間", " Qujian", "区間"][language - 1];
  late final label3 = const ["快", "快", " Kuai", "快"][language - 1];
  late final label4 = const [
    "赣江新区",
    "贛江新區",
    "Ganjiang New Area ",
    "贛江新区",
  ][language - 1];
  late final label5 = const ["支", "支", " Zhi", "支"][language - 1];
  late final lastDigit = routeNumber.remainder(10);
  late final label6 = const ["永修", "永修", "Yongxiu ", "永修"][language - 1];
  late final label7 = const ["短", "短", " Duan", "短"][language - 1];
  late final label8 = const [
    "高铁巴士",
    "高鐵巴士",
    "Gaotie Bus ",
    "高鉄バス",
  ][language - 1];
  late final label9 = const ["线", "線", "", "線"][language - 1];
  late final label10 = const [
    "机场公交",
    "機場公交",
    "Airport Bus ",
    "空港バス",
  ][language - 1];
  late final label11 = const ["进贤", "進賢", "Jinxian ", "進賢"][language - 1];
  late final label12 = const ["夜", "夜", " Night", "夜"][language - 1];
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 1039) {
    return "39$label7";
  }
  if (routeNumber == 1089) {
    return "89$label7";
  }
  if (routeNumber == 1116) {
    return "116A";
  }
  if (routeNumber == 2116) {
    return "116B";
  }
  if (routeNumber == 3116) {
    return "116$label5";
  }
  if (routeNumber == 1123) {
    return "123$label3";
  }
  if (routeNumber == 1127) {
    return "127$label5";
  }
  if (routeNumber == 128) {
    return "128A";
  }
  if (routeNumber == 1128) {
    return "128${const ["黄马线", "黃馬線", " Huangma", "黄馬線"][language - 1]}";
  }
  if (routeNumber == 2128) {
    return "128${const ["荷溪线", "荷溪線", " Hexi", "荷渓線"][language - 1]}";
  }
  if (routeNumber == 3128) {
    return "128${const ["官田线", "官田線", " Guantian", "官田線"][language - 1]}";
  }
  if (routeNumber == 171) {
    return const ["旅游定制公交", "旅遊定製公交", "Tourist Line", "観光線"][language - 1];
  }
  if (routeNumber == 4142) {
    return "131A";
  }
  if (routeNumber == 1131) {
    return "131B$label";
  }
  if (routeNumber == 2131) {
    return "131B$label7";
  }
  if (routeNumber == 1107) {
    return "131C$label7";
  }
  if (routeNumber == 2107) {
    return "131C$label";
  }
  if (routeNumber == 107) {
    return "131C";
  }
  if (routeNumber == 1176) {
    return "176";
  }
  if (routeNumber == 2176) {
    return "176$label12";
  }
  if (routeNumber == 1210) {
    return "K210";
  }
  if (routeNumber == 1214) {
    return "214$label2";
  }
  if (routeNumber == 3218) {
    return "218$label12";
  }
  if (routeNumber == 1240) {
    return "240$label7";
  }
  if (routeNumber == 2240) {
    return "240$label";
  }
  if (routeNumber == 1241) {
    return "241$label7";
  }
  if (routeNumber == 242) {
    return "225$label12";
  }
  if (routeNumber == 1242) {
    return "242$label7";
  }
  if (routeNumber == 1306) {
    return "${label11}6$label";
  }
  if (routeNumber == 308) {
    return "${label11}8$label7";
  }
  if (routeNumber == 1308) {
    return "${label11}8$label";
  }
  if (!(((routeNumber != 2308) && (routeNumber != 3308)))) {
    return "${label11}8$label5";
  }
  if (routeNumber == 1315) {
    return "${label11}15$label5";
  }
  if (routeNumber == 1316) {
    return "${label11}16$label7";
  }
  if (routeNumber == 1318) {
    return "${label11}18$label5";
  }
  if (routeNumber == 1319) {
    return "${label11}19$label7";
  }
  if (routeNumber == 2319) {
    return "${label11}19$label5";
  }
  if (routeNumber == 1322) {
    return "${label11}22$label7";
  }
  if (!(((routeNumber < 301) || (routeNumber >= 400)))) {
    return "$label11${routeNumber.remainder(100)}";
  }
  if (routeNumber == 421) {
    return const ["南大校园线", "南大校園線", "Nanda Campus Line", "南大キャンパス線"][language -
        1];
  }
  if (routeNumber == 486) {
    return const ["西湖李家定制线", "西湖李家定製線", "Xihu Lijia Line", "西湖李家線"][language -
        1];
  }
  if (routeNumber == 1518) {
    return "518${const ["外", "外", " Wai", "外"][language - 1]}";
  }
  if (routeNumber == 2518) {
    return "518${const ["内", "內", " Nei", "内"][language - 1]}";
  }
  if (routeNumber == 518) {
    return "518$label";
  }
  if (routeNumber == 577) {
    return "577${const ["康庄线", "康莊線", " Kangzhuang", "康荘線"][language - 1]}";
  }
  if (routeNumber == 1577) {
    return "577${const ["小莲线", "小蓮線", " Xiaolian", "小蓮線"][language - 1]}";
  }
  if (routeNumber == 2577) {
    return "577${const ["东阳线", "東陽線", " Dongyang", "東陽線"][language - 1]}";
  }
  if (routeNumber == 605) {
    return "${label10}4$label9";
  }
  if (routeNumber == 606) {
    return "${label10}2$label9";
  }
  if (routeNumber == 607) {
    return "${label10}3$label9";
  }
  if (routeNumber == 608) {
    return "${label10}1$label9";
  }
  if (routeNumber == 609) {
    return "${label10}5$label9";
  }
  if (routeNumber == 610) {
    return "${label8}1$label9$label2";
  }
  if (routeNumber == 615) {
    return "136$label3";
  }
  if (routeNumber == 616) {
    return const [
      "莲塘至西客站定制线",
      "蓮塘至西客站定製線",
      "Liantang–Xikezhan Line",
      "蓮塘–西駅線",
    ][language - 1];
  }
  if (!(((routeNumber < 611) || (routeNumber >= 620)))) {
    return "$label8$lastDigit$label9";
  }
  if (routeNumber == 628) {
    return "${label6}1";
  }
  if (routeNumber == 629) {
    return "${label6}2$label7";
  }
  if (routeNumber == 630) {
    return "${label6}2$label";
  }
  if (routeNumber == 631) {
    return "${label6}3";
  }
  if (routeNumber == 632) {
    return "${label6}8";
  }
  if (routeNumber == 633) {
    return "${label6}2$label2";
  }
  if (routeNumber == 635) {
    return "${label6}5";
  }
  if (routeNumber == 637) {
    return "${label6}7";
  }
  if (routeNumber == 639) {
    return "${label6}9";
  }
  if (!(((routeNumber < 671) || (routeNumber >= 674)))) {
    return "$label4$lastDigit";
  }
  if (!(((routeNumber != 1672) && (routeNumber != 2672)))) {
    return "${label4}2$label5";
  }
  if (routeNumber == 675) {
    return const [
      "海昏侯国遗址公园旅游专线",
      "海昏侯國遺址公園旅遊專線",
      "Haihunhou Park Tourist Line",
      "海昏侯公園観光線",
    ][language - 1];
  }
  if (routeNumber == 711) {
    return "235$label3";
  }
  if (routeNumber == 713) {
    return "6$label3";
  }
  if (routeNumber == 715) {
    return "115$label3";
  }
  if (routeNumber == 718) {
    return "248$label3";
  }
  if (routeNumber == 719) {
    return "218$label3";
  }
  if (routeNumber == 720) {
    return "117$label3";
  }
  if (routeNumber == 721) {
    return "110$label3";
  }
  if (routeNumber == 722) {
    return "129$label3";
  }
  if (routeNumber == 723) {
    return "178$label3";
  }
  if (routeNumber == 724) {
    return "143$label3";
  }
  if (routeNumber == 725) {
    return "25$label3";
  }
  if (routeNumber == 726) {
    return "726$label3";
  }
  if (routeNumber == 1850) {
    return "850$label2";
  }
  if (routeNumber == 1855) {
    return const [
      "瑶湖郊野公园定制线",
      "瑤湖郊野公園定製線",
      "Yaohu Park Line",
      "瑶湖郊野公園線",
    ][language - 1];
  }
  if (routeNumber == 1860) {
    return "860$label";
  }
  if (!(((routeNumber < 5001) || (routeNumber >= 10000)))) {
    return routeNumber.toString();
  }
  if (lastThreeDigits == 0) {
    return null;
  }
  return lastThreeDigits.toString();
}

// 4220 景德镇市
String? _route4220(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final middleFour = txLine.substring(4, 8);
  late final decimalMiddleFour = _tryParseRouteInteger(middleFour, 10);
  late final routeNumber2 = decimalMiddleFour!;
  if (middleFour == "0000") {
    if ((decimalFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    return routeNumber.toString();
  }
  if ((decimalMiddleFour == null) || (routeNumber2 == 0)) {
    return null;
  }
  return routeNumber2.toString();
}

// 4240 九江市
String? _route4240(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 171) {
    return "17${const ["北", "北", " North", "北"][language - 1]}";
  }
  if (routeNumber == 172) {
    return "17${const ["南", "南", " South", "南"][language - 1]}";
  }
  return routeNumber.toString();
}

// 4330 上饶市
String? _route4330(String txLine) {
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  if (!(((decimalFirstFour != null) && (decimalFirstFour == 0)))) {
    return decimalFirstFour.toString();
  }
  if ((decimalMiddleFour != null) && (decimalMiddleFour == 0)) {
    return null;
  }
  return decimalMiddleFour.toString();
}

// 4370 抚州市
String? _route4370(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if ((routeNumber == 1) ||
      ((routeNumber == 2) ||
          ((routeNumber == 7) ||
              ((routeNumber == 9) ||
                  ((routeNumber == 11) ||
                      ((routeNumber == 31) ||
                          ((routeNumber == 33) || (routeNumber == 36)))))))) {
    return "B$routeNumber";
  }
  if (routeNumber == 1111) {
    return "BG1";
  }
  if (routeNumber == 2222) {
    return "BG2";
  }
  if (routeNumber == 6000) {
    return "BRT";
  }
  if ((routeNumber == 76) || (routeNumber == 77)) {
    return "B$routeNumber";
  }
  return routeNumber.toString();
}

// 4510 济南市
String? _route4510(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["支", "支", " Zhi", "支"][language - 1];
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 968) {
    return "10$label";
  }
  if (routeNumber == 3031) {
    return "303$label";
  }
  return routeNumber.toString();
}

// 4520 青岛市
String? _route4520(String txLine, int language) {
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final hexFirstFour = _tryParseRouteInteger(firstFour, 16);
  late final routeNumber2 = hexFirstFour!;
  late final label = const ["临", "臨", "Lin ", "臨"][language - 1];
  late final label2 = const ["隧道", "隧道", "Tunnel ", "トンネル"][language - 1];
  late final decimalFirstSix = _tryParseRouteInteger(
    txLine.substring(0, 6),
    10,
  );
  late final routeNumber3 = decimalFirstSix!;
  if (decimalFirstFour == null) {
    if ((hexFirstFour == null) || (routeNumber2 == 0)) {
      return null;
    }
    if (routeNumber2 == 899) {
      return const ["青西快线", "青西快線", "Qingxi Kuaixian", "青西快線"][language - 1];
    }
    if (routeNumber2 == 7111) {
      return "${label}1";
    }
    if (routeNumber2 == 7113) {
      return "${label}3";
    }
    if (routeNumber2 == 880889) {
      return const ["理工大学校园专线", "理工大學校園專線", "QUT Bus", "理工大学バス"][language - 1];
    }
    if (routeNumber2 == 180) {
      return "${label2}6";
    }
    if (routeNumber2 == 181) {
      return "${label2}1";
    }
    return routeNumber2.toString();
  }
  if ((txLine.substring(4, 6) == "00") || (txLine.substring(6, 10) != "0000")) {
    if (routeNumber == 0) {
      return null;
    }
    if (routeNumber == 899) {
      return const ["青西快线", "青西快線", "Qingxi Kuaixian", "青西快線"][language - 1];
    }
    if (routeNumber == 7111) {
      return "${label}1";
    }
    if (routeNumber == 7113) {
      return "${label}3";
    }
    if (routeNumber == 880889) {
      return const ["理工大学校园专线", "理工大學校園專線", "QUT Bus", "理工大学バス"][language - 1];
    }
    if (routeNumber == 180) {
      return "${label2}6";
    }
    if (routeNumber == 181) {
      return "${label2}1";
    }
    return routeNumber.toString();
  }
  if ((decimalFirstSix == null) || (routeNumber3 == 0)) {
    return null;
  }
  if (routeNumber3 == 899) {
    return const ["青西快线", "青西快線", "Qingxi Kuaixian", "青西快線"][language - 1];
  }
  if (routeNumber3 == 7111) {
    return "${label}1";
  }
  if (routeNumber3 == 7113) {
    return "${label}3";
  }
  if (routeNumber3 == 880889) {
    return const ["理工大学校园专线", "理工大學校園專線", "QUT Bus", "理工大学バス"][language - 1];
  }
  if (routeNumber3 == 180) {
    return "${label2}6";
  }
  if (routeNumber3 == 181) {
    return "${label2}1";
  }
  return routeNumber3.toString();
}

// 4540 枣庄市
String? _route4540(String txLine) {
  late final hexSecondByte = _tryParseRouteInteger(txLine.substring(2, 4), 16);
  late final routeNumber = hexSecondByte!;
  if ((hexSecondByte == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 225) {
    return "B1";
  }
  return routeNumber.toString();
}

// 4630 泰安市
String? _route4630(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final lastTwoDigits = routeNumber.remainder(100);
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if ((routeNumber < 501) || (routeNumber >= 600)) {
    return lastTwoDigits.toString();
  }
  return "${const ["游", "遊", "You ", "遊"][language - 1]}$lastTwoDigits";
}

// 4680 德州市
String? _route4680(String txLine, int language) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (!(((routeNumber < 71) || (routeNumber >= 80)))) {
    return "${const ["陵城", "陵城", "Lingcheng ", "陵城"][language - 1]}${routeNumber.remainder(10)}";
  }
  if (routeNumber == 444) {
    return "K1";
  }
  if (routeNumber == 445) {
    return "K2";
  }
  return routeNumber.toString();
}

// 4710 聊城市
String? _route4710(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 204) {
    return "4";
  }
  if (routeNumber == 416) {
    return "16";
  }
  if (!(((routeNumber != 1072) && (routeNumber != 4072)))) {
    return "S7";
  }
  if (routeNumber == 2330) {
    return "330";
  }
  if (!(((routeNumber < 3001) || (routeNumber >= 3007)))) {
    return "G${routeNumber.remainder(10)}";
  }
  if (routeNumber == 5318) {
    return "18";
  }
  if (routeNumber == 7201) {
    return const ["红色之旅", "紅色之旅", "Hong Se Zhi Lu", "紅色之旅"][language - 1];
  }
  return routeNumber.toString();
}

// 4750 菏泽市
String? _route4750(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 3003) {
    return "Y3";
  }
  if (routeNumber == 3007) {
    return "G7";
  }
  if (routeNumber == 3009) {
    return "G9";
  }
  if (routeNumber == 9058) {
    return "K58";
  }
  return routeNumber.toString();
}

// 4770 日照市
String? _route4770(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 4000) {
    return "K1";
  }
  if (routeNumber == 4004) {
    return "K3";
  }
  if (routeNumber == 4014) {
    return "K7";
  }
  return routeNumber.toString();
}

// 4910 郑州市
String? _route4910(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (routeNumber == 297) {
    return "97${const ["快", "快", " Kuai", "快"][language - 1]}";
  }
  if (routeNumber == 407) {
    return "407";
  }
  if (routeNumber == 503) {
    return "403";
  }
  if (routeNumber == 505) {
    return "405";
  }
  if (routeNumber == 719) {
    return "9";
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 2009) {
    return "G9";
  }
  if (routeNumber == 2702) {
    return "2";
  }
  if (routeNumber == 3724) {
    return "904";
  }
  if (routeNumber == 4008) {
    return "408";
  }
  if (routeNumber == 4600) {
    return "600";
  }
  if (routeNumber == 7013) {
    return "13";
  }
  if (routeNumber == 7019) {
    return "B19";
  }
  if (routeNumber == 7023) {
    return "23";
  }
  if (routeNumber == 7076) {
    return "76";
  }
  if (routeNumber == 7165) {
    return "165";
  }
  if (routeNumber == 7901) {
    return "K901";
  }
  if (routeNumber == 8019) {
    return "Y19";
  }
  if (routeNumber == 8023) {
    return "Y23";
  }
  if (routeNumber == 8097) {
    return "G97";
  }
  if (routeNumber == 8115) {
    return "${const ["园博园专线", "園博園專線", "Garden Expo Line ", "園博園専線"][language - 1]}5";
  }
  if (routeNumber == 8152) {
    return "G52";
  }
  if (routeNumber == 8163) {
    return "G63";
  }
  if (routeNumber == 8223) {
    return "G23";
  }
  if (routeNumber == 8600) {
    return "600";
  }
  if (routeNumber == 8919) {
    return "G919";
  }
  if (routeNumber == 9002) {
    return "B2";
  }
  if (routeNumber == 9005) {
    return "B5";
  }
  if (routeNumber == 9012) {
    return "B12";
  }
  if (routeNumber == 9014) {
    return "14";
  }
  if (routeNumber == 9038) {
    return "B38";
  }
  if (routeNumber == 9100) {
    return "B1";
  }
  if (routeNumber == 9103) {
    return "B3";
  }
  if (routeNumber == 9120) {
    return "B20";
  }
  if (routeNumber == 9165) {
    return "65";
  }
  if (routeNumber == 9203) {
    return "203";
  }
  if (routeNumber == 9205) {
    return "Y5";
  }
  if (routeNumber == 9210) {
    return "Y10";
  }
  if (routeNumber == 9301) {
    return "Y1";
  }
  if (routeNumber == 9501) {
    return "B501";
  }
  if (routeNumber == 9502) {
    return "B502";
  }
  return null;
}

// 4930 洛阳市
String? _route4930(String txLine, int language) {
  late final hexFirstByte = _tryParseRouteInteger(txLine.substring(0, 2), 16);
  late final routeNumber = hexFirstByte!;
  late final decimalSlice5to8 = _tryParseRouteInteger(
    txLine.substring(5, 8),
    10,
  );
  late final routeNumber2 = decimalSlice5to8!;
  if (hexFirstByte == null) {
    return null;
  }
  if (routeNumber == 0) {
    if ((decimalSlice5to8 == null) || (routeNumber2 == 0)) {
      return null;
    }
    return routeNumber2.toString();
  }
  if (routeNumber == 41) {
    return "41/V6";
  }
  if (routeNumber == 53) {
    return "53/D1";
  }
  if (routeNumber == 85) {
    return "85/V9";
  }
  if (routeNumber == 161) {
    return "106";
  }
  if (routeNumber == 193) {
    return "V8";
  }
  if (routeNumber == 205) {
    return "205/D3";
  }
  if (routeNumber == 233) {
    return const ["文旅专线", "文旅專線", "Wenlu Zhuanxian", "文旅専線"][language - 1];
  }
  return routeNumber.toString();
}

// 5060 商丘市, 5570 岳阳市, 6320 防城港市
String? _route5060(String txLine) {
  late final decimalSlice1to4 = _tryParseRouteInteger(
    txLine.substring(1, 4),
    10,
  );
  late final routeNumber = decimalSlice1to4!;
  if ((decimalSlice1to4 == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 5110 驻马店市
String? _route5110(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final decimalSecondAndThirdBytes = _tryParseRouteInteger(
    txLine.substring(2, 6),
    10,
  );
  late final routeNumber2 = decimalSecondAndThirdBytes!;
  late final label = const ["泌阳", "泌陽", "Biyang ", "泌陽"][language - 1];
  late final lastTwoDigits = routeNumber2.remainder(100);
  late final label2 = const ["汝南", "汝南", "Runan ", "汝南"][language - 1];
  late final label3 = const ["平舆", "平輿", "Pingyu ", "平輿"][language - 1];
  late final label4 = const ["新蔡", "新蔡", "Xincai ", "新蔡"][language - 1];
  late final label5 = const ["遂平", "遂平", "Suiping ", "遂平"][language - 1];
  late final label6 = const ["确山", "確山", "Queshan ", "確山"][language - 1];
  late final lastTwoDigits2 = routeNumber.remainder(100);
  if (txLine.substring(4, 8) == "0000") {
    if ((decimalFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    if (!(((routeNumber < 1) || (routeNumber >= 100)))) {
      return routeNumber.toString();
    }
    if (!(((routeNumber < 2501) || (routeNumber >= 2600)))) {
      return "Y$lastTwoDigits2";
    }
    if (!(((routeNumber < 1101) || (routeNumber >= 1200)))) {
      return "K$lastTwoDigits2";
    }
    if (routeNumber == 8117) {
      return "H1/H2";
    }
    if (!(((routeNumber < 2001) || (routeNumber >= 2100)))) {
      return "$label6$lastTwoDigits2";
    }
    if (!(((routeNumber < 1001) || (routeNumber >= 1100)))) {
      return "$label5$lastTwoDigits2";
    }
    if (!(((routeNumber < 5101) || (routeNumber >= 5200)))) {
      return "$label4$lastTwoDigits2";
    }
    if (!(((routeNumber < 1601) || (routeNumber >= 1700)))) {
      return "$label3$lastTwoDigits2";
    }
    if (!(((routeNumber < 3001) || (routeNumber >= 3100)))) {
      return "$label2$lastTwoDigits2";
    }
    if ((routeNumber < 7001) || (routeNumber >= 7100)) {
      return null;
    }
    return "$label${(lastTwoDigits2 + 100)}";
  }
  if ((decimalSecondAndThirdBytes == null) || (routeNumber2 == 0)) {
    return null;
  }
  if (!(((routeNumber2 < 1) || (routeNumber2 >= 100)))) {
    return routeNumber2.toString();
  }
  if (!(((routeNumber2 < 2501) || (routeNumber2 >= 2600)))) {
    return "Y$lastTwoDigits";
  }
  if (!(((routeNumber2 < 1101) || (routeNumber2 >= 1200)))) {
    return "K$lastTwoDigits";
  }
  if (routeNumber2 == 8117) {
    return "H1/H2";
  }
  if (!(((routeNumber2 < 2001) || (routeNumber2 >= 2100)))) {
    return "$label6$lastTwoDigits";
  }
  if (!(((routeNumber2 < 1001) || (routeNumber2 >= 1100)))) {
    return "$label5$lastTwoDigits";
  }
  if (!(((routeNumber2 < 5101) || (routeNumber2 >= 5200)))) {
    return "$label4$lastTwoDigits";
  }
  if (!(((routeNumber2 < 1601) || (routeNumber2 >= 1700)))) {
    return "$label3$lastTwoDigits";
  }
  if (!(((routeNumber2 < 3001) || (routeNumber2 >= 3100)))) {
    return "$label2$lastTwoDigits";
  }
  if ((routeNumber2 < 7001) || (routeNumber2 >= 7100)) {
    return null;
  }
  return "$label${(lastTwoDigits + 100)}";
}

// 5130 南阳市
String? _route5130(String txLine) {
  late final hexCode = _tryParseRouteInteger(
    _takeRouteStart(_dropRouteStart(txLine, 0), 2),
    16,
  );
  late final routeNumber = hexCode!;
  late final hexCode2 = _tryParseRouteInteger(
    _takeRouteStart(_dropRouteStart(txLine, 2), 2),
    16,
  );
  late final routeNumber2 = hexCode2!;
  if (txLine.substring(2, 6) == "0000") {
    if ((hexCode == null) || (routeNumber == 0)) {
      return null;
    }
    switch (routeNumber) {
      case 112:
        return "Z1";
      case 113:
        return "Z2";
      case 114:
        return "Z3";
      default:
        return routeNumber.toString();
    }
  }
  if ((hexCode2 == null) || (routeNumber2 == 0)) {
    return null;
  }
  switch (routeNumber2) {
    case 112:
      return "Z1";
    case 113:
      return "Z2";
    case 114:
      return "Z3";
    default:
      return routeNumber2.toString();
  }
}

// 5510 长沙市
String? _route5510(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (!(((routeNumber < 100) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if ((routeNumber < 1001) || (routeNumber >= 2000)) {
    return null;
  }
  return "W${routeNumber.remainder(1000)}";
}

// 5550 邵阳市
String? _route5550(String txLine) {
  switch (txLine.substring(0, 4)) {
    case "006E":
      return "10";
    case "0075":
      return "17";
    case "0083":
      return "31";
    case "008E":
      return "42";
    default:
      return null;
  }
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
String? _route5840(String txLine) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final routeQuotient = (routeNumber ~/ 10);
  if ((hexFirstFour == null) ||
      ((routeNumber.remainder(10) == 0) || (routeQuotient == 0))) {
    return null;
  }
  return routeQuotient.toString();
}

// 5850 珠海市
String? _route5850(String txLine, int language) {
  late final firstByte = txLine.substring(0, 2);
  late final character0 = txLine.codeUnitAt(0);
  late final characterText = String.fromCharCode(character0);
  late final decimalFirstByte = _tryParseRouteInteger(firstByte, 10);
  late final routeNumber = decimalFirstByte!;
  late final secondByte = txLine.substring(2, 4);
  late final groupHash = _javaRouteHash(firstByte);
  late final character1 = txLine.codeUnitAt(1);
  late final groupHash2 = _javaRouteHash(secondByte);
  if (groupHash2 == 1542) {
    if ((secondByte == "06") && (firstByte == "05")) {
      return const [
        "珠海观光巴士",
        "珠海觀光巴士",
        "Zhuhai Tourist Bus",
        "珠海観光バス",
      ][language - 1];
    }
    return null;
  }
  if (groupHash2 == 1544) {
    if (secondByte != "08") {
      return null;
    }
    if (groupHash == 1537) {
      if (firstByte == "01") {
        return const [
          "观光巴士坦洲线",
          "觀光巴士坦洲線",
          "Tourist Bus Tanzhou Line",
          "観光バス坦洲線",
        ][language - 1];
      }
      return null;
    }
    if (groupHash == 1538) {
      if (firstByte == "02") {
        return const [
          "观光巴士井岸线",
          "觀光巴士井岸線",
          "Tourist Bus Jing'an Line",
          "観光バス井岸線",
        ][language - 1];
      }
      return null;
    }
    if (firstByte == "81") {
      return const [
        "万达通口岸巴士",
        "萬達通口岸巴士",
        "Wandatong Port Bus",
        "万達通口岸バス",
      ][language - 1];
    }
    return null;
  }
  switch (groupHash2) {
    case 1537:
      if (secondByte != "01") {
        return null;
      }
      if (decimalFirstByte != null) {
        if (routeNumber == 10) {
          return "10/10A/x10";
        }
        if (routeNumber == 93) {
          return "3A";
        }
        return "$decimalFirstByte/x$firstByte";
      }
      if (character1 != 70) {
        if (character1 == 69) {
          if (!(((character0 < 49) || (character0 >= 56)))) {
            return "L$characterText";
          }
          if (character0 == 56) {
            return "G88";
          }
          return null;
        }
        if (character1 == 66) {
          if ((character0 < 49) || (character0 >= 58)) {
            return null;
          }
          return "826-$characterText";
        }
        if ((character1 != 68) || (character0 != 49)) {
          return null;
        }
        return const [
          "吉大公交总站",
          "吉大公交總站",
          "Jida Bus Terminal",
          "吉大バスターミナル",
        ][language - 1];
      }
      if (groupHash == 1558) {
        if (firstByte == "0F") {
          return "K10";
        }
        return null;
      }
      if (groupHash == 1589) {
        if (firstByte == "1F") {
          return "K1/K11";
        }
        return null;
      }
      if (groupHash == 1620) {
        if (firstByte == "2F") {
          return "K$characterText";
        }
        return null;
      }
      if (groupHash == 1651) {
        if (firstByte == "3F") {
          return "K$characterText";
        }
        return null;
      }
      if (groupHash == 1682) {
        if (firstByte == "4F") {
          return "K$characterText";
        }
        return null;
      }
      if (groupHash == 1713) {
        if (firstByte == "5F") {
          return "K$characterText";
        }
        return null;
      }
      if (groupHash == 1744) {
        if (firstByte == "6F") {
          return "K$characterText";
        }
        return null;
      }
      if (groupHash == 1775) {
        if (firstByte == "7F") {
          return "K$characterText";
        }
        return null;
      }
      if (groupHash == 1806) {
        if (firstByte == "8F") {
          return "K$characterText";
        }
        return null;
      }
      if (firstByte == "9F") {
        return "K$characterText";
      }
      return null;
    case 1538:
      if (!(((secondByte == "02") && (decimalFirstByte != null)))) {
        return null;
      }
      if (routeNumber == 1) {
        return const [
          "金湾通勤专线",
          "金灣通勤專線",
          "Jinwan Commuter Line",
          "金湾通勤専線",
        ][language - 1];
      }
      if (routeNumber == 3) {
        return const [
          "洪湾渔港专线",
          "洪灣漁港專線",
          "Hongwan Fishing Port Line",
          "洪湾漁港専線",
        ][language - 1];
      }
      return "Z$decimalFirstByte/Zx$firstByte";
    case 1539:
      if (secondByte != "03") {
        return null;
      }
      if (character1 != 66) {
        if ((firstByte != "05") && (firstByte != "93")) {
          return null;
        }
        return "B2";
      }
      if (!(((character0 < 49) || (character0 >= 58)))) {
        return "B$characterText";
      }
      if (character0 == 48) {
        return "B20";
      }
      return null;
    default:
      return null;
  }
}

// 6110 南宁市
String? _route6110(String txLine, int language) {
  late final label = const ["城环", "城環", "Chenghuan ", "城環"][language - 1];
  late final trimmedCode = _trimRouteStart(txLine.substring(5, 8), 48);
  late final slice3to5 = txLine.substring(3, 5);
  late final middleFour = txLine.substring(4, 8);
  late final firstFour = txLine.substring(0, 4);
  switch (txLine.substring(3, 8)) {
    case "26001":
      return "${label}1";
    case "26002":
      return "${label}2";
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
      if (_javaRouteHash(slice3to5) == 1629) {
        if (slice3to5 == "30") {
          return "${const ["横县", "橫縣", "Hengxian ", "横県"][language - 1]}$trimmedCode";
        }
        if (trimmedCode == "") {
          return null;
        }
        return trimmedCode;
      }
      switch (slice3to5) {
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
String? _route6140(String txLine, int language, int amountCents) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  late final label = const ["快", "快", "Kuai ", "快"][language - 1];
  late final label2 = const ["区间", "區間", " Qujian", "区間"][language - 1];
  late final lastDigit = routeNumber.remainder(10);
  late final label3 = const [
    "机场快线",
    "機場快線",
    "Airport Express",
    "空港快線",
  ][language - 1];
  late final label4 = const ["柳江", "柳江", "Liujiang ", "柳江"][language - 1];
  late final firstByte = txLine.substring(0, 2);
  late final groupHash = _javaRouteHash(firstByte);
  if (txLine.substring(2, 8) != "000000") {
    if ((hexFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    if (!(((routeNumber < 601) || (routeNumber >= 700)))) {
      return const ["定制公交", "定製公交", "Dingzhi Bus", "定製バス"][language - 1];
    }
    if (!(((routeNumber < 701) || (routeNumber >= 706)))) {
      return "$label4$lastDigit";
    }
    if (routeNumber == 2101) {
      return label3;
    }
    if (!(((routeNumber != 341) && (routeNumber != 3401)))) {
      return const ["阳和专线", "陽和專線", "Yang He Zhuanxian", "陽和専線"][language - 1];
    }
    if (!(((routeNumber < 8001) || (routeNumber >= 8010)))) {
      return "$label$lastDigit";
    }
    if (routeNumber == 8010) {
      return "${label}1$label2";
    }
    if (routeNumber == 8090) {
      return "${label}9$label2";
    }
    if (routeNumber == 9004) {
      return const [
        "市民服务中心大站快线",
        "市民服務中心大站快線",
        "Shimin Fuwu Zhongxin Bus",
        "市民服務中心大站快線",
      ][language - 1];
    }
    if (routeNumber == 9006) {
      return const [
        "旅游集散中心–市民服务中心公交专线",
        "旅遊集散中心–市民服務中心公交專線",
        "Luyou Jisan Zhongxin Bus",
        "旅遊集散中心–市民服務中心公交専線",
      ][language - 1];
    }
    if (routeNumber == 9007) {
      return const [
        "胜利–市民服务中心公交专线",
        "勝利–市民服務中心公交專線",
        "Shengli Bus",
        "勝利–市民服務中心公交専線",
      ][language - 1];
    }
    if (routeNumber == 9008) {
      return const [
        "工人医院总院柳江专线",
        "工人醫院總院柳江專線",
        "Gongren Yiyuan Bus",
        "工人医院総院柳江専線",
      ][language - 1];
    }
    if (routeNumber == 9009) {
      return const [
        "工人医院总院柳石专线",
        "工人醫院總院柳石專線",
        "Gongren Yiyuan Bus",
        "工人医院総院柳石専線",
      ][language - 1];
    }
    if (routeNumber == 9028) {
      return const [
        "人民广场–花岭工业园定制公交",
        "人民廣場–花嶺工業園區定製公交",
        "Renmin Guangchang – Hualing Bus",
        "人民広場–花嶺工業園区バス",
      ][language - 1];
    }
    if (routeNumber == 9029) {
      return const [
        "古亭山–花岭工业园定制公交",
        "古亭山–花嶺工業園區定製公交",
        "Gutingshan – Hualing Bus",
        "古亭山–花嶺工業園区バス",
      ][language - 1];
    }
    if (routeNumber == 9030) {
      return const [
        "西环–花岭工业园定制公交",
        "西環–花嶺工業園區定製公交",
        "Xihuan – Hualing Bus",
        "西環–花嶺工業園区バス",
      ][language - 1];
    }
    return routeNumber.toString();
  }
  if (groupHash == 1536) {
    if (firstByte == "00") {
      return null;
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  if (groupHash == 1553) {
    if (firstByte != "0A") {
      return (_tryParseRouteInteger(firstByte, 16)).toString();
    }
    if (amountCents == -135) {
      return "10";
    }
    if (amountCents == -90) {
      return "522";
    }
    return null;
  }
  if (groupHash == 1572) {
    if (firstByte == "15") {
      return "21/$label3";
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  if (groupHash == 1677) {
    if (firstByte == "4A") {
      return "${label}1$label2";
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  if (groupHash == 1696) {
    if (firstByte == "55") {
      return const ["阳和专线", "陽和專線", "Yang He Zhuanxian", "陽和専線"][language - 1];
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  if (groupHash == 1832) {
    if (firstByte == "9A") {
      return "${label}9$label2";
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  if (groupHash == 2227) {
    if (firstByte == "F9") {
      return "505";
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  if (groupHash == 2240) {
    if (firstByte == "FF") {
      return "511";
    }
    return (_tryParseRouteInteger(firstByte, 16)).toString();
  }
  switch (groupHash) {
    case 1660:
      if (firstByte != "40") {
        return (_tryParseRouteInteger(firstByte, 16)).toString();
      }
      if (amountCents == -180) {
        return "64";
      }
      if (amountCents == -90) {
        return "BRT";
      }
      return null;
    case 1661:
      if (firstByte != "41") {
        return (_tryParseRouteInteger(firstByte, 16)).toString();
      }
      if (amountCents == -180) {
        return "65";
      }
      if (amountCents == -90) {
        return "${label}1";
      }
      return null;
    case 1662:
      if (firstByte == "42") {
        return "${label}2";
      }
      return (_tryParseRouteInteger(firstByte, 16)).toString();
    case 1663:
      if (firstByte != "43") {
        return (_tryParseRouteInteger(firstByte, 16)).toString();
      }
      if (amountCents == -180) {
        return "67";
      }
      if (amountCents == -90) {
        return "${label}3";
      }
      return null;
    default:
      switch (groupHash) {
        case 1665:
          if (firstByte == "45") {
            return "${label}5";
          }
          return (_tryParseRouteInteger(firstByte, 16)).toString();
        case 1666:
          if (firstByte == "46") {
            return "${label}6";
          }
          return (_tryParseRouteInteger(firstByte, 16)).toString();
        case 1667:
          if (firstByte != "47") {
            return (_tryParseRouteInteger(firstByte, 16)).toString();
          }
          if (amountCents == -180) {
            return "71";
          }
          if (amountCents == -90) {
            return "${label}7";
          }
          return null;
        case 1668:
          if (firstByte == "48") {
            return "${label}8";
          }
          return (_tryParseRouteInteger(firstByte, 16)).toString();
        case 1669:
          if (firstByte != "49") {
            return (_tryParseRouteInteger(firstByte, 16)).toString();
          }
          if (amountCents == -180) {
            return "73";
          }
          if (amountCents == -90) {
            return "${label}9";
          }
          return null;
        default:
          switch (groupHash) {
            case 2114:
              if (firstByte == "BD") {
                return "${label4}1";
              }
              return (_tryParseRouteInteger(firstByte, 16)).toString();
            case 2115:
              if (firstByte == "BE") {
                return "${label4}2";
              }
              return (_tryParseRouteInteger(firstByte, 16)).toString();
            case 2116:
              if (firstByte == "BF") {
                return "${label4}3";
              }
              return (_tryParseRouteInteger(firstByte, 16)).toString();
            default:
              switch (groupHash) {
                case 2223:
                  if (firstByte == "F5") {
                    return "501";
                  }
                  return (_tryParseRouteInteger(firstByte, 16)).toString();
                case 2224:
                  if (firstByte == "F6") {
                    return "502";
                  }
                  return (_tryParseRouteInteger(firstByte, 16)).toString();
                case 2225:
                  if (firstByte == "F7") {
                    return "503";
                  }
                  return (_tryParseRouteInteger(firstByte, 16)).toString();
                default:
                  switch (firstByte) {
                    case "FA":
                      return "506";
                    case "FB":
                      return "507";
                    case "FC":
                      return "508";
                    case "FD":
                      return "509";
                    default:
                      return (_tryParseRouteInteger(firstByte, 16)).toString();
                  }
              }
          }
      }
  }
}

// 6410 海口市
String? _route6410(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  late final label = const ["游", "遊", "You ", "遊"][language - 1];
  late final lastTwoDigits = routeNumber.remainder(100);
  late final label2 = const ["机场", "機場", "Airport ", "空港"][language - 1];
  late final label3 = const ["专线", "專線", "Zhuanxian ", "専線"][language - 1];
  late final label4 = const ["快", "快", " Kuai", "快"][language - 1];
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (!(((routeNumber < 1) || (routeNumber >= 300)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 304) {
    return "${label}1";
  }
  if (routeNumber == 327) {
    return "K3";
  }
  if (routeNumber == 328) {
    return "28$label4";
  }
  if (routeNumber == 330) {
    return "K5";
  }
  if (routeNumber == 337) {
    return "37$label4";
  }
  if (routeNumber == 378) {
    return "${label2}1";
  }
  if (routeNumber == 379) {
    return "${label2}2";
  }
  if (routeNumber == 385) {
    return "603";
  }
  if (routeNumber == 393) {
    return "614";
  }
  if (routeNumber == 394) {
    return "615";
  }
  if (routeNumber == 395) {
    return "616";
  }
  if (routeNumber == 396) {
    return "617";
  }
  if (!(((routeNumber < 300) || (routeNumber >= 400)))) {
    return null;
  }
  if (routeNumber == 400) {
    return "${const ["市郊", "市郊", "Shijiao ", "市郊"][language - 1]}2";
  }
  if (routeNumber == 401) {
    return "${label3}3";
  }
  if (routeNumber == 402) {
    return "K2";
  }
  if (routeNumber == 448) {
    return "${label3}2";
  }
  if (routeNumber == 700) {
    return "${label2}3";
  }
  if (routeNumber == 708) {
    return "${label}7";
  }
  if (routeNumber == 723) {
    return "G16";
  }
  if (routeNumber == 724) {
    return "G36";
  }
  if (routeNumber == 726) {
    return "G90";
  }
  if (routeNumber == 729) {
    return "G30";
  }
  if (routeNumber == 731) {
    return "G43";
  }
  if (routeNumber == 732) {
    return "K35";
  }
  if (routeNumber == 733) {
    return "G59";
  }
  if (routeNumber == 736) {
    return "G14";
  }
  if (routeNumber == 737) {
    return "G54";
  }
  if (routeNumber == 739) {
    return "604";
  }
  if (routeNumber == 740) {
    return "612";
  }
  if (routeNumber == 741) {
    return "618";
  }
  if (routeNumber == 742) {
    return "624";
  }
  if (routeNumber == 748) {
    return "G37";
  }
  if (routeNumber == 749) {
    return "G45";
  }
  if (lastTwoDigits == 0) {
    return null;
  }
  return lastTwoDigits.toString();
}

// 6550 自贡市
String? _route6550(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 85) {
    return const [
      "自贡–邓关线",
      "自貢–鄧關線",
      "Zigong–Dengguan Line",
      "自貢–鄧関線",
    ][language - 1];
  }
  if (routeNumber == 101) {
    return const [
      "观灯旅游专线11号线",
      "觀燈旅遊專線11號線",
      "Guandeng Line 11",
      "観灯11号線",
    ][language - 1];
  }
  if (routeNumber == 103) {
    return const [
      "观灯旅游专线6号线",
      "觀燈旅遊專線6號線",
      "Guandeng Line 6",
      "観灯6号線",
    ][language - 1];
  }
  if (routeNumber == 111) {
    return "G1";
  }
  return routeNumber.toString();
}

// 6580 德阳市
String? _route6580(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (routeNumber == 281) {
    return const ["泰山路快线", "泰山路快線", "Taishan Lu Kuaixian", "泰山路快線"][language -
        1];
  }
  if ((routeNumber < 1) || (routeNumber >= 1000)) {
    return null;
  }
  return routeNumber.toString();
}

// 6584 广汉市
String? _route6584(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 1002) {
    return "C2";
  }
  return null;
}

// 6670 眉山市
String? _route6670(String txLine) {
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber = decimalMiddleFour!;
  if ((decimalMiddleFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 1010) {
    return "S101";
  }
  if (routeNumber == 1305) {
    return "XK4";
  }
  if (routeNumber == 1307) {
    return "SK102";
  }
  if (!(((routeNumber != 50) &&
      ((routeNumber < 501) || (routeNumber >= 505))))) {
    return "T$routeNumber";
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if ((routeNumber < 5001) || (routeNumber >= 6000)) {
    return null;
  }
  return "T${routeNumber.remainder(100)}";
}

// 6710 宜宾市, 8730 吴忠市
String? _route6710(String txLine) {
  late final decimalSecondByte = _tryParseRouteInteger(
    txLine.substring(2, 4),
    10,
  );
  late final routeNumber = decimalSecondByte!;
  if ((decimalSecondByte == null) || (routeNumber == 0)) {
    return null;
  }
  return routeNumber.toString();
}

// 6730 南充市
String? _route6730(String txLine) {
  late final slice5to8 = txLine.substring(5, 8);
  if ((txLine.codeUnitAt(4) != 48) || (slice5to8 == "000")) {
    return null;
  }
  return _trimRouteStart(slice5to8, 48);
}

// 6810 康定市
String? _route6810(String txLine, int language) {
  late final label = const ["康定", "康定", "Kangding ", "康定"][language - 1];
  late final decimalMiddleFour = _tryParseRouteInteger(
    txLine.substring(4, 8),
    10,
  );
  late final routeNumber = decimalMiddleFour!;
  if (decimalMiddleFour == null) {
    return null;
  }
  if (routeNumber == 1) {
    return "${label}1";
  }
  if (routeNumber == 2) {
    return "${label}2";
  }
  if (routeNumber == 111) {
    return const [
      "姑咱镇公交/四川民族学院专线",
      "姑咱鎮公交/四川民族學院專線",
      "Guza Bus / Sichuan Minzu College Line",
      "姑咱バス/四川民族学院専線",
    ][language - 1];
  }
  return null;
}

// 6900 重庆市
String? _route6900(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 7801) {
    return "${const ["机场快车", "機場快車", "Airport Bus ", "空港バス"][language - 1]}K01";
  }
  if (routeNumber == 9320) {
    return "T320";
  }
  if (routeNumber == 9912) {
    return "T112";
  }
  if (routeNumber == 9998) {
    return "T198";
  }
  return routeNumber.toString();
}

// 7380 楚雄州
String? _route7380(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if ((routeNumber < 4001) || (routeNumber >= 4010)) {
    return routeNumber.toString();
  }
  return "K${routeNumber.remainder(10)}";
}

// 7710 拉萨市
String? _route7710(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 88) {
    return "L2";
  }
  if (routeNumber == 101) {
    return "5";
  }
  switch (routeNumber) {
    case 83:
      return "K01";
    case 84:
      return "K02";
    case 85:
      return "K03";
    default:
      return routeNumber.toString();
  }
}

// 7904 西咸新区
String? _route7904(String txLine, int language) {
  late final hexFirstFour = _tryParseRouteInteger(txLine.substring(0, 4), 16);
  late final routeNumber = hexFirstFour!;
  if ((hexFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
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
  late final label = const ["高新", "高新", "Gaoxin ", "高新"][language - 1];
  late final label2 = const ["号线", "號線", "", "号線"][language - 1];
  late final label3 = const ["港务", "港務", "Gangwu ", "港務"][language - 1];
  late final label4 = const ["环线", "環線", "Circle Line ", "環状線"][language - 1];
  late final label5 = const ["航天", "航天", "Hangtian ", "航天"][language - 1];
  late final label6 = const ["会展", "會展", "Huizhan ", "会展"][language - 1];
  String? matchGroup1() {
    if (!(((routeNumber != 2101) &&
        ((routeNumber < 2104) || (routeNumber >= 2106))))) {
      return "$label6$lastTwoDigits$label2";
    }
    if (routeNumber == 7001) {
      return "${label6}3$label2";
    }
    if (!(((routeNumber != 2006) && (routeNumber != 2107)))) {
      return "${const ["游", "遊", "You ", "遊"][language - 1]}$lastTwoDigits";
    }
    if (routeNumber == 2108) {
      return "${label}8$label2";
    }
    if (routeNumber == 2201) {
      return "S1";
    }
    if (routeNumber == 4999) {
      return const [
        "长安旅游专线",
        "長安旅遊專線",
        "Chang'an Tourist Line",
        "長安観光専線",
      ][language - 1];
    }
    if (!(((routeNumber < 4001) || (routeNumber >= 5000)))) {
      return (routeNumber.remainder(1000)).toString();
    }
    if (!(((routeNumber < 3001) || (routeNumber >= 3003)))) {
      return "${const ["二环", "二環", "Erhuan ", "二環"][language - 1]}$lastTwoDigits$label2";
    }
    if (routeNumber == 3003) {
      return const ["教育专线", "教育專線", "Jiaoyu Zhuanxian", "教育専線"][language - 1];
    }
    if (routeNumber == 3011) {
      return "S2";
    }
    if (routeNumber == 5001) {
      return "${const ["曲江旅游", "曲江旅遊", "Qujiang Tourist ", "曲江観光"][language - 1]}$label4";
    }
    if (routeNumber == 5002) {
      return "$label5${label4}1$label2";
    }
    if (routeNumber == 5003) {
      return "$label5${label4}2$label2";
    }
    if (routeNumber == 5005) {
      return "S3";
    }
    if (routeNumber == 5006) {
      return "S11";
    }
    if (routeNumber == 5007) {
      return "S16";
    }
    if (routeNumber == 5008) {
      return "S17";
    }
    if (routeNumber == 5009) {
      return "S22";
    }
    if (routeNumber == 6001) {
      return "$label3${label4}1$label2";
    }
    if (routeNumber == 6002) {
      return "$label3${label4}2$label2";
    }
    if (routeNumber == 6009) {
      return "${label}9$label2";
    }
    if (routeNumber == 6014) {
      return "S4";
    }
    if (routeNumber == 6015) {
      return "S14";
    }
    if (routeNumber == 6018) {
      return "S18";
    }
    if (routeNumber == 6023) {
      return "S23";
    }
    if (routeNumber == 7002) {
      return "S5";
    }
    if (routeNumber == 7003) {
      return "S8";
    }
    if (routeNumber == 7004) {
      return "S27";
    }
    if (routeNumber == 8004) {
      return const [
        "西蓝旅游公交专线",
        "西藍旅遊公交專線",
        "Xilan Tourist Bus",
        "西藍観光バス",
      ][language - 1];
    }
    if (routeNumber == 8006) {
      return "S9";
    }
    if (routeNumber == 8007) {
      return "S15";
    }
    if ((routeNumber < 9001) || (routeNumber >= 9010)) {
      return routeNumber.toString();
    }
    return "$label$lastTwoDigits$label2";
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
      if (routeNumber == 1006) {
        return "S6";
      }
      if (routeNumber == 1007) {
        return "S7";
      }
      if (routeNumber == 1020) {
        return "S20";
      }
      if (routeNumber == 1024) {
        return "S24";
      }
      if (!(((routeNumber < 1401) || (routeNumber >= 1405)))) {
        return "${const ["全运", "全運", "Quanyun ", "全運"][language - 1]}$lastTwoDigits$label2";
      }
      if (routeNumber < 3005) {
        if ((routeNumber != 1408) &&
            ((routeNumber < 3009) || (routeNumber >= 3011))) {
          return matchGroup1();
        }
        return "${const ["全运", "全運", "Quanyun ", "全運"][language - 1]}$lastTwoDigits$label2";
      }
      if ((routeNumber >= 3007) &&
          ((routeNumber != 1408) &&
              ((routeNumber < 3009) || (routeNumber >= 3011)))) {
        return matchGroup1();
      }
      return "${const ["全运", "全運", "Quanyun ", "全運"][language - 1]}$lastTwoDigits$label2";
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
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (decimalFirstFour == null) {
    return null;
  }
  if (routeNumber == 33) {
    return const ["教育专线", "教育專線", "Jiaoyu Zhuanxian", "教育専線"][language - 1];
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 2005) {
    return "5${const ["快", "快", " Kuai", "快"][language - 1]}";
  }
  if (!(((routeNumber < 2001) || (routeNumber >= 3000)))) {
    return (routeNumber.remainder(1000)).toString();
  }
  if (routeNumber == 5000) {
    return "${const ["机场巴士", "機場巴士", "Airport Bus ", "空港バス"][language - 1]}3${const ["号线", "號線", "", "号線"][language - 1]}";
  }
  return null;
}

// 8210 兰州市
String? _route8210(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  if (routeNumber == 201) {
    return const ["金城观光线", "金城觀光線", "Jincheng Tourist Line", "金城観光線"][language -
        1];
  }
  if (!(((routeNumber != 330) && (routeNumber != 331)))) {
    return "BRT";
  }
  if (routeNumber == 360) {
    return "K102";
  }
  if (!(((routeNumber < 1) || (routeNumber >= 1000)))) {
    return routeNumber.toString();
  }
  if (routeNumber == 2005) {
    return "Q5";
  }
  if (routeNumber == 3005) {
    return "F5";
  }
  if (routeNumber == 4077) {
    return "Q77";
  }
  if (routeNumber == 8701) {
    return "Q87";
  }
  if ((routeNumber < 8001) || (routeNumber >= 8100)) {
    return null;
  }
  return "${const ["新区", "新區", "Xinqu ", "新区"][language - 1]}${routeNumber.remainder(1000)}";
}

// 8510 西宁市
String? _route8510(String txLine, int language) {
  late final firstFour = txLine.substring(0, 4);
  late final decimalFirstFour = _tryParseRouteInteger(firstFour, 10);
  late final routeNumber = decimalFirstFour!;
  late final hexFirstFour = _tryParseRouteInteger(firstFour, 16);
  late final routeNumber2 = hexFirstFour!;
  if (txLine.substring(8, 12) == "8510") {
    if ((decimalFirstFour == null) || (routeNumber == 0)) {
      return null;
    }
    if (routeNumber == 2001) {
      return "T2";
    }
    switch (routeNumber) {
      case 602:
        return "${const ["游", "遊", "You ", "遊"][language - 1]}2";
      case 603:
        return "K1";
      case 604:
        return "K2";
      case 605:
        return "K3";
      case 606:
        return "K4";
      default:
        return routeNumber.toString();
    }
  }
  if ((hexFirstFour == null) || (routeNumber2 == 0)) {
    return null;
  }
  if (routeNumber2 == 2001) {
    return "T2";
  }
  switch (routeNumber2) {
    case 602:
      return "${const ["游", "遊", "You ", "遊"][language - 1]}2";
    case 603:
      return "K1";
    case 604:
      return "K2";
    case 605:
      return "K3";
    case 606:
      return "K4";
    default:
      return routeNumber2.toString();
  }
}

// 8590 海西州
String? _route8590(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour == null) || (routeNumber == 0)) {
    return null;
  }
  return (routeNumber.remainder(100)).toString();
}

// 8710 银川市
String? _route8710(String txLine, int language) {
  late final decimalSlice1to4 = _tryParseRouteInteger(
    txLine.substring(1, 4),
    10,
  );
  late final routeNumber = decimalSlice1to4!;
  if (_takeRouteStart(txLine, 4) == "B001") {
    return "BRT";
  }
  if ((decimalSlice1to4 == null) || (routeNumber == 0)) {
    return null;
  }
  if ((routeNumber < 901) || (routeNumber >= 910)) {
    return routeNumber.toString();
  }
  return "${const ["游", "遊", "You ", "遊"][language - 1]}${routeNumber.remainder(100)}";
}

// 8810 乌鲁木齐市
String? _route8810(String txLine, int language) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if (!(((decimalFirstFour != null) && (routeNumber != 0)))) {
    return null;
  }
  if (routeNumber == 403) {
    return "S403";
  }
  if (routeNumber == 410) {
    return "S410/420";
  }
  if (routeNumber == 528) {
    return "528A";
  }
  if (routeNumber == 1701) {
    return "S201";
  }
  if (routeNumber == 5303) {
    return "S303";
  }
  if (routeNumber == 5311) {
    return "5301";
  }
  if (routeNumber == 6201) {
    return "62${const ["区间", "區間", " Qujian", "区間"][language - 1]}";
  }
  if (routeNumber == 1617) {
    return "K2";
  }
  if (routeNumber == 1618) {
    return "K3";
  }
  if (routeNumber == 4002) {
    return "S601";
  }
  if (routeNumber == 4003) {
    return "S202";
  }
  if (routeNumber == 5361) {
    return "536A";
  }
  if (routeNumber == 5362) {
    return "536B";
  }
  if (routeNumber == 5401) {
    return "S401";
  }
  if (routeNumber == 5402) {
    return "S402";
  }
  if (routeNumber == 5405) {
    return "S405";
  }
  if (routeNumber == 5406) {
    return "S406";
  }
  if (routeNumber == 5602) {
    return "S602";
  }
  if (routeNumber == 5603) {
    return "S603";
  }
  if (routeNumber == 8301) {
    return "S301";
  }
  if (routeNumber == 8302) {
    return "S302";
  }
  switch (routeNumber) {
    case 5101:
      return "S101";
    case 5102:
      return "S102";
    case 5103:
      return "S103";
    case 5104:
      return "S104";
    default:
      switch (routeNumber) {
        case 5501:
          return "S501";
        case 5502:
          return "S502";
        case 5503:
          return "S503";
        default:
          return routeNumber.toString();
      }
  }
}

// 8840 哈密市, 8940 喀什地区
String? _route8840(String txLine) {
  late final decimalFirstFour = _tryParseRouteInteger(
    txLine.substring(0, 4),
    10,
  );
  late final routeNumber = decimalFirstFour!;
  if ((decimalFirstFour != null) && (routeNumber != 0)) {
    return routeNumber.toString();
  }
  return null;
}
