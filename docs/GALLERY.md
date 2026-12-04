# TrafArch 2.x 界面 Gallery

正式入口、实卡测试入口和内部样例共用 `lib/gallery/` 的页面与组件。界面规则及配色、动效专题见 [2.x 设计规范](../design.md)。其他技术文档和历史交接见 [文档索引](README.md)。

## 入口与数据

| 入口 | 用途 |
| --- | --- |
| `lib/main.dart` | 正式实卡入口，首次协议确认后进入首页 |
| `lib/main_gallery.dart` | 实卡测试入口，共用本机档案与协议同意记录，关闭启动时自动检查更新 |
| `lib/app/internal_preview_app.dart` | 组件测试和设计回归，使用 `assets/gallery/fixtures.json` 的内置样例 |

实卡入口使用真实 NFC、本机档案、持久化偏好和经校验的本地 TU／CU 参考包。用户点击「开始读取」后启动 NFC，完成并关闭会话后准备档案，再按手动确认或已开启的自动保存策略处理。现场恢复使用冻结结果与已保存筛选。扫码使用独立相机或相册流程。实卡卡面、卡包与知识库的交互见 [页面规范](../design.md#页面规范)。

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

该 target 现在构建 2.x 实卡界面，协议确认后直接进入真实 NFC；不再需要先开启预览开关，也不加载样例。需要按手机 ABI 自动拆包时沿用用户指定的 `--split-per-abi` 形式。内部 target 默认应用 Google Services 并包含 Firebase Analytics，可在确实需要离线构建时通过 `--android-project-arg galleryAnalytics=false` 显式关闭。入口关闭自动更新检查。名称固定 TrafArch，包名固定 `com.kajolno.TrafArch`，主版本名沿用源码，每次生成安装包预留下一构建号；当前 Gradle 使用 `force-version-code-ignoring-abi=true`，Android versionCode 与源码本次构建号一致，不叠加 ABI 偏移。最终仍核验 AAB/APK 实际清单、证书、对齐和 SHA256。

打包前检查各分支已消耗的构建号及可用交付／设备记录，选择尚未使用的新号。核验时明确传入本次源码构建号与最新已消耗 Android 版本码基线，不以历史固定版本码代替升级比较：

```powershell
python -X utf8 dev/gallery/verify_apk.py '<APK路径>' --build-tools '<Android build-tools目录>' --output '<核验输出目录>' --expected-build-number <本次构建号> --min-version-code <已消耗版本码基线>
```

脚本核验版本名、名称、包名、arm64 ABI、构建号与实际 versionCode 一致、原签名、Release 标记、Gallery 资产、Firebase 自动初始化与 Analytics 组件存在、ZIP CRC／16KiB 对齐及每个原生库的 ELF LOAD 对齐。调用时通过 `--expected-version-name` 传入当前版本名。输出 `apk-verification.json` 与 `SHA256SUMS.txt`，任一检查失败均以非零状态退出；核验报告不代表已完成设备安装。

```powershell
flutter test
flutter analyze
```

### Windows Flutter 3.47.x 测试进程访问冲突（历史）

2026-11-15 本机已升级至 Flutter 3.50.0／Dart 3.14.0，标准 `flutter test` 恢复正常，下列临时入口仅保留为 3.47.x 历史对照，勿在 3.50 上使用。

Flutter 3.47.7／Dart 3.13.5 的 `flutter_tester.exe` 会间歇性以 `-1073741819`（`0xC0000005`）退出，剩余用例显示 `did not complete`。默认测试启动的 Dart CPU 性能采样器与官方问题 [dart-lang/sdk#64627](https://github.com/dart-lang/sdk/issues/64627) 的受影响版本一致；当前对照实验支持该原因，尚未捕获本机崩溃栈。不要把这一现象直接描述为 Android 应用闪退，也不要通过跳过断言或删除测试规避。

在仓库根目录，可用下列临时入口执行相同测试：

```powershell
./dev/gallery/test_windows.ps1 --concurrency=2 --reporter expanded
./dev/gallery/test_windows.ps1 test/gallery_controller_test.dart test/gallery_ui_test.dart test/internal_preview_app_test.dart --concurrency=1 --reporter expanded
```

脚本从 PATH 定位 Flutter，将 SDK 专用启动器模板复制到 `build/gallery/`，使用 SDK 自身的包配置，只移除 Windows `flutter_tester` 的 `--enable-dart-profiling`。Flutter 引擎在该开关缺席时关闭 CPU 采样；测试发现、断言、超时与结果退出码保持原流程。脚本不修改 SDK 或应用构建，使用私有 Flutter 工具接口并限定于 Windows Flutter 3.47.1–3.47.7。本次证据见 [测试退出排查记录](GALLERY_TEST_DIAGNOSIS_20261101.md)。

回归覆盖 52 个场景状态、模拟读取／保存／编辑／删除、余额设置、筛选、二维码取消和重置隔离、正式入口与样例直接启动、触摸交互与大字体布局；另覆盖页面与弹层动画中间帧、底栏深浅色像素、快速反向切页覆盖、折叠、页签滚动恢复、预测性返回取消／提交、偏好跨宿主恢复及读写失败重试。设置页专项覆盖 spec 2.3 信息架构、About 内联、样例管理移除、贡献者收起／展开与外链可用性、许可类型识别与长正文弹层、半模态 57%／90% 上下限、下滑关闭和预测性返回取消后的高度与滚动位置保留。自动化验证不代表 Android 真机视觉与系统手势验收；本轮未连接设备；安装包核验结果及实际构建号以交付报告为准。

### 本地截图复核

Windows 上可使用本机微软雅黑、Consolas 和 Material Icons 生成独立 PNG。截图只显示 Flutter 界面，系统小白条以 24dp 安全区进行布局模拟，不代表 Android 真机帧率验收。

```powershell
$env:GALLERY_CAPTURE_DIR = Join-Path (Get-Location) 'build/gallery/review'
flutter test test/gallery_visual_review_test.dart --concurrency=1 --reporter expanded
```

常规测试跳过此可选截图入口，不要求开发机安装 Windows 字体。设计回归另见 gallery_design_test.dart 和 gallery_navigation_design_test.dart，涵盖实际对比度、主题插值、手势、莫奈刷新、金额几何及系统安全区。
