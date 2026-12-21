![TrafArch 横幅](assets/TrafArch-Banner-3x1-light.svg)

[简体中文](README.md) · [English](README_EN.md)

[![Last Commit](https://img.shields.io/github/last-commit/TrafArch/TrafArch?style=for-the-badge&label=Last%20Commit&logo=git&logoColor=white&labelColor=1E293B&color=2563EB)](https://github.com/TrafArch/TrafArch/commits/main)
[![Tech Stack Flutter](https://img.shields.io/badge/Tech%20Stack-Flutter-027DFD?style=for-the-badge&labelColor=1E293B&logo=flutter&logoColor=white)](https://flutter.dev)
[![源码许可 MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-3D5A80?style=for-the-badge&labelColor=1E293B)](LICENSE)
[![从CNB下载](https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD-Android%20%E7%89%88-15803D?style=for-the-badge&labelColor=1E293B&logo=android&logoColor=white)](https://cnb.cool/TrafArch/TrafArch/-/releases/latest)
[![GitHub Releases](https://img.shields.io/badge/GitHub-Releases-181717?style=for-the-badge&labelColor=57606A&logo=github&logoColor=white)](https://github.com/TrafArch/TrafArch/releases)
[![卡片支持范围](https://img.shields.io/badge/%E5%8D%A1%E7%89%87%E6%94%AF%E6%8C%81%E8%8C%83%E5%9B%B4-3D5A80?style=for-the-badge)](SUPPORTEDCARDS.md)
[![更新记录](https://img.shields.io/badge/%E6%9B%B4%E6%96%B0%E8%AE%B0%E5%BD%95-CHANGELOG-3D5A80?style=for-the-badge&labelColor=1E293B)](CHANGELOG.md)
[![开发文档](https://img.shields.io/badge/%E5%BC%80%E5%8F%91%E6%96%87%E6%A1%A3-docs-3D5A80?style=for-the-badge&labelColor=1E293B)](docs/README.md)

# TrafArch

**上次从哪一站上车，在哪一站下车，扣了多少钱？**

在首页点「开始读取」，把交通卡贴近 Android 手机。TrafArch 会读取卡片开放的余额和交易记录，再结合已下载到本机的线路、站点资料，把零散的刷卡记录整理成行程。把读到的内容存进卡包，日后就能翻看历史、统计消费，或者导出自己的出行数据。

> [!IMPORTANT]
> TrafArch 2.x 目前处于 **Beta** 阶段，仍在持续打磨，使用中可能会遇到一些问题，欢迎反馈。

> [!NOTE]
> 需要 Android 8.0 或更高版本。读取实体卡需要手机支持并开启 NFC，八达通、Suica 等部分卡片还需要 NFC-F。TrafArch 只读取和展示卡片信息，不提供充值、支付、写卡或刷手机过闸功能。

## 下载安装

<a href="https://cnb.cool/TrafArch/TrafArch/-/releases/latest"><img src=".github/assets/cnb-release-qr.png" width="147" height="147" alt="用手机扫码打开 TrafArch 在 CNB 的最新发布页"></a>

用手机扫描上方二维码，或打开 [CNB 最新发布页](https://cnb.cool/TrafArch/TrafArch/-/releases/latest)，按设备选择对应版本（拿不准时选 `Universal` 通用包）。也可以到 [GitHub Releases](https://github.com/TrafArch/TrafArch/releases) 下载。四个安装包共用一份 [SHA256 校验清单](docs/CNB.md#现场安装)。

首次安装带有应用内更新功能的版本后，每次冷启动都会检查 CNB 新版本。也可以在「设置 → 关于 TrafArch → 检查更新」手动刷新。确认后才下载推荐的安装包，也可以切换到通用包。校验通过后点击「安装」，按 Android 提示授权并确认覆盖安装。出现签名冲突时请保留旧应用和卡包，核对来源后再继续。

## 功能

### 读卡与行程

| 想做什么 | 去哪里 |
| --- | --- |
| 读卡 | 「首页」贴近卡片，读取余额和最近行程；上海交通卡、八达通等卡片是否计入可透支额度，可在设置中分别调整。 |
| 扫码 | 在「首页」从相册导入符合 JT/T 1179 的交通一卡通乘车码图片，查看解析出的字段。 |
| 看行程 | 「行程」按日期整理每一次出行，能相互核实的进出站会合并成一张票据。 |
| 管卡片 | 「卡包」查看单张卡的花销、行程、卡种等信息。 |
| 看原始明细 | 「专家」查看卡片应用、交易明细、终端编号及原始响应。 |
| 查线路站点 | 交通资料下载后，可在应用内「知识库」按城市、线路、站名或完整编码查找。 |

### 支持的卡片

一张实体卡里可能同时存在交通联合（TU）、城市一卡通（CU）和地方钱包，TrafArch 会按应用分别读取，保留各自的币种和来源。比如八达通全国通，港币钱包和交通联合侧的人民币金额会分开显示。除通用标准外，项目还适配了部分北京、岭南通、深圳通、武汉通、天府通、苏州、澳门通、Suica 等本地产品。

能读到哪些字段，取决于卡片版本、手机能力和当次通信情况，详见[卡片支持范围](SUPPORTEDCARDS.md)。

### 备份、换机与导出

在「设置 → 数据与备份」中导入或导出卡片记录，也可以在单张卡片的详情里单独导出。

| 用途 | 选择与结果 |
| --- | --- |
| 换机或保留完整历史 | 选择「完整备份」生成 TrafArch JSON，导入时先核对预览再确认合并。备份包含原始读卡资料，请妥善保管。 |
| 整理自己的通勤表 | 选择「按字段导出」，只勾选需要的日期、线路、站点、金额或币种。重新导入时按独立记录保存，未导出的信息无法恢复。[示例 JSON](docs/examples/trafarch-records.example.json) · [字段说明](docs/JSON_ARCHIVE_FORMAT.md) |
| 迁入 TU-Reader 行旅录 | 在「导入卡片记录」中选择行旅录数据库，检查来源卡片和匹配结果，再确认导入。 |

> [!NOTE]
> 单个 JSON 文件上限为 32 MiB，超出时可按卡片分别导出。**覆盖安装失败时请先备份，避免直接卸载**——不同签名或较低的 Android 版本码都可能导致安装失败。应用包名为 `com.kajolno.TrafArch`。

## 常见问题

**为什么记录数、票据数和乘车次数对不上？**

卡内的扣款流水和乘车过程可能各自只保留最近若干条。一趟地铁可能同时留下进站、出站和钱包扣款，三条记录对应一张票据。多次贴卡时，卡包会合并有充分依据的重复记录。如果只读到进站记录，可能是出站信息没读到或已被覆盖，不能据此判断还在乘车。

**为什么有些站名只显示线路、原码或「未知」？**

站名依赖乘车地点和原始编码。资料缺失，或者同一个编码有多个候选时，就只显示线路、原码或「未知」。

**余额为什么可能和扣款对不上？记录会不会丢？**

卡内记录的余额可能是扣款前的数值，只有依据充分时才会另列行程后余额。建议定期保存：卡内被覆盖、又从未保存过的记录无法补回。

## 隐私与反馈

### 隐私
- **检查更新。** 同意使用协议后，冷启动和手动检查会向 CNB 请求公开版本清单。选包、版本比较和校验均在本机完成。CNB 和下载节点能看到常规网络连接信息及所请求的文件名。更新请求不携带卡号、行程、日志或设备标识。
- **数据留在本机。** 读卡、二维码解析和站点匹配都在本机完成，卡包与诊断日志保存在本机，导出文件由你选择保存位置。相机扫码需要相机权限。
- **首次使用协议。** 首次打开需确认[最终用户许可协议](https://www.trafarch.top/eula.html)和[隐私政策](https://www.trafarch.top/privacy.html)。Firebase 分析可随时在「设置 → 隐私」中修改。

### 问题反馈

- **读不到卡或想反馈问题。** 手机没有反应时，先检查 NFC 开关，移开其他卡片和金属配件，再换个位置贴卡重试。反馈可通过「设置 → 帮助与支持 → 问题反馈」、[反馈问卷](https://trafarch.feishu.cn/share/base/form/shrcniZ6QaPgqGazU1bpdmZyNPh)或[邮件](mailto:support@trafarch.top)，请尽量附上手机型号、Android 版本、应用版本与构建号、卡种和复现步骤。
- **需要诊断日志时。** 在「设置 → 日志」开启「记录运行日志」，复现一次后关闭，再到「诊断日志」选择对应会话。**完整日志、卡面、二维码和备份可能包含卡号、UID、交易及行程等敏感信息**，分享前请先检查和脱敏，不要把原始文件直接发到公开 Issue、群聊或 NPC 对话。

## 开发与贡献

可从[技术栈与项目实现](docs/TECH_STACK.md)了解各模块，或按[选卡 APDU 与读卡流程](docs/APDU.md)追踪一次读取。在 [CNB 仓库](https://cnb.cool/TrafArch/TrafArch)也可以向项目助手 `transit` 询问实现细节。

应用入口在 [lib/main.dart](lib/main.dart)。界面、协议解析与档案由 Flutter 和 Dart 负责，Android 侧的 NFC 通信等平台能力由 Kotlin 实现。适配新卡种时，请在逐应用探测入口补充回归测试，提供合成或脱敏样例，并注明哪些结论已经过实体卡验证。

从干净的检出目录即可构建和测试。TU、CU、视觉资料（线路图标、色号、地铁 Logo）和 TU 公交库由应用自行下载，仓库不存放这四类资料和发布清单。Suica 站名库仍随应用提供。[交通资料更新与离线使用](docs/CITY_DATABASE_UPDATE.md)

当前 [CNB 构建环境](.cnb/android.Dockerfile)使用 Flutter 3.47.6、Dart 3.13.5 和 JDK 17。项目文档与发布脚本的检查使用 Python 3.12。在仓库根目录运行以下检查不会生成安装包。

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
python -X utf8 -m unittest discover -s .cnb
```

- [架构与模块](docs/ARCHITECTURE.md) · [NFC 会话契约](docs/NATIVE_SESSION_CONTRACT.md) · [2.x 设计](design.md) · [档案迁移](docs/MIGRATION.md)
- [城市资料更新](docs/CITY_DATABASE_UPDATE.md) · [线路图标与来源](docs/LINE_ASSETS.md) · [CNB 发布与 transit 维护](docs/CNB.md) · [项目协作约束](AGENTS.md)

## 许可证

除另有说明外，TrafArch 的自有源代码、测试和构建脚本采用 [Mozilla Public License 2.0（MPL-2.0）](LICENSE)。在 [CNB 发布页](https://cnb.cool/TrafArch/TrafArch/-/releases)选择版本，点击「源码提交」即可查看对应安装包的源码。

本授权不涵盖项目文档、交通数据库、品牌标志、头像等资料和素材。第三方代码与资料的许可和来源见[致谢](#致谢)及各自的声明。

## 贡献者

| 头像 | 贡献者 | 介绍 |
| :---: | --- | --- |
| <img src="assets/contributors/kajolno.jpg" width="56" alt="kajolno 的头像"> | [kajolno](https://github.com/kajolno) | TrafArch 发起人、主开发者 |
| <img src="assets/contributors/nightingale0504.jpg" width="56" alt="Nightingale0504 的头像"> | [Nightingale0504](https://github.com/Nightingale0504) | 钻石赞助商 · TrafArch 主开发者 |
| <img src="assets/contributors/makitoid.jpg" width="56" alt="Makitoid 的头像"> | [Makitoid](https://makitoid.github.io/) | 2.0 UI 主设计者、主开发者 |
| <img src="assets/contributors/lintianyi.jpg" width="56" alt="林天仪的头像"> | [林天仪](https://github.com/wanghao-create) | 钻石赞助商，为我们提供了大量 token 用于开发！ |
| <img src="assets/contributors/mitkimi.jpg" width="56" alt="mitkimi 的头像"> | [mitkimi](https://www.mitkimi.com/) | 钻石赞助商，澳门通与岭南通模块开发者 |
| <img src="assets/contributors/daoshige.png" width="56" alt="倒是哥哥BG7LLA 的头像"> | 倒是哥哥BG7LLA | 钻石赞助商，赞助了腾讯云边缘安全加速 EO |
| <img src="assets/contributors/eyu.jpg" width="56" alt="鳄鱼宝宝的头像"> | 鳄鱼宝宝 | 热心网友，2.0 界面设计顾问 |
| <img src="assets/contributors/dearva-profile.jpg" width="56" alt="DearVa 的头像"> | [DearVa](https://github.com/DearVa) | 全栈开发者，为 2.0 界面设计顾问 |

## 致谢

感谢原作者 kajolno、参与卡种适配和素材绘制的贡献者，以及提供脱敏读卡样例的用户。

- 线路和站点资料包括 [domosekai 的读卡识途公开数据](https://github.com/domosekai/tripreader-data)与 [HaoTian22 的社区数据](https://github.com/HaoTian22/tripreader-data)，项目按城市整理并保留原码及来源信息。两份数据集沿用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。
- 部分线路色号来自 [Rail Map Generator Palette](https://github.com/railmapgen/rmg-palette)，该数据采用 GPL v3。[版本与许可](third_party/railmapgen_palette/README.md) · [卡片品牌素材](assets/gallery/BRAND_SOURCES.md)
- Amusement IC 使用的第三方数据见[来源与许可](third_party/amusement_ic/README.md)；Suica 离线站码库的来源和许可状态见[随附清单](assets/suica/manifest.json)。
- 悬浮底栏的外形与拖选交互参考 [BettBox 安卓端](https://github.com/appshubcc/Bettbox)的 `GoogleBottomNavBar`。
