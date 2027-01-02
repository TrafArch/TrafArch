![TrafArch 途光 — 归途有数，余程微光](assets/TrafArch-Banner-3x1-light.svg)

**简体中文** · [繁體中文](docs/zh-Hant/README.md) · [English](README_EN.md)

![Android 8.0+](https://img.shields.io/badge/Android-8.0%2B-3D5A80?style=for-the-badge&logo=android&logoColor=white&labelColor=1E293B) ![Flutter Dart](https://img.shields.io/badge/Flutter-Dart-3D5A80?style=for-the-badge&logo=flutter&logoColor=white&labelColor=1E293B) [![License MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-3D5A80?style=for-the-badge&labelColor=1E293B)](LICENSE) [![Last Commit](https://img.shields.io/github/last-commit/TrafArch/TrafArch?style=for-the-badge&label=Last%20Commit&logo=git&logoColor=white&labelColor=1E293B&color=3D5A80)](https://github.com/TrafArch/TrafArch/commits/main)

[![Google Play 下载](https://img.shields.io/badge/Google_Play-%E4%B8%8B%E8%BD%BD-188038?style=for-the-badge&logo=googleplay&logoColor=white&labelColor=1E293B)][play] [![CNB 下载][cnb-badge]][cnb] [![GitHub Releases](https://img.shields.io/badge/GitHub-Releases-475569?style=for-the-badge&logo=github&logoColor=white&labelColor=1E293B)][releases]

[卡片支持范围][cards] · [更新记录](CHANGELOG.md) · [开发文档](docs/README.md) · [问题反馈][feedback]

# TrafArch

**归途有数，余程微光**

TrafArch 是一款开源的 Android 应用，可通过 NFC 读取交通卡并管理出行记录。将实体交通卡贴近手机，即可查看卡片提供的余额和交易明细。结合已下载的交通资料，TrafArch 还能把零散的刷卡记录整理成公交和地铁行程。

上次在哪一站下车，扣了多少钱？这一年，又在哪些城市坐过地铁？把读到的记录存进卡包，日后就能翻看行程、统计开销，回顾自己的年度足迹。

> TrafArch 2.x 目前处于 Beta 阶段。应用对实体卡只读，不提供充值、支付、写卡或模拟交通卡过闸功能。

<!-- 应用预览：待补充已脱敏的首页、行程、卡包、消费统计、年度足迹与知识库截图。 -->

## 从一次贴卡开始

1. **开启 NFC。** 在首页点「开始读取」，将交通卡贴近手机的 NFC 感应区，保持不动，直到读取结束。
2. **查看行程。** 核对余额与最近交易。进出站记录能够相互印证时，TrafArch 会把它们整理成一张行程票据。
3. **保存到卡包。** 给卡片取个名字，换上喜欢的卡面。以后再读同一张卡，卡包会合并能够确认的重复记录。

实体卡通常只保留最近几笔记录。建议**定期读卡并保存到卡包**，以免旧记录被覆盖。

## 你可以用 TrafArch 做什么？

### 查询余额，核对每一笔交易

查看卡片类型、发行信息、有效期、余额，以及卡片允许读取的充值和消费记录。部分计次卡还可以查看剩余次数。

一张卡里可能有多个钱包。例如，读取八达通全国通时，港币钱包与交通联合人民币钱包会分开展示。上海交通卡和八达通的余额是否计入可透支额度，也可以在设置中分别调整。

### 把刷卡记录整理成行程

一趟地铁可能留下三条记录：进站、出站和钱包扣款。TrafArch 会关联能够核实的记录，按日期展示乘车城市、线路、站点、时间和费用。如果只读到进站或出站记录，就只显示能确认的那一站。

### 管理卡片，回顾年度足迹

在「卡包」中，你可以为通勤卡和旅行时收藏的交通卡分别建档，自定义卡名和卡面，按卡片查看行程和消费变化。「年度足迹」会根据已保存的行程，统计乘车次数、轨道交通出行次数和到访城市。

在「设置 → 界面与外观」中可以选择本机背景图、调节透明度，并为行程和卡包等组件选择「无」、Mica、Mica Alt 或 Acrylic。单张卡片可在「更换卡面」中用调色盘选择颜色、输入 RGB 或 HEX 色值，或选择图片。点「完成」保存。

### 查询线路，查看原始明细

| 功能 | 可以查看的内容 |
| --- | --- |
| 交通知识库 | 按城市、线路、站名或完整编码查找线路与站点，查看可用的线路配色和交通标识。 |
| 乘车码解析 | 使用相机扫码或从相册导入图片，解析符合 JT/T 1179 标准的交通一卡通乘车码。普通付款码不在支持范围内。 |
| 专家模式 | 查看卡片应用、交易流水、终端编号及原始响应，对照行程与卡内记录。 |

## 支持的卡片

| 类别 | 已适配或部分适配的卡片与应用 |
| --- | --- |
| 通用交通卡标准 | 交通联合（TU）、城市一卡通（CU） |
| 中国内地地方交通卡 | 北京市政交通一卡通、岭南通、深圳通、武汉通、苏州市民卡、天府通等 |
| 中国香港 | 八达通、八达通全国通 |
| 中国澳门 | 澳门通 |
| 日本 | Suica |
| Amusement IC 游艺卡 | 部分 Aime、Banapass、e-amusement 和 NESiCA 卡片，可识别品牌、查看可读取的 Access Code 并保存至卡包。 |

手机能感应到卡片，并不代表余额、交易和站点都能读出。实际可读取的信息取决于卡片版本、手机的 NFC 支持情况和读卡时的连接质量。八达通、Suica 及部分游艺卡还需要设备支持 NFC-F。

**[查看各卡种能读取的内容与已知限制 →][cards]**

## 下载安装与更新

需要 **Android 8.0 或更高版本**。读取实体卡需要手机支持并开启 NFC。

| 下载渠道 | 安装与更新方式 |
| --- | --- |
| [Google Play][play] | 通过商店安装和更新。在应用内点击「检查更新」会打开 Google Play 详情页。 |
| [CNB Releases][cnb] | 从 CNB 下载独立版 APK。 |
| [GitHub Releases][releases] | 从 GitHub 下载独立版 APK。 |

### 更新交通资料

交通资料和应用版本分别更新。同意使用协议后，应用会在启动时检查交通资料。也可以前往「设置 → 关于 TrafArch → 检查交通资料更新」手动检查。

已启用的资料可以离线使用。首次使用时即使没有网络，仍可读卡和查看已保存的档案，但部分线路、站名或图标可能暂时无法显示。

<details>
<summary>独立版安装、校验与更新</summary>

不确定手机的处理器架构时，请下载 `Universal` 通用包。各架构安装包共用一份 [SHA-256 校验清单](docs/CNB.md#现场安装)。

独立版会在冷启动时检查 CNB 新版本，也可以在「设置 → 关于 TrafArch → 检查更新」手动检查。确认后才会下载安装包。校验通过后，按 Android 提示授权并确认安装。

**如果覆盖安装失败，请先备份卡包，不要直接卸载。** 不同渠道的签名可能不同，安装较低版本也可能失败。请先核对安装来源与版本。应用包名为 `com.kajolno.TrafArch`。

</details>

## 数据备份与迁移

在「设置 → 数据与备份」中管理卡片记录。如需单独导出一张卡的记录，请前往该卡的详情页。

| 你想做什么 | 推荐方式 |
| --- | --- |
| 换手机或保留完整历史 | 选择「完整备份」，生成 TrafArch JSON。导入时先核对预览，再确认合并。 |
| 整理自己的通勤表 | 选择「按字段导出」，勾选日期、线路、站点、金额或币种。重新导入时按独立记录保存，未导出的信息无法恢复。 |
| 从 TU-Reader 行旅录迁入 | 在「导入卡片记录」中选择行旅录数据库，核对来源卡片与匹配结果，再确认导入。 |

单个 JSON 文件上限为 32 MiB，超出时可按卡片分别导出。完整备份含有原始读卡资料，请妥善保管。

[查看示例 JSON](docs/examples/trafarch-records.example.json) · [了解字段与档案格式](docs/JSON_ARCHIVE_FORMAT.md)

## 隐私与数据安全

**你的出行记录保存在自己的设备上。**

- **本机处理。** 读卡、乘车码解析和站点匹配均在本机完成。卡包与诊断日志保存在本机，正常读卡不会自动上传卡号和行程。导出文件由你选择保存位置。
- **网络访问。** 交通资料检查与下载需要联网。Google Play 版通过商店更新应用；独立版向 CNB 请求公开版本清单。独立版更新请求不携带卡号、行程、日志或设备标识，服务节点可见常规网络连接信息及请求的文件名。
- **权限与分析。** 使用相机扫码时需要相机权限。Firebase 分析选项可随时在「设置 → 隐私」中调整。

首次使用前，请阅读并确认[最终用户许可协议](https://www.trafarch.top/eula.html)和[隐私政策](https://www.trafarch.top/privacy.html)。

## 常见问题

<details>
<summary>贴卡后没有反应怎么办？</summary>

请确认手机支持并已开启 NFC，将其他卡片和金属配件移开，再尝试移动卡片，找到手机的 NFC 感应区。读取八达通、Suica 等卡片时，还需确认手机支持 NFC-F。

</details>

<details>
<summary>为什么有时只显示线路、编码或「未知」？</summary>

先检查交通资料是否已下载并启用。如果资料尚未覆盖该站，或同一编码对应多个候选站点，TrafArch 会保留能够确认的线路或原始编码，不会随意指定站名。

</details>

<details>
<summary>为什么交易记录数、票据数和乘车次数对不上？</summary>

一趟行程可能同时留下进站、出站和扣款记录，而这些记录在卡内的保留条数又可能不同。只读到进站记录时，出站记录可能已被覆盖或本次未读到，并不代表你还在乘车。

</details>

<details>
<summary>为什么记录里的余额与扣款金额对不上？</summary>

部分卡片记录的是扣款前的余额。只有在信息充分时，TrafArch 才会另列行程后的余额。如果使用上海交通卡或八达通，还可以在「设置 → 读卡与数据 → 余额与透支额度」中检查显示方式。

</details>

<details>
<summary>能找回实体卡里已经消失的历史记录吗？</summary>

如果以前保存过，可以在卡包中查看，或从已有备份恢复。已经被实体卡覆盖、又从未保存过的记录无法补回。

</details>

<details>
<summary>保存到卡包后，能直接刷手机乘车吗？</summary>

不能。卡包保存的是读卡档案，不会把实体卡复制到手机中，也不提供充值、支付或过闸功能。

</details>

## 问题反馈

遇到读卡失败、站名识别有误或其他问题，可以通过「设置 → 帮助与支持 → 问题反馈」、[反馈问卷][feedback]或[电子邮件](mailto:support@trafarch.top)联系我们。

请尽量说明手机型号、Android 版本、TrafArch 版本与构建号、卡种、操作步骤，以及预期结果和实际结果。

<details>
<summary>如何提供诊断日志？</summary>

1. 在「设置 → 日志」中开启「记录运行日志」。
2. 复现一次问题，然后关闭日志记录。
3. 在「诊断日志」中选择对应会话，检查内容后再导出和分享。

**请勿公开分享未经脱敏的日志、卡面、二维码或备份。** 这些资料可能包含卡号、UID、Access Code、交易及个人行程。请勿直接上传至公开 Issue、群聊或第三方对话服务。

</details>

## 开发与贡献

TrafArch 使用 Flutter 与 Dart 实现界面、协议解析和档案管理，使用 Kotlin 实现 Android NFC 通信等平台能力。应用入口为 [lib/main.dart](lib/main.dart)。

可以先阅读[技术栈与项目实现](docs/TECH_STACK.md)，或通过[选卡 APDU 与读卡流程](docs/APDU.md)了解一次完整的读卡过程。在 [CNB 仓库](https://cnb.cool/TrafArch/TrafArch)也可以向项目助手 `transit` 询问实现细节。

欢迎参与卡片适配、问题修复、界面设计和文档完善。适配新卡种时，请通过逐应用探测入口补充回归测试，使用合成或脱敏样例，并注明哪些结论已通过实体卡验证。

<details>
<summary>开发环境与本地检查</summary>

当前 [CNB 构建环境](.cnb/android.Dockerfile)使用 Flutter 3.47.6、Dart 3.13.5 和 JDK 17。项目文档与发布脚本检查使用 Python 3.12。

在仓库根目录执行以下命令进行检查，不会生成安装包：

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
python -X utf8 -m unittest discover -s .cnb
```

交通联合、城市一卡通、视觉资料及交通联合公交库由应用独立下载，仓库不包含这四类正式资料及发布清单。Suica 站名库随应用提供。详见[交通资料更新与离线使用](docs/CITY_DATABASE_UPDATE.md)。

</details>

### 开发文档

- [架构与模块](docs/ARCHITECTURE.md) · [NFC 会话契约](docs/NATIVE_SESSION_CONTRACT.md) · [2.x 设计](design.md) · [档案迁移](docs/MIGRATION.md)
- [城市资料更新](docs/CITY_DATABASE_UPDATE.md) · [线路图标与来源](docs/LINE_ASSETS.md) · [CNB 发布与 transit 维护](docs/CNB.md) · [项目协作约束](AGENTS.md)

## 贡献者

| 头像 | 贡献者 | 介绍 |
| :---: | --- | --- |
| <img src="assets/contributors/kajolno.jpg" width="56" alt="kajolno"> | [kajolno](https://github.com/kajolno) | TrafArch 发起人、主开发者 |
| <img src="assets/contributors/nightingale0504.jpg" width="56" alt="Nightingale0504"> | [Nightingale0504](https://github.com/Nightingale0504) | 钻石赞助商、TrafArch 主开发者 |
| <img src="assets/contributors/makitoid.jpg" width="56" alt="Makitoid"> | [Makitoid](https://makitoid.github.io/) | 2.0 界面主设计者、主开发者 |
| <img src="assets/contributors/lintianyi.jpg" width="56" alt="林天仪"> | [林天仪](https://github.com/wanghao-create) | 钻石赞助商，为项目开发提供了大量 AI 推理资源支持 |
| <img src="assets/contributors/mitkimi.jpg" width="56" alt="mitkimi"> | [mitkimi](https://www.mitkimi.com/) | 钻石赞助商，澳门通与岭南通模块开发者 |
| <img src="assets/contributors/daoshige.png" width="56" alt="倒是哥哥BG7LLA"> | 倒是哥哥BG7LLA | 钻石赞助商，赞助腾讯云边缘安全加速 EO |
| <img src="assets/contributors/eyu.jpg" width="56" alt="鳄鱼宝宝"> | 鳄鱼宝宝 | 热心网友、2.0 界面设计顾问 |
| <img src="assets/contributors/dearva-profile.jpg" width="56" alt="DearVa"> | [DearVa](https://github.com/DearVa) | 全能开发者、2.0 界面设计顾问 |

## 致谢

感谢原作者 kajolno，感谢参与卡种适配、设计与素材绘制的贡献者，也感谢每一位提供脱敏读卡样例、反馈问题和支持项目的用户。

- 线路与站点资料包括 [domosekai 的读卡识途公开数据](https://github.com/domosekai/tripreader-data)与 [HaoTian22 的社区数据](https://github.com/HaoTian22/tripreader-data)。项目按城市整理，保留原码及来源信息，两份数据集沿用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。
- 部分线路色号来自 [Rail Map Generator Palette](https://github.com/railmapgen/rmg-palette)，该数据采用 GPL v3。[版本与许可](third_party/railmapgen_palette/README.md) · [卡片品牌素材](assets/gallery/BRAND_SOURCES.md)
- Amusement IC 使用的第三方数据见[来源与许可](third_party/amusement_ic/README.md)；Suica 离线站码库的来源与许可状态见[随附清单](assets/suica/manifest.json)。
- 悬浮底栏的外形与拖选交互参考 [BettBox 安卓端](https://github.com/appshubcc/Bettbox)的 `GoogleBottomNavBar`。

## 许可证

除另有说明外，TrafArch 的自有源代码、测试和构建脚本采用 [Mozilla Public License 2.0（MPL-2.0）](LICENSE)。在 [CNB 发布页](https://cnb.cool/TrafArch/TrafArch/-/releases)选择版本，点击「源码提交」即可查看对应安装包的源码。

本授权不涵盖项目文档、交通数据库、品牌标志、头像等资料和素材。第三方代码与资料的许可和来源见上方致谢及各自的声明。

[play]: https://play.google.com/store/apps/details?id=com.kajolno.TrafArch
[cnb]: https://cnb.cool/TrafArch/TrafArch/-/releases/latest
[releases]: https://github.com/TrafArch/TrafArch/releases
[cards]: SUPPORTEDCARDS.md
[feedback]: https://trafarch.feishu.cn/share/base/form/shrcniZ6QaPgqGazU1bpdmZyNPh
[cnb-badge]: https://img.shields.io/badge/CNB-%E4%B8%8B%E8%BD%BD-2563EB?style=for-the-badge&labelColor=1E293B&logo=data:image/svg%2Bxml;base64,PHN2ZyB3aWR0aD0iMzIwIiBoZWlnaHQ9IjMyMCIgdmlld0JveD0iMCAwIDMyMCAzMjAiIGZpbGw9Im5vbmUiIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyI%2BCjxwYXRoIGQ9Ik0yMjguOTA2IDQwLjI0MTJDMjI5Ljg4MiAzNy41MTA4IDIyOC45MDYgMzQuMzkwMyAyMjYuNzU5IDMyLjQ0QzIxOS4zNDIgMjYuMDA0IDIwMC43OTkgMTIuMzUxOSAxNzMuMDgyIDEwLjQwMTZDMTQxLjg1MiA4LjA2MTIxIDEyMi41MjggMTYuNDQ3NSAxMTIuNzY5IDIyLjY4ODVDMTA4LjQ3NCAyNS40MTg5IDEwOC4yNzkgMzEuNDY0OSAxMTIuMTgzIDM0LjM5MDNMMTkxLjYyNSA5Ni4yMTQ5QzE5OC42NTIgMTAxLjY3NiAyMDguOTk3IDk4LjU1NTMgMjExLjcyOSA5MC4xNjlMMjI4LjcxMSA0MC4yNDEySDIyOC45MDZaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik0zMi45MzgxIDIyMy41NjRDMjkuNjE5OSAyMjUuNzEgMjguMjUzNiAyMjkuODA1IDI5LjIyOTUgMjMzLjUxMUMzMi4xNTczIDI0NC40MzIgNDEuMzMxMiAyNjYuODYxIDY2LjkwMDkgMjg3LjUzNEM5Mi40NzA2IDMwOC4wMTIgMTIyLjcyNSAzMTAuMzUzIDEzNS42MDcgMzA5Ljk2M0MxMzkuNTExIDMwOS45NjMgMTQyLjgyOSAzMDcuNDI3IDE0NCAzMDMuNzIyTDE5NC45NDUgMTQyLjYyN0MxOTguNjUzIDEzMC45MjUgMTg1LjU3NiAxMjEuMTczIDE3NS40MjYgMTI3Ljk5OUwzMi45MzgxIDIyMy41NjRaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik03MC4yMTY5IDUzLjQ5NTVDNjcuNjc5NCA1Mi41MjAzIDY0Ljk0NjggNTIuNzE1MyA2Mi42MDQ1IDUzLjg4NTVDNTMuMjM1NSA1OC45NTYzIDI5LjAzMiA3NC43NTM4IDE2LjU0IDEwNy4zMjRDNi43ODA1NCAxMzIuMjg4IDEwLjA5ODcgMTU5Ljk4MiAxMi44MzE0IDE3My40MzlDMTMuNjEyMSAxNzcuOTI1IDE4LjI5NjcgMTgwLjQ2IDIyLjU5MDggMTc4LjcwNUwxNzUuNDI0IDExOS4wMjZDMTg2LjM1NCAxMTQuNzM1IDE4Ni4zNTQgOTkuMzI3NiAxNzUuNDI0IDk1LjAzNjlMNzAuMjE2OSA1My40OTU1WiIgZmlsbD0iI2ZmZiIvPgo8cGF0aCBkPSJNMjk3LjAzIDE2OC45NjhDMzAxLjUxOSAxNzEuODkzIDMwNy41NyAxNjkuMzU4IDMwOC4zNTEgMTY0LjA5MkMzMTAuMzAzIDE1MC4wNSAzMTIuMDYgMTI1Ljg2NiAzMDQuMDU3IDEwNy4zMzhDMjkzLjMyMSA4Mi45NTkxIDI3NC45NzQgNjcuNzQ2OCAyNjYuMTkgNjEuNzAwOEMyNjMuNDU4IDU5Ljc1MDUgMjU5Ljc0OSA1OS45NDU2IDI1Ny4yMTIgNjIuMjg1OUwyMTguNTY0IDk2LjQxNjJDMjEyLjMxOCAxMDIuMDcyIDIxMi45MDQgMTEyLjAxOSAyMTkuOTMxIDExNi42OTlMMjk3LjAzIDE2OC45NjhaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik0xODkuMDg5IDI5OS40MjhDMTg4LjY5OSAzMDMuOTE0IDE5Mi42MDMgMzA3LjgxNCAxOTcuMDkyIDMwNy4yMjlDMjExLjczMSAzMDUuNjY5IDI0MS43OSAyOTkuODE4IDI2NC4yMzcgMjc4LjM2NUMyODYuMDk4IDI1Ny40OTYgMjkzLjMyIDIzMi43MjggMjk1LjI3MiAyMjIuNzgxQzI5NS44NTggMjIwLjA1MSAyOTUuMjcyIDIxNy4zMiAyOTMuNTE1IDIxNS4xNzVMMjI1Ljk4IDEzMS44OTdDMjE4Ljc1OCAxMjIuOTI1IDIwNC4xMTkgMTI3LjQxMSAyMDMuMTQzIDEzOC45MThMMTg5LjA4OSAyOTkuMjMzVjI5OS40MjhaIiBmaWxsPSIjZmZmIi8%2BCjwvc3ZnPgo%3D
