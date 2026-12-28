import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../features/trips/annual_footprints.dart';
import '../features/trips/trip_filters.dart';

/// First-release letter manuscripts keyed by the selected report year.
const annualLetterYears = {2026};

const annualLetterPullThreshold = 160.0;
const annualLetterPullHint = 88.0;
const annualLetterNicknameLimit = 20;
const annualLetterCardWidth = 1100.0;
const annualLetterCardMinHeight = 1500.0;
const annualLetterCardMaxHeight = 4096.0;
const annualLetterArtHeight = 700.0;
const annualLetterFooterHeight = 270.0;
const annualLetterCardInset = 79.0;
const annualLetterCardContentWidth = 942.0;
const annualLetterCardRadius = 75.0;
const annualLetterNotchRadius = 35.0;
const annualLetterArtViewWidth = 1100.0;
const annualLetterArtViewHeight = 700.0;
const annualLetterArtSourceLeft = 147.0;
const annualLetterArtSourceTop = 157.0;
const annualLetterArtSourceWidth = 796.0;
const annualLetterArtSourceHeight = 420.0;

const annualLetterDayAsset =
    'assets/gallery/annual-letter/TrafArch-03-Shanghai-Transit-Card-Day.svg';
const annualLetterNightAsset =
    'assets/gallery/annual-letter/TrafArch-03-Shanghai-Transit-Card-Night.svg';

const annualLetterBody = <String>[
  'TrafArch软件的诞生，其实目的很纯粹：读卡识途前辈实在是有点年久失修了，想做一个软件自用。于是，几个根本不会flutter的朋友聚集起来，打算用vibe coding的方式造一个软件。于是几天后，在10月的某一天,TrafArch的第一版诞生了。第一版的软件的功能并不完善，而且界面也极其一般。我们本身只是抱着分享的心态在小红书发布了一篇笔记，结果莫名其妙的火了，这给了我们开发无尽的动力。',
  '之后的开发才是无尽的难点————读卡识途的数据库是在是太老了，很多东西年久失修：各地的读卡逻辑千奇百怪，频繁报错。界面细节我们改的焦头烂额，由于没有任何经验，我们只能改完一轮再该一轮。万幸的是，有你们不厌其烦的耐心反馈，也有各位钻石赞助商的慷慨襄助。正是这份信任，让 TrafArch 得以一步步蜕变，愈发完善。同时我们也完成了个体工商户的注册，官网、后台也建立起来了————感谢各位朋友一路的认同和支持',
  '新的一年，TrafArch 仍会地陪在你身旁，随你穿行于一趟又一趟的公共交通之间，默默记录你岁月的步履与变迁。愿你在奔赴远方的路上，亦能忠于内心的风景；祝新的一年，万事顺遂，前路繁花似锦，行至所往皆坦途。',
];

bool annualLetterAvailable(int year, int tripCount) =>
    annualLetterYears.contains(year) && tripCount > 0;

bool annualLetterPlaceholderCity(String label) {
  final text = label.trim();
  return text.isEmpty ||
      RegExp(r'^地区\s+[A-Za-z0-9]+$').hasMatch(text) ||
      RegExp(r'^[A-Za-z0-9:_-]+$').hasMatch(text);
}

class AnnualLetterCity {
  const AnnualLetterCity({
    required this.id,
    required this.label,
    required this.named,
  });

  final String id;
  final String label;
  final bool named;
}

class AnnualLetterSnapshot {
  const AnnualLetterSnapshot({
    required this.year,
    required this.tripCount,
    required this.railCount,
    required this.cities,
    this.coverageNote,
  });

