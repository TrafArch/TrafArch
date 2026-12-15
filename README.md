![TrafArch 应用图标](android/app/src/main/res/mipmap-xhdpi/ic_launcher.png)

# TrafArch

**上次从哪一站上车，在哪一站下车，扣了多少钱？** 把交通卡贴近 Android 手机，TrafArch 会读取卡片开放的余额和交易，借助离线线路、站点资料整理行程。把读到的记录存进卡包，日后就能翻看历史、统计消费，或导出自己的出行数据。

[下载 Android 版](https://cnb.cool/TrafArch/TrafArch/-/releases/latest) · [GitHub Releases](https://github.com/TrafArch/TrafArch/releases) · [卡片支持范围](SUPPORTEDCARDS.md) · [更新记录](CHANGELOG.md) · [开发文档](docs/README.md)

## 安装与第一次读卡

TrafArch 2.x 目前处于 **Beta** 阶段。需要 Android 8.0 或更高版本。实体卡读取需要手机支持并开启 NFC，部分卡还需要 NFC-F。应用只读卡，不提供充值、支付、写卡或刷手机过闸功能。

<a href="https://cnb.cool/TrafArch/TrafArch/-/releases/latest"><img src=".github/assets/cnb-release-qr.png" width="147" height="147" alt="用手机扫码打开 TrafArch 在 CNB 的最新发布页"></a>

1. **下载安装。** 用手机扫描上方二维码，或打开 [CNB 最新发布页](https://cnb.cool/TrafArch/TrafArch/-/releases/latest)，点击发布说明顶部的下载链接。**只需安装一个 APK**。按设备架构选择 `arm64-v8a`、`armeabi-v7a` 或 `x86_64`，拿不准时选 `Universal` 通用包。四个包共用一份 [SHA256 校验清单](docs/CNB.md#现场安装)，按文件名核对即可。
2. **贴卡。** 阅读并确认首次使用协议，在「首页」点「开始读取」。把一张卡贴近手机背面的 NFC 感应区，保持不动，直到看到「已读完卡片，可以移开」。
3. **看行程。** 首页显示本次读取结果。打开「行程」，点开一张票据，核对进出站、用时、扣款和各条原始记录。显示「部分读取」时，可把卡贴稳后重新读取。
4. **留一份记录。** 点「保存卡片」，在「卡包」给卡改名、换卡面或查看消费统计。需要每次保存时，打开「设置 → 读卡与数据 → 读取后自动保存」，并选择如何处理已有记录。

**没有 NFC 或没带卡也能试。** 打开「设置 → 读卡与数据 → 知识库」，搜索「滨海中央商务区」。福州 6 号线和滨海快线各有一个对应站码。也可以用「扫码」从相册导入符合 JT/T 1179 的交通一卡通乘车码图片，查看解析字段。扫码功能不适用于所有城市乘车码和付款码。

## 一张卡能读出什么

| 想了解的内容 | 去哪里看 |
| --- | --- |
| 卡片与钱包 | 「首页」显示卡名、卡号和可读取的余额。上海交通卡、八达通是否计入可透支额度可在「设置 → 读卡与数据 → 余额与透支额度」分别调整。 |
| 最近一次乘车 | 「行程」按日期整理轨道交通、公交等记录。能相互核实的进出站会合成一张票据，单次扣款公交、跨城行程和补票保留各自的记录。 |
| 一段时间花了多少 | 从「卡包」打开一张卡，在「消费统计」选择日期范围。统计按币种和交通方式整理，充值、扣次和金额未知的记录有各自的处理规则。 |
| 哪条记录支持这个结果 | 在行程详情核对记录来源，或到「专家」查看卡片应用、交易明细、终端编号及原始响应。 |
| 某个编码对应哪里 | 本机「知识库」按城市、线路、站名或完整编码查找。用浏览器也能查阅[线路与图标目录](docs/transit-data/README.md#线路与图标)，或在 [CNB 仓库](https://cnb.cool/TrafArch/TrafArch)向 `transit` 提问。 |

交通联合（TU）、城市一卡通（CU）和地方钱包可能共存于一张卡。TrafArch 按应用分别读卡，保留各自的币种和来源。例如，八达通全国通的港币钱包与交通联合侧人民币金额应分开看。项目也适配了部分北京、岭南通、深圳通、武汉通、天府通、苏州、澳门通、Suica 等产品。具体能读到哪些字段，取决于卡片版本、手机能力和本次通信情况。[按卡种查看限制](SUPPORTEDCARDS.md)

### 为什么记录数、票据数与乘车次数不一样

卡内的扣款流水和乘车过程可能各自只保留最近若干条。一趟地铁可能同时留下进站、出站和钱包扣款，三条记录可以对应一张票据。多次贴卡时，卡包会合并有充分依据的重复记录。只有进站记录时，可能是出站信息未读到或已被覆盖，不能据此判断仍在乘车。

站名依赖乘车地点和原始编码。资料缺失或同码有多个候选时，可能只显示线路、原码或「未知」。卡内记录余额也可能是扣款前的数值，只有依据充分时才另列行程后余额。建议定期保存，卡内已被覆盖且从未保存的记录无法补回。

## 备份、换机与数据导出

在「设置 → 数据与备份」导入或导出卡片记录。也可以从卡片详情单独导出一张卡。

| 用途 | 选择与结果 |
| --- | --- |
| 换机或保留完整历史 | 选择「完整备份」生成 TrafArch JSON。导入时先核对预览，再确认合并。备份包含原始读卡资料，请妥善保管。 |
| 整理自己的通勤表 | 选择「按字段导出」，只勾选需要的日期、线路、站点、金额或币种。重新导入时按独立记录保存，未导出的信息无法恢复。[示例 JSON](docs/examples/trafarch-records.example.json) · [字段说明](docs/JSON_ARCHIVE_FORMAT.md) |
| 迁入 TU-Reader 行旅录 | 在「导入卡片记录」中选取行旅录数据库，检查来源卡片和匹配结果，再确认导入。 |

单个 JSON 文件上限为 32 MiB，超出时可按卡片分别导出。**覆盖安装失败时请先备份，避免直接卸载。** 不同签名或较低的 Android 版本码都可能导致安装失败。应用包名为 `com.kajolno.TrafArch`。

## 隐私与反馈

- 读卡、二维码解析和站点匹配在本机完成。卡包与诊断日志保存在本机，导出文件由你选择保存位置。相机扫码需要相机权限。
- 首次使用需确认[最终用户许可协议](https://www.trafarch.top/eula.html)和[隐私政策](https://www.trafarch.top/privacy.html)。支持 Firebase 分析的版本首次确认时默认勾选，可取消后继续使用。确认并允许后才启用分析，之后可在「设置 → 隐私」修改。
- 手机没有反应时，检查 NFC 开关，移开其他卡片和金属配件，换个位置重新贴卡。反馈问题可用「设置 → 帮助与支持 → 问题反馈」、[反馈问卷](https://trafarch.feishu.cn/share/base/form/shrcniZ6QaPgqGazU1bpdmZyNPh)或[邮件](mailto:support@trafarch.top)。请附手机型号、Android 版本、应用版本与构建号、卡种和复现步骤。
- 需要诊断时，在「设置 → 日志」开启「记录运行日志」，复现一次后关闭，再从「诊断日志」选择对应会话。**完整日志、卡面、二维码和备份可能暴露卡号、UID、交易及行程。** 请先检查和脱敏，避免把原始文件发到公开 Issue、群聊或 NPC 对话。

## 开发与贡献

正式入口是 [lib/main.dart](lib/main.dart)。Flutter 和 Dart 负责界面、协议解析与档案，Android Kotlin 负责 NFC 通信等平台能力。提交新卡适配时，请在逐应用探测入口补回归测试，提供合成或脱敏样例，并说明哪些结论经过实体卡验证。

当前 [CNB 构建环境](.cnb/android.Dockerfile)使用 Flutter 3.47.6、Dart 3.13.5 和 JDK 17。知识库与发布脚本测试可用 Python 3.12。在仓库根目录运行以下检查，不生成安装包。

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
python -X utf8 -m unittest discover -s .cnb
python -X utf8 .cnb/transit_knowledge.py --check
```

- [架构与模块](docs/ARCHITECTURE.md) · [NFC 会话契约](docs/NATIVE_SESSION_CONTRACT.md) · [2.x 设计](design.md) · [档案迁移](docs/MIGRATION.md)
- [城市资料更新](docs/CITY_DATABASE_UPDATE.md) · [线路图标与来源](docs/LINE_ASSETS.md) · [CNB 发布与 transit 维护](docs/CNB.md) · [项目协作约束](AGENTS.md)

## 致谢

感谢原作者 kajolno、参与适配和绘制素材的贡献者，以及提供脱敏读卡样例的用户。

- 线路和站点资料包括 [domosekai 的读卡识途公开数据](https://github.com/domosekai/tripreader-data)与 [HaoTian22 的社区数据](https://github.com/HaoTian22/tripreader-data)。项目按城市整理，并保留原码及来源信息。两份数据集沿用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。
- 部分线路色号来自 [Rail Map Generator Palette](https://github.com/railmapgen/rmg-palette)，该数据采用 GPL v3。[版本与许可](third_party/railmapgen_palette/README.md) · [卡片品牌素材](assets/gallery/BRAND_SOURCES.md)
- Amusement IC 使用的第三方数据见[来源与许可](third_party/amusement_ic/README.md)。Suica 离线站码库的来源和许可状态见[随附清单](assets/suica/manifest.json)。
- 悬浮底栏的外形与拖选交互参考 [BettBox 安卓端](https://github.com/appshubcc/Bettbox)的 `GoogleBottomNavBar`。
