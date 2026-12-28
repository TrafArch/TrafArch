# TrafArch 技术栈与项目实现

TrafArch 是 Android 上的只读交通卡工具。Flutter 负责交互，Dart 组织采集、解析和行程展示，Android Kotlin 负责发现标签、交换数据和释放连接。[APDU 选卡和读卡流程](APDU.md)以一次首页读取为例，列出每一步的源码和回归测试。

## 模块入口

| 关注的问题 | 实现方式 | 源码与文档 |
| --- | --- | --- |
| 应用如何启动 | 协议确认后进入实卡界面。应用装配层持有控制器和平台服务，预览界面单独使用样例 | [正式入口](../lib/main.dart) · [AppDependencies](../lib/app/app_dependencies.dart) · [Gallery](GALLERY.md) |
| NFC 如何跨平台传输 | Dart 发起会话，Kotlin 连接标签。ISO-DEP 交换 APDU，NFC-F 交换 FeliCa 帧 | [Dart 适配器](../lib/platform/nfc/nfc_service.dart) · [Android 通道](../android/app/src/main/kotlin/com/kajolno/TrafArch/nfc/NfcChannelHandler.kt) · [会话契约](NATIVE_SESSION_CONTRACT.md) |
| 一张卡能否有多个钱包 | 逐应用选择、读取并保留独立证据。展示层根据采集结果选择主卡和附加应用 | [逐应用入口](../lib/features/scan/application/local_card_reader.dart) · [钱包探测](../lib/features/scan/application/tu_cu_wallet_scan.dart) · [卡片支持范围](../SUPPORTEDCARDS.md) |
| 如何整理行程 | 按交易、过程记录及可用的匹配证据关联进出站。资料缺失时保留原始字段和未知状态 | [交通联合分析](../lib/features/transit_analysis/tunion_analysis_engine.dart) · [CU 读取](CU_READING.md) · [档案投影](../lib/features/archive/application/archive_history.dart) |
| 如何存入卡包和导出 | Drift 管理用户本机档案和读取批次。完整备份与按字段导出适用于不同场景 | [CardRepository](../lib/features/archive/data/card_repository.dart) · [JSON 档案格式](JSON_ARCHIVE_FORMAT.md) |
| 乘车码如何解析 | 扫码流程独立于 NFC 会话。相册识别失败时可用纯 Dart 解码，再解释 JT/T 1179 载荷 | [扫码控制器](../lib/features/qr/application/qr_controller.dart) · [相册解码](../lib/features/qr/data/qr_dart_decoder.dart) · [乘车码解析](../lib/protocols/transit/qr/jt_t1179_qr_parser.dart) |
| 如何发布及更新 | CNB 负责构建、产物校验和发布。应用检查已安装版本，用户确认后再下载更新 | [CNB 流程](CNB.md) · [应用内更新](ANDROID_UPDATES.md) |

## 工具链与依赖

以下版本对应本指南编写时的项目配置。遇到其他版本的问题，请按该版本的提交核对源文件。

| 范围 | 版本与约束 | 依据 |
| --- | --- | --- |
| CNB 构建环境 | Flutter 3.47.6、Dart 3.13.5、JDK 17 | [Android 构建镜像](../.cnb/android.Dockerfile) · [开发说明](../README.md#开发与贡献) |
| SDK 兼容范围 | Flutter ≥ 3.44.0，Dart ≥ 3.13.5 且低于 4.0.0 | [依赖声明](../pubspec.yaml) · [依赖锁文件](../pubspec.lock) |
| Android | 最低 API 26，编译及目标 API 37，JVM 目标 17 | [应用构建配置](../android/app/build.gradle.kts) |
| 构建插件 | Android Gradle Plugin 9.4.0、Kotlin 2.4.20、Gradle 9.7.1 | [插件配置](../android/settings.gradle.kts) · [Gradle Wrapper](../android/gradle/wrapper/gradle-wrapper.properties) |
| 界面与扫码 | dynamic_color 1.9.0、flutter_svg 2.5.1、mobile_scanner 7.5.0、zxing2 0.2.4 | [依赖锁文件](../pubspec.lock) |
| 本机存储 | drift 2.35.4、drift_flutter 0.3.1、sqlite3 3.9.4（SQLite 3.55.0） | [依赖锁文件](../pubspec.lock) |

## 交通资料与读取结果

[更新协调器](../lib/features/reference_data/application/reference_update_coordinator.dart)分别检查 TU、CU、视觉和 TU 公交四类资料。每一类都在下载并通过校验后独立启用。已有的有效资料可离线使用。首次离线缺少资料时，用户仍可读取卡片并查阅档案，部分地点或线路外观可能无法显示。

[公交补查](../lib/features/transit_analysis/downloaded_bus_cycle_lookup.dart)只处理本次读取中证据完整的 TU `0x1E` 公交或 BRT 记录。基础匹配明确未命中时可补查，部分线路规则可按条件补充名称，保留原有站点证据。原有匹配有歧义、主库不可用或查询出错时保留原结果。历史档案使用保存时的证据。

Android 打包和 CNB 项目问答均无需这四类资料或其清单。Suica 站名库和独立清单仍随包提供。[架构与数据流](ARCHITECTURE.md#参考数据和档案) · [问答维护](CNB.md#更新-transit-知识库)