  factory AnnualLetterSnapshot.fromYear(
    AnnualFootprintYear summary, {
    String? coverageNote,
  }) {
    final labels = <String, int>{};
    for (final city in summary.cities) {
      final label = city.place.label.trim();
      if (!annualLetterPlaceholderCity(label)) {
        labels.update(label, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    return AnnualLetterSnapshot(
      year: summary.year,
      tripCount: summary.tripCount,
      railCount: summary.modeCounts[TripModeFilter.rail] ?? 0,
      cities: [
        for (final city in summary.cities)
          AnnualLetterCity(
            id: city.place.id,
            label: _cityDisplayName(city, labels),
            named: !annualLetterPlaceholderCity(city.place.label),
          ),
      ],
      coverageNote: coverageNote,
    );
  }

  final int year;
  final int tripCount;
  final int railCount;
  final List<AnnualLetterCity> cities;
  final String? coverageNote;

  int get cityCount => cities.length;
  List<AnnualLetterCity> get namedCities =>
      cities.where((city) => city.named).toList();
  int get unnamedCityCount => cityCount - namedCities.length;
  bool get hasPartialCityNames => cityCount > 0 && unnamedCityCount > 0;
  bool get usesRegionWording => hasPartialCityNames;
}

String _cityDisplayName(AnnualFootprintRank city, Map<String, int> labels) {
  final label = city.place.label.trim();
  if (annualLetterPlaceholderCity(label)) return label;
  final subtitle = city.place.subtitle?.trim();
  if ((labels[label] ?? 0) > 1 && subtitle != null && subtitle.isNotEmpty) {
    return '$label（$subtitle）';
  }
  return label;
}

String annualLetterOpening(AnnualLetterSnapshot snapshot) {
  final year = snapshot.year;
  final cities = snapshot.cityCount;
  final rail = snapshot.railCount;
  final trips = snapshot.tripCount;
  if (cities == 0) {
    if (rail > 0) {
      return '在 $year 年里，TrafArch 陪伴你乘坐了 $rail 次列车。';
    }
    return '在 $year 年里，TrafArch 为你记录了 $trips 趟乘车行程。';
  }
  final cityPhrase = snapshot.usesRegionWording
      ? '在 $cities 处地区留下了足迹'
      : '走过了 $cities 座城市';
  if (rail > 0) {
    return '在 $year 年里，TrafArch 陪伴你$cityPhrase，乘坐了 $rail 次列车。';
  }
  return '在 $year 年里，TrafArch 陪伴你$cityPhrase，记录了 $trips 趟乘车行程。';
}

String annualLetterFirstParagraph(AnnualLetterSnapshot snapshot) =>
    '我们非常开心你能够下载并使用 TrafArch。${annualLetterOpening(snapshot)}在这一年里，相信你又在路途中有了很多收获，有了属于自己的纪念。';

const annualLetterSalutation = '亲爱的朋友：';
const annualLetterClosing = '此致';
const annualLetterClosingSalute = '敬礼';
const annualLetterSignature = 'TrafArch 团队';
const annualLetterSignatureHonorific = '敬上';

String annualLetterDate(int year) => '$year 年 12 月 31 日';

String annualLetterIndented(String paragraph) => '　　$paragraph';

String annualLetterCardTitle(int year, String nickname) {
  final name = nickname.trim();
  return name.isEmpty ? '我的年度足迹' : '$name的年度足迹';
}

String annualLetterPadCount(int value) =>
    value < 10 ? value.toString().padLeft(2, '0') : '$value';

String annualLetterCardCityLabel(AnnualLetterSnapshot snapshot) =>
    snapshot.usesRegionWording ? '处地区' : '座城市';

String annualLetterCardCitiesHeading(AnnualLetterSnapshot snapshot) =>
    snapshot.usesRegionWording ? '到访地区' : '到访城市';

String annualLetterCitySummary(AnnualLetterSnapshot snapshot) {
  final count = snapshot.cityCount;
  if (count == 0) return '暂未识别到乘车城市';
  if (snapshot.namedCities.isEmpty) {
    return '已记录 $count 处地区，名称待确认';
  }
  if (snapshot.hasPartialCityNames) {
    return '在 $count 处地区留下足迹';
  }
  return '去过 $count 座城市';
}

String annualLetterCityList(
  AnnualLetterSnapshot snapshot, {
  int? visibleNamedLimit,
}) {
  if (snapshot.cityCount == 0) return '';
  final named = snapshot.namedCities;
  if (named.isEmpty) return '';
  final limit = visibleNamedLimit ?? named.length;
  final shown = named.take(limit).map((city) => city.label).toList();
  final omittedNamed = named.length - shown.length;
  final parts = <String>[
    if (shown.isNotEmpty) shown.join('、'),
    if (snapshot.unnamedCityCount > 0)
      '另有 ${snapshot.unnamedCityCount} 处地区名称待确认',
    if (omittedNamed > 0) '另有 $omittedNamed 座城市',
  ];
  return parts.join('\n');
}

String normalizeAnnualLetterNickname(String raw) =>
    raw.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

int annualLetterGraphemeCount(String value) => value.characters.length;

String? annualLetterNicknameError(String raw) {
  final normalized = raw.replaceAll(RegExp(r'[\r\n]+'), ' ');
  if (annualLetterGraphemeCount(normalized.trim()) >
      annualLetterNicknameLimit) {
    return '昵称最多 20 个字符';
  }
  return null;
}

class AnnualLetterCardColors {
  const AnnualLetterCardColors({
    required this.canvas,
    required this.text,
    required this.stat,
    required this.kicker,
    required this.muted,
    required this.rule,
    required this.footer,
    required this.icon,
    required this.iconFill,
    required this.border,
    required this.divider,
  });

  final Color canvas;
  final Color text;
  final Color stat;
  final Color kicker;
  final Color muted;
  final Color rule;
  final Color footer;
  final Color icon;
  final Color iconFill;
  final Color border;
  final Color divider;

  static const day = AnnualLetterCardColors(
    canvas: Color(0xFFFFFFFF),
    text: Color(0xFF203B4D),
    stat: Color(0xFF355F7E),
    kicker: Color(0xFF496F94),
    muted: Color(0xFF627B90),
    rule: Color(0x30456D91),
    footer: Color(0xFFEDF4FA),
    icon: Color(0xFF456D91),
    iconFill: Color(0xFFD8E7F3),
    border: Color(0xFFC8D8E7),
    divider: Color(0xFFAFC3D6),
  );
  static const night = AnnualLetterCardColors(
    canvas: Color(0xFF101822),
    text: Color(0xFFEEF4FC),
    stat: Color(0xFFB7D2F3),
    kicker: Color(0xFFB7D2F3),
    muted: Color(0xFFAAB9C8),
    rule: Color(0x38B7D2F3),
    footer: Color(0xFF172838),
    icon: Color(0xFFB7D2F3),
    iconFill: Color(0xFF294056),
    border: Color(0xFF40566B),
    divider: Color(0xFF566D84),
  );
}

class AnnualLetterCardLayout {
  const AnnualLetterCardLayout({
    required this.height,
    required this.night,
    required this.title,
    required this.cityLines,
    required this.visibleNamedLimit,
  });

  factory AnnualLetterCardLayout.measure({
    required AnnualLetterSnapshot snapshot,
    required String nickname,
    required bool night,
  }) {
    var namedLimit = snapshot.namedCities.length;
    late AnnualLetterCardLayout layout;
    while (true) {
      layout = _layoutOnce(
        snapshot: snapshot,
        nickname: nickname,
        night: night,
        namedLimit: namedLimit,
      );
      if (layout.height <= annualLetterCardMaxHeight || namedLimit == 0) {
        return layout;
      }
      namedLimit--;
    }
  }

  final double height;
  final bool night;
  final String title;
  final List<String> cityLines;
  final int visibleNamedLimit;

  AnnualLetterCardColors get colors =>
      night ? AnnualLetterCardColors.night : AnnualLetterCardColors.day;

  double get dividerY => height - annualLetterFooterHeight;
}

AnnualLetterCardLayout _layoutOnce({
  required AnnualLetterSnapshot snapshot,
  required String nickname,
  required bool night,
  required int namedLimit,
}) {
  final colors = night
      ? AnnualLetterCardColors.night
      : AnnualLetterCardColors.day;
  final title = annualLetterCardTitle(snapshot.year, nickname);
  final kickerStyle = TextStyle(
    color: colors.kicker,
    fontSize: 32,
    height: 1.3,
    fontWeight: FontWeight.w600,
  );
  final yearStyle = TextStyle(
    color: colors.muted,
    fontSize: 38,
    height: 1.2,
    letterSpacing: 3,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
  final titleStyle = TextStyle(
    color: colors.text,
    fontSize: 60,
    height: 1.24,
    fontWeight: FontWeight.w600,
    fontFamily: 'serif',
    letterSpacing: -2,
  );
  final cityStyle = TextStyle(
    color: colors.text,
    fontSize: 37,
    height: 1.4,
    fontFamily: 'serif',
  );
  final headingStyle = TextStyle(
    color: colors.muted,
    fontSize: 28,
    height: 1.3,
    fontWeight: FontWeight.w500,
    letterSpacing: 2,
  );
  final noteStyle = TextStyle(color: colors.muted, fontSize: 28, height: 1.35);
  final cityLines = _cardCityLines(snapshot, namedLimit, cityStyle);
  final yearWidth = _textWidth('${snapshot.year}', yearStyle);
  var content = 35.0;
  content += _textHeight('年度乘车纪念', kickerStyle, annualLetterCardContentWidth);
  content += 12.0;
  content += math.max(
    _textHeight(
      title,
      titleStyle,
      annualLetterCardContentWidth - yearWidth - 24,
    ),
    _textHeight('${snapshot.year}', yearStyle, annualLetterCardContentWidth),
  );
  content += 29.0 + 2.0 + 25.0 + 138.0;
  content += _textHeight(
    annualLetterCardCitiesHeading(snapshot),
    headingStyle,
    annualLetterCardContentWidth,
  );
  content += 12.0;
  for (final line in cityLines) {
    content += _textHeight(line, cityStyle, annualLetterCardContentWidth);
  }
  final note = snapshot.coverageNote;
  if (note != null && note.isNotEmpty) {
    content +=
        16.0 + _textHeight(note, noteStyle, annualLetterCardContentWidth);
  }
  content += 22.0;
  final minContent =
      annualLetterCardMinHeight -
      annualLetterArtHeight -
      annualLetterFooterHeight;
  if (content < minContent) content = minContent;
  final height = annualLetterArtHeight + content + annualLetterFooterHeight;
  return AnnualLetterCardLayout(
    height: height,
    night: night,
    title: title,
    cityLines: cityLines,
    visibleNamedLimit: namedLimit,
  );
}

List<String> _cardCityLines(
  AnnualLetterSnapshot snapshot,
  int namedLimit,
  TextStyle style,
) {
  if (snapshot.cityCount == 0) {
    return [annualLetterCitySummary(snapshot)];
  }
  final named = snapshot.namedCities;
  if (named.isEmpty) {
    return [annualLetterCitySummary(snapshot)];
  }
  final shown = named.take(namedLimit).map((city) => city.label).toList();
  final omittedNamed = named.length - shown.length;
  final lines = _wrapCityLines(shown.join('\u3000'), style, '\u3000');
  if (snapshot.unnamedCityCount > 0) {
    lines.add('另有 ${snapshot.unnamedCityCount} 处地区名称待确认');
  }
  if (omittedNamed > 0) {
    lines.add('另有 $omittedNamed 座城市');
  }
  return lines;
}

double _textHeight(String text, TextStyle style, double width) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: width);
  final height = painter.height;
  painter.dispose();
  return height;
}

double _textWidth(String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

List<String> _wrapCityLines(String text, TextStyle style, String separator) {
  final lines = <String>[];
  for (final paragraph in text.split('\n')) {
    if (paragraph.startsWith('另有 ')) {
      lines.add(paragraph);
      continue;
    }
    final cities = paragraph.split(separator);
    var current = '';
    for (final city in cities) {
      final candidate = current.isEmpty ? city : '$current$separator$city';
      final painter = TextPainter(
        text: TextSpan(text: candidate, style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      final fits = painter.width <= annualLetterCardContentWidth;
      painter.dispose();
      if (fits) {
        current = candidate;
        continue;
      }
      if (current.isNotEmpty) lines.add(current);
      final cityPainter = TextPainter(
        text: TextSpan(text: city, style: style),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: annualLetterCardContentWidth);
      if (cityPainter.width <= annualLetterCardContentWidth &&
          cityPainter.computeLineMetrics().length == 1) {
        current = city;
      } else {
        lines.addAll(_splitLongName(city, style));
        current = '';
      }
      cityPainter.dispose();
    }
    if (current.isNotEmpty) lines.add(current);
  }
  return lines;
}

List<String> _splitLongName(String name, TextStyle style) {
  final lines = <String>[];
  var current = '';
  for (final grapheme in name.characters) {
    final candidate = '$current$grapheme';
    final painter = TextPainter(
      text: TextSpan(text: candidate, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final fits = painter.width <= annualLetterCardContentWidth;
    painter.dispose();
    if (!fits && current.isNotEmpty) {
      lines.add(current);
      current = grapheme;
    } else {
      current = candidate;
    }
  }
  if (current.isNotEmpty) lines.add(current);
  return lines;
}

String annualLetterFileName(int year, {required bool night}) =>
    'TrafArch-$year-${night ? 'Night' : 'Day'}.png';

String annualLetterSemantics(AnnualLetterSnapshot snapshot, String nickname) {
  final cities = annualLetterCitySummary(snapshot);
  final list = annualLetterCityList(snapshot);
  return [
    annualLetterCardTitle(snapshot.year, nickname),
    '${snapshot.year}',
    cities,
    if (list.isNotEmpty) list.replaceAll('\n', '，'),
    '乘坐列车 ${snapshot.railCount} 次',
    if (snapshot.coverageNote != null) snapshot.coverageNote!,
  ].join('。');
}
