# TrafArch 2.x 界面 Gallery

正式入口、实卡测试入口和内部样例共用 `lib/gallery/` 的页面与组件。界面规则及配色、动效专题见 [2.x 设计规范](../design.md)。其他技术文档和历史交接见 [文档索引](README.md)。

## 入口与数据

| 入口 | 用途 |
| --- | --- |
| `lib/main.dart` | 正式实卡入口，首次协议确认后进入首页 |
| `lib/main_gallery.dart` | 实卡测试入口，共用本机档案与协议同意记录，关闭启动时自动检查更新 |
| `lib/app/internal_preview_app.dart` | 组件测试和设计回归，使用 `assets/gallery/fixtures.json` 的内置样例 |

实卡入口使用真实 NFC、本机档案、持久化偏好和经校验的本地 TU／CU 参考包。Android 默认只在首页等卡，开启「随时读取」后也可在其他页面贴卡。升级保留已保存的开关选择。普通模式的「开始读取」可提前进入引导。会话关闭成功后准备档案，旧卡按已有记录策略处理。现场恢复使用冻结结果与已保存筛选。扫码使用独立相机或相册流程。实卡卡面、卡包与知识库的交互见 [页面规范](../design.md#页面规范)。

批量录入时，在「设置 → 读卡与数据」开启「自动保存」，首页直接贴卡或点按读取均会将新卡按默认卡名存入卡包。要在卡包等非首页页面连续贴卡，再开启「随时读取」。自动保存沿用原偏好，未设置时关闭。手动保存新卡或写入失败后重试时，首页点按「保存到卡包」，非首页在弹窗中确认。即使关闭「自动保存」，旧卡行程仍按「已存在的记录」策略处理。

首次启动提供官网 EULA 和隐私政策入口。支持 Firebase 分析的版本在点「同意并继续」后才按选项启用分析，之后可在「设置 → 隐私 → Firebase 分析」更改。本机读卡日志独立控制，用户可从设置选择会话并导出到「下载」。

需要运行实卡测试入口时使用：

```powershell
flutter run -t lib/main_gallery.dart
```

## 内部样例

冻结素材保留 52 个场景，时钟固定为 2026-10-27 09:41（UTC+08:00）。初始卡包有深圳通、Suica、八达通。模拟读取延迟 1600ms，二维码获取延迟 700ms。重置、切换读取方式和离开页面时，相关任务按会话取消。足迹和样例管理用于内部验证。

样例场景使用内存状态和模拟的读卡、扫码、档案操作。文件导出只展示预览。用户可主动打开 Android 照片选择器或公共支持链接。知识库的样例概况与地区列表保留 2026-10-30 设计快照，独立搜索使用当前随包发布的只读参考数据。实卡入口使用真实档案与真实读取结果。

可离线重新提取设计样例与原始交通联合 SVG：

```powershell
node dev/gallery/extract_demo.cjs '<TrafArch-UI-Redesign 目录>'
```

脚本从设计 HTML 和场景目录更新 Gallery 样例资产。资源署名见 [品牌素材来源](../assets/gallery/BRAND_SOURCES.md)。

## 构建与验证

签名配置继续使用仓库外的 `key.properties` 和对应 keystore。为构建进程设置 `TRAFARCH_SIGNING_PROPERTIES`，然后执行：

```powershell
flutter build apk --release -t lib/main_gallery.dart --target-platform android-arm64 --split-per-abi
```

实卡测试入口在提供 Firebase 配置时默认包含 Analytics，可通过 `--android-project-arg galleryAnalytics=false` 关闭。签名配置和构建号规则见 [迁移与接手说明](MIGRATION.md#外部签名配置)。每件产物需核验实际清单、证书、对齐和 SHA256。

打包前核对各分支的交付记录和设备上的版本码，选用尚未使用的构建号。以下核验命令适用于启用了 Firebase 的 arm64 Release APK。

```powershell
python -X utf8 dev/gallery/verify_apk.py '<APK路径>' --build-tools '<Android build-tools目录>' --output '<核验输出目录>' --expected-version-name '<本次版本名>' --expected-build-number '<本次构建号>' --min-version-code '<已消耗版本码基线>'
```

脚本核验应用身份、版本名和实际 versionCode、开发者原签名、arm64 ABI、Release 标记、Gallery 资产、Firebase 组件、ZIP CRC 和 16 KiB ZIP／ELF 对齐，输出 `apk-verification.json` 和 `SHA256SUMS.txt`。关闭 Analytics 的产物需按实际配置核验清单。

```powershell
flutter test
flutter analyze
```

Windows Flutter 3.47.1–3.47.7 曾出现 `flutter_tester.exe` 间歇性以 `0xC0000005` 退出。升级至 Flutter 3.50.0／Dart 3.14.0 后恢复标准 `flutter test`。旧 SDK 的受影响版本、对照实验和临时脚本见 [测试退出排查记录](GALLERY_TEST_DIAGNOSIS_20261101.md)。

组件回归覆盖冻结场景、读卡与扫码的取消及重置、档案操作、弹层与导航、滚动恢复、大字体和预测性返回。帧耗时、输入法和系统手势另在 Android 真机验收。

### 莫奈 1.4 配色回归

```bash
flutter test --no-pub test/gallery_monet_theme_test.dart test/gallery_navigation_design_test.dart
```

- 色阶测试覆盖六套预设、系统颜色样本、近灰种子和高对比度模式。检查暗色浮层与卡片同色，正文和主要操作在实际背景上可读，亮色卡片仍为白色。
- 组件测试 `dark gold wallpaper on home, trip sheet and rename dialog` 模拟系统主色 `#FBC02D`，检查首页「开始读取」和导航选中胶囊、行程详情半模态和拖动把手、重命名弹窗和输入框聚焦边框。样本色值见 [莫奈配色专题](design/TrafArch_monet_design.md#14-当前实现)。

### 本地截图复核

Windows 上可使用本机微软雅黑、Consolas 和 Material Icons 生成独立 PNG。截图只显示 Flutter 界面，系统小白条以 24dp 安全区进行布局模拟，不代表 Android 真机帧率验收。

```powershell
$env:GALLERY_CAPTURE_DIR = Join-Path (Get-Location) 'build/gallery/review'
flutter test test/gallery_visual_review_test.dart --concurrency=1 --reporter expanded
```

常规测试跳过此可选截图入口，不要求开发机安装 Windows 字体。设计回归另见 gallery_design_test.dart 和 gallery_navigation_design_test.dart，涵盖实际对比度、主题插值、手势、莫奈刷新、金额几何及系统安全区。
