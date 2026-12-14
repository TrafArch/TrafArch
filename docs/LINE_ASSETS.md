# 线路、站码与图标怎么查

[交通卡资料目录](transit-data/README.md) · [分城市线路索引](transit-data/README.md#线路与图标) · [城市地铁标志](transit-data/lines/metro.md) · [卡片品牌标志](../assets/gallery/BRAND_SOURCES.md)

## 从卡内记录查到图标

1. 在[资料目录](transit-data/README.md)找到协议和地区码。按完整原码、来源字段、交通类型核对城市表，保留前导零和所有候选。线路索引第一张表统计原始记录，含兼容副本、空线路和占位，不宜直接当作车站数。
2. 确定乘车城市和线路后，查该城市的第二张表。CU 地区码只在选取展示素材时按 [cuToTu](../third_party/railmapgen_palette/tu_colors.json) 映射到 TU 目录。例如深圳 CU `5180` 使用 `5840` 的图标，查原始交易仍用 CU。
3. 核对展示键和别名。编号线路会归一化，文件名按 [icons.json](../assets/Line_Icon/icons.json) 明确登记。深色主题优先使用已打包的同名 `_black.svg`，缺失或加载失败时回到常规 SVG。
4. 没有 SVG 时，行程可用明确色号、上海 1 号线专用配色、[离线 RMG Palette](../third_party/railmapgen_palette/README.md) 或通用徽章。应用内知识库保留原线路文字。表中列出的 RMG 色号为城市的确定映射，运行时还可用唯一线路名查色。

[素材选择代码](../lib/gallery/gallery_rail_line_catalog.dart) · [行程标识组件](../lib/gallery/gallery_rail_line_badge.dart) · [素材回归样例](../test/rail_line_assets_test.dart)

## 补录站码的依据

| 资料 | 回答时要保留的区别 |
| --- | --- |
| [福州 TU 3910](transit-data/tu/region-32.md) | 6 号线东调段补入 5 站。滨海中央商务区 `39100648`、十八孔闸 `39100651` 来自补录时提供的站码。万沙·三中滨海 `39100647`、沙尾 `39100649`、文武砂·国际学校 `39100650` 按站序推算。滨海快线的滨海中央商务区另有 `39101543`。 |
| [厦门 TU 3930](transit-data/tu/region-10.md) | 4 号线收录 12 条，洪坑 `39300408` 是补录依据，其余 11 个站码按站序推算。3 号线洪坑为 `39300315`。6 号线以官任 `39300618` 为依据按站序推算。即使表中为 `medium` 或 `native`，也应注明推算来源。BRT 的 45 条记录单独查询。 |
| [成都 TU 6510](transit-data/tu/region-23.md) | 2 号线龙泉驿同时收录 `65100252`、`65100259`。13 号线保留长短两种编码。成都 CU 为 `6100`，独立公交资料另有 [6510 表](transit-data/bus/6510.md)。 |
| [北京 TU 1000](transit-data/tu/region-6.md) | 城市副中心线 `1000550016` 的库内名称为「铁路」。请照录原名，避免推测具体站名。 |

补录经过见 [11 月 24 日](../CHANGELOG.md#2026-11-24)、[11 月 29 日](../CHANGELOG.md#2026-11-29)和 [12 月 1 日](../CHANGELOG.md#2026-12-01)。以上只描述项目收录的资料。开通情况、实际票价、运营时间和实卡验证均需另外核实。

## 线路 SVG 的更新记录

| 日期与依据 | 影响范围 |
| --- | --- |
| [2026-12-14 · d6e3ad9](https://github.com/TrafArch/TrafArch/commit/d6e3ad9) | 重绘[广州](transit-data/lines/5810.md)、[深圳](transit-data/lines/5840.md)地铁图标，补齐深圳 4、6、10 号线。新增[佛山](transit-data/lines/5880.md) 2、3 号线和[东莞](transit-data/lines/6020.md) 1、2 号线。 |
| [2026-12-13 · 671122b](https://github.com/TrafArch/TrafArch/commit/671122b) | 重绘[北京](transit-data/lines/1000.md)、[厦门](transit-data/lines/3930.md)地铁图标，调整[福州](transit-data/lines/3910.md)文件命名。新增南京、无锡、徐州、常州、南通、杭州、宁波、温州、绍兴、金华、台州、芜湖、滁州、成都。 |
| [2026-11-29 · 52a0cc3](https://github.com/TrafArch/TrafArch/commit/52a0cc3) | 厦门 BRT 跟随线路名匹配 `3930_Line_21.svg`。 |
| [2026-11-28](../CHANGELOG.md#2026-11-28) | 接入[天津](transit-data/lines/1121.md)、广东城际及深圳线路，应用内知识库与行程开始共用线路 SVG。 |
| [2026-11-27](../CHANGELOG.md#2026-11-27) | [上海](transit-data/lines/2900.md)、[苏州](transit-data/lines/3050.md)有常规与深色版。上海磁浮线、浦江线和机场联络线沿用常规素材。 |
| [2026-11-26](../CHANGELOG.md#2026-11-26) · [2026-11-25](../CHANGELOG.md#2026-11-25) | 北京、福州、厦门、广州开始使用本地线路 SVG，并接入离线线路色号。 |

[知识库设计规范](design/adaptive/11-knowledge-base.md)把线路徽标称为「官方线路标识」。讨论素材来源时，还要区分图案与具体文件。北京、厦门、广州、深圳的重绘记录见上表。其他文件若没有明确来源，可以说明项目收录的版本和路径，不能据外形认定 SVG 由运营方直接提供或授权。卡面上的交通联合、八达通等品牌请查[品牌来源](../assets/gallery/BRAND_SOURCES.md)，行程标题中的城市标志按[乘车城市](../lib/features/trips/journey_transport_icon.dart)选择。

## 容易混淆的映射

- [南京 S4 线](transit-data/lines/3010.md)接受「S4号线」「S4/宁滁线」「宁滁线」，共用[滁州宁滁线](../assets/Line_Icon/3750/3750_Line_0E.svg)。南京 3 号线使用 `3010_Line_07.svg`，不能按文件尾号猜线路。
- [佛山广佛线](transit-data/lines/5880.md)共用[广州素材](../assets/Line_Icon/5810/5810_Line_60.svg)。广州「新白广城际」使用「穗深城际」展示键，原线路名称仍分别保留。
- [厦门 9 号线](transit-data/lines/3930.md)已登记 SVG。当前 TU 厦门城市表未列出该线站点，图标不能用来补站码。
- [福州滨海快线](transit-data/lines/3910.md)也接受 `F1`、`F1线`。图标文件名中的 `F1` 与卡内站码 `39101543` 各自独立。

## 更新资料

新增 SVG 时同步登记 `icons.json` 和 [pubspec.yaml](../pubspec.yaml) 的资源目录。修改图形但沿用原路径时，生成器也会刷新内容摘要。城市地铁标志的对应关系读取自 `JourneyTransportIcon`。为新增品牌补充来源，为重绘和站码推算保留相应依据。

```sh
python -X utf8 dev/gallery/normalize_rail_line_svgs.py --check
flutter test test/rail_line_assets_test.dart test/metro_journey_icon_test.dart
python -X utf8 .cnb/transit_knowledge.py
python -X utf8 .cnb/transit_knowledge.py --check
```

同步提交资料、生成的 Markdown 和来源说明。[CNB 索引维护](CNB.md#更新-transit-知识库) · [城市库离线发布](CITY_DATABASE_UPDATE.md)
