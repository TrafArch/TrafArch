import 'package:flutter/widgets.dart';

import '../features/trips/annual_footprints.dart';
import '../features/trips/trip_filters.dart';

/// First-release letter manuscripts keyed by the selected report year.
const annualLetterYears = {2026};

const annualLetterPullThreshold = 160.0;
const annualLetterPullHint = 88.0;
const annualLetterNicknameLimit = 20;
const annualLetterCardWidth = 1100.0;
const annualLetterCardMinHeight = 1400.0;
const annualLetterCardMaxHeight = 4096.0;
const annualLetterArtHeight = 700.0;
const annualLetterCardInset = 105.0;
const annualLetterCardContentWidth = 880.0;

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
  return name.isEmpty ? '我的 $year 年度足迹' : '$name的 $year 年度足迹';
}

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
  });

  final Color canvas;
  final Color text;
  final Color stat;

  static const day = AnnualLetterCardColors(
    canvas: Color(0xFFF6F9FC),
    text: Color(0xFF203B4D),
    stat: Color(0xFF355F7E),
  );
  static const night = AnnualLetterCardColors(
    canvas: Color(0xFF101822),
    text: Color(0xFFEEF4FC),
    stat: Color(0xFFB7D2F3),
  );
}

class AnnualLetterCardBlock {
  const AnnualLetterCardBlock({
    required this.text,
    required this.top,
    required this.style,
    this.align = TextAlign.left,
    this.spans,
  });

  final String text;
  final double top;
  final TextStyle style;
  final TextAlign align;
  final List<InlineSpan>? spans;
}

class AnnualLetterCardLayout {
  const AnnualLetterCardLayout({
    required this.height,
    required this.night,
    required this.title,
    required this.blocks,
    required this.visibleNamedLimit,
  });

  factory AnnualLetterCardLayout.measure({
    required AnnualLetterSnapshot snapshot,
    required String nickname,
    required bool night,
  }) {
    final colors = night
        ? AnnualLetterCardColors.night
        : AnnualLetterCardColors.day;
    final titleStyle = TextStyle(
      color: colors.text,
      fontSize: 60,
      height: 82 / 60,
      fontWeight: FontWeight.w600,
    );
    final summaryStyle = TextStyle(
      color: colors.text,
      fontSize: 46,
      height: 64 / 46,
    );
    final listStyle = TextStyle(
      color: colors.text,
      fontSize: 44,
      height: 66 / 44,
    );
    final railLabelStyle = TextStyle(
      color: colors.text,
      fontSize: 48,
      height: 1,
    );
    final railValueStyle = TextStyle(
      color: colors.stat,
      fontSize: 84,
      height: 1,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final footerStyle = TextStyle(
      color: colors.text,
      fontSize: 36,
      height: 50 / 36,
    );

    var namedLimit = snapshot.namedCities.length;
    late AnnualLetterCardLayout layout;
    while (true) {
      layout = _layoutOnce(
        snapshot: snapshot,
        nickname: nickname,
        night: night,
        namedLimit: namedLimit,
        titleStyle: titleStyle,
        summaryStyle: summaryStyle,
        listStyle: listStyle,
        railLabelStyle: railLabelStyle,
        railValueStyle: railValueStyle,
        footerStyle: footerStyle,
        colors: colors,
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
  final List<AnnualLetterCardBlock> blocks;
  final int visibleNamedLimit;
}

AnnualLetterCardLayout _layoutOnce({
  required AnnualLetterSnapshot snapshot,
  required String nickname,
  required bool night,
  required int namedLimit,
  required TextStyle titleStyle,
  required TextStyle summaryStyle,
  required TextStyle listStyle,
  required TextStyle railLabelStyle,
  required TextStyle railValueStyle,
  required TextStyle footerStyle,
  required AnnualLetterCardColors colors,
}) {
  final title = annualLetterCardTitle(snapshot.year, nickname);
  final blocks = <AnnualLetterCardBlock>[];
  var y = annualLetterArtHeight;

  double addText(
    String text,
    TextStyle style, {
    TextAlign align = TextAlign.left,
    List<InlineSpan>? spans,
    double width = annualLetterCardContentWidth,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: spans == null ? text : null,
        style: style,
        children: spans,
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width);
    blocks.add(
      AnnualLetterCardBlock(
        text: text,
        top: y,
        style: style,
        align: align,
        spans: spans,
      ),
    );
    final height = painter.height;
    painter.dispose();
    return height;
  }

  y += addText(title, titleStyle);
  y += 48;
  y += addText(annualLetterCitySummary(snapshot), summaryStyle);

  final list = annualLetterCityList(snapshot, visibleNamedLimit: namedLimit);
  if (list.isNotEmpty) {
    y += 12;
    for (final line in _wrapCityLines(list, listStyle)) {
      y += addText(line, listStyle);
    }
  }

  y += 48;
  final railPainter = TextPainter(
    text: TextSpan(
      style: railLabelStyle,
      children: [
        const TextSpan(text: '乘坐列车 '),
        TextSpan(text: '${snapshot.railCount}', style: railValueStyle),
        const TextSpan(text: ' 次'),
      ],
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: annualLetterCardContentWidth);
  blocks.add(
    AnnualLetterCardBlock(
      text: '乘坐列车 ${snapshot.railCount} 次',
      top: y,
      style: railLabelStyle,
      spans: [
        const TextSpan(text: '乘坐列车 '),
        TextSpan(text: '${snapshot.railCount}', style: railValueStyle),
        const TextSpan(text: ' 次'),
      ],
    ),
  );
  y += railPainter.height;
  railPainter.dispose();

  y += 56;
  final note = snapshot.coverageNote;
  if (note != null && note.isNotEmpty) {
    final noteHeight = addText(note, footerStyle);
    final brandHeight = addText(
      'TrafArch',
      footerStyle,
      align: TextAlign.right,
    );
    y += noteHeight > brandHeight ? noteHeight : brandHeight;
  } else {
    y += addText('TrafArch', footerStyle, align: TextAlign.right);
  }
  y += 72;
  final height = y < annualLetterCardMinHeight ? annualLetterCardMinHeight : y;
  return AnnualLetterCardLayout(
    height: height,
    night: night,
    title: title,
    blocks: blocks,
    visibleNamedLimit: namedLimit,
  );
}

List<String> _wrapCityLines(String text, TextStyle style) {
  final lines = <String>[];
  for (final paragraph in text.split('\n')) {
    if (paragraph.startsWith('另有 ')) {
      lines.add(paragraph);
      continue;
    }
    final cities = paragraph.split('、');
    var current = '';
    for (final city in cities) {
      final candidate = current.isEmpty ? city : '$current、$city';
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
    cities,
    if (list.isNotEmpty) list.replaceAll('\n', '，'),
    '乘坐列车 ${snapshot.railCount} 次',
    if (snapshot.coverageNote != null) snapshot.coverageNote!,
  ].join('。');
}
