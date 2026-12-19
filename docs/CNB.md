# 在 CNB 下载、发布 TrafArch 和维护 transit

[最新发布页](https://cnb.cool/TrafArch/TrafArch/-/releases/latest) · [全部版本](https://cnb.cool/TrafArch/TrafArch/-/releases) · [下载二维码原图](../.github/assets/cnb-release-qr.png) · [流水线配置](../.cnb.yml)

## 现场安装

用手机浏览器打开最新发布页，**只需下载并安装一个 APK**。发布说明顶部依次列出 `arm64-v8a`、`armeabi-v7a`、`x86_64`、`Universal` 和 SHA256 校验清单的下载链接。每个安装包旁都标有大小。知道设备架构时可选较小的对应包，拿不准时选包含三种架构的通用包。旧版没有直链时可在附件区按文件名查找。安装需要 Android 8.0 及以上版本，读取实体卡需要 NFC。

投屏或印刷时使用[固定二维码](../.github/assets/cnb-release-qr.png)，保留四周白边。它指向最新发布页。每次活动前用未登录 CNB 的手机扫描一次，确认版本、APK 附件及校验清单。若页面还显示旧版，请检查下面的发布流水线。历史版本可能只提供分架构安装包。

四个 APK 共用一份 `SHA256SUMS-构建号.txt`，每行对应一个文件。手动安装无需下载附件列表末尾的 `latest.json`。把下载的 APK 和同一版本的校验清单放在空目录中，进入该目录执行以下命令。使用 GNU sha256sum 时，加上 `--ignore-missing` 即可只核对已下载的包。若下载了全部四个包，去掉该参数即可同时检查是否缺包。

```bash
sha256sum --ignore-missing -c SHA256SUMS-*.txt
```

在 Windows 上可用 PowerShell 计算 SHA256，按文件名与清单中的值逐一比较。

```powershell
Get-ChildItem -File -Filter 'TrafArch-*.apk' | Get-FileHash -Algorithm SHA256 | Format-List Path, Hash
```

## 应用更新清单 latest.json

[完整对接样例](examples/latest.json)使用 [2337 的实际附件](https://cnb.cool/TrafArch/TrafArch/-/releases/tag/v2.0.0-beta.5-2337)和 2336 至 2337 的 Git 历史生成，便于独立调试。历史 Release 保持原样。自动发布从采用该流程的第一个新版本开始提供清单。

检查更新时只请求一次最新清单。选定版本后，下载地址固定使用清单里的 `app.tag` 和所选架构的 `file`，避免下载期间 Latest 变更导致不同版本的文件混用。

```text
https://cnb.cool/TrafArch/TrafArch/-/releases/latest/download/latest.json
https://cnb.cool/TrafArch/TrafArch/-/releases/download/{tag}/{file}
```

文件使用 UTF-8 编码，大小上限为 256 KiB。第一版沿用[现有清单的基础字段](ARCHITECTURE.md#cdn-更新契约)，其余字段供应用内下载功能对接。以下路径均相对于 JSON 根对象。

| 字段 | JSON 类型 | 约定 |
| --- | --- | --- |
| `format_version` | 整数 | 固定为 `1`。 |
| `app.build` | 整数 | 四个 APK 实际共用的 Android versionCode。仅当它大于本地版本码时提示更新，允许跳号。 |
| `app.version` | 字符串 | 保留完整 versionName，如 `2.0.0-beta.5`，仅用于展示。 |
| `app.min_sdk` | 整数 | 最低 Android API 等级，当前为 26。发布前逐包核对。 |
| `app.tag` | 字符串 | 本次发布标签，如 `v2.0.0-beta.5-2337`。 |
| `app.download_url` | 字符串 | 该标签对应的 HTTPS 发布页，可用浏览器打开。 |
| `app.apks` | 对象 | 按 `arm64-v8a`、`armeabi-v7a`、`x86_64`、`universal` 提供四项。客户端可按设备 ABI 优先级选取，无法确定时可选通用包。 |
| `app.apks.<abi>.file` | 字符串 | APK 文件名，不含目录。拼接下载地址时将标签和文件名分别作为路径段。 |
| `app.apks.<abi>.bytes` | 整数 | APK 原始字节数。 |
| `app.apks.<abi>.sha256` | 字符串 | APK 完整文件的 SHA-256，64 位小写十六进制。程序可直接核验，无需再下载文本清单。 |
| `app.checksums` | 对象 | `file` 是手动校验清单的文件名，`sha256` 是该文本文件原始字节的摘要。 |
| `app.previous_tag` | 字符串或 `null` | 生成时上一次正式 Latest 的标签。首次发布没有基准，取 `null`。 |
| `app.notes` | 字符串 | 每行一条短提交哈希和标题，以换行符分隔。没有符合条件的提交时为空字符串。 |

更新日志取上次 Latest 提交之后、本次 `CNB_COMMIT` 可达的新增提交，按拓扑顺序从旧到新列出。合并提交和保留下来的 `Merge pull request` 等合并标题会被排除。保留 `ci`、`docs`、`test` 等所有普通提交，包括标题末尾带 PR 编号的提交。首次发布包含截至本次提交的全部符合条件的历史。跨版本升级时，清单只描述最近一次发布区间。

Android 正式入口默认读取此清单。客户端只在 CNB 专用下载器中处理最多三次 HTTPS 重定向，目标限于本仓库的预期地址和 `asset.cnb.cool`。下载时锁定清单标签和文件名，直接使用对应 APK 的字节数和 SHA-256，给手动下载用户的校验清单继续保留。清单本身没有独立签名。客户端另行核对已安装应用与候选包的开发者证书、包名、版本码、最低 SDK 与原生库，最终由 Android 确认安装。见[应用内更新与发版验证](ANDROID_UPDATES.md)。

## 哪些事件会发布

| 触发条件 | 流水线结果 |
| --- | --- |
| GitHub 的 [Sync to CNB](../.github/workflows/sync-to-cnb.yml) 将新的 `main` 提交推到 CNB | CNB 的 `main.push` 启动「发布 Android 通用及分架构安装包」与「更新 transit 知识库」两条独立流水线。 |
| 在 CNB 直接推送 `main` | 同样属于 `main.push`。镜像和人工推送都会生效，请限制主分支写入权限。 |
| 只更新其他分支、推送标签或创建 PR | 不触发自动签名发布。发布创建的标签不会循环触发构建。 |
| 在任意分支点「构建分架构 APK」或「构建 Universal APK」 | 两个按钮共用 `web_trigger_apk`，分别生成三个分架构包或一个通用包。产物上传到对应提交的附件，不会更改 Release 或 Latest。每次执行到版本码分配都会占用一个云端版本码。 |
| 在 CNB 的 `main` 分支详情页点「更新 transit 知识库」 | `web_trigger_update_transit` 复用自动更新的资料校验、索引范围与排队锁。仅更新知识库，不占用 Android 版本码，不构建 APK 或发布 Release。 |

GitHub 的 `CNB_GIT_TOKEN` 只负责镜像同步。CNB 依据收到的分支变动触发，重复同步同一个提交而远端引用未变时，没有新的推送事件。要让新配置生效，需将配置、脚本和生成文档一并合入 GitHub 的 `main`。[CNB 触发规则](https://docs.cnb.cool/zh/build/trigger-rule.html) · [手动触发](https://docs.cnb.cool/zh/build/web-trigger.html)

## 发布流程

1. **共用构建环境。** 自动发布和手动构建复用同一个 [Android 镜像](../.cnb/android.Dockerfile)、[准备脚本](../.cnb/prepare_android.sh)、[Gradle 仓库配置](../.cnb/gradle-repositories.init.gradle)、版本码锁与签名步骤。Pub 先按锁文件离线还原，失败时联网重试一次。两次都使用 `--enforce-lockfile`，还原失败会在分配版本码前中止。
2. **分配唯一版本码。** [reserve_version.py](../.cnb/reserve_version.py) 在 `trafarch-android-version-code` 锁内取源码待用号与云端上次预留号加一的较大值。计数保存在初始提交 `9a6a6736d74aed6de177e256a933f7e87001dd70` 的 [CNB 元数据](https://docs.cnb.cool/zh/repo/annotations.html) `trafarch-android-last-version-code` 中。同一次发布的四个 APK 共用一个版本码。失败、取消或重新构建可能跳号。
3. **构建、签名和验收。** `main.push` 自动发布使用 `APK_MODE=all`，从 `lib/main.dart` 构建一次，由 [Gradle](../android/app/build.gradle.kts) 同时生成通用包和三个分架构包。手动构建仅支持 `split` 和 `universal`。[签名脚本](../.cnb/build_apk.sh) 仅在该步骤还原配置。[成品核验](../.cnb/build_apk.py) 逐包检查实际包名 `com.kajolno.TrafArch`、显示名称 `TrafArch`、启动入口、版本名、版本码、开发者原证书、ABI、ZIP 校验和对齐。全部通过后生成一份 SHA256 清单。Gradle 在临时检出中更新 AppInfo 并预留下一个构建号，不反推 GitHub。
4. **生成标题和说明。** [prepare_release.py](../.cnb/prepare_release.py) 核对四个文件名、构建后的待用号和共用清单，并行复算四个包的 SHA256，按下载顺序逐行比较。缺包、混入其他版本或摘要不一致都会在创建 Release 前中止。清单自身的 SHA256 会传给上传步骤。
5. **生成应用更新清单。** [prepare_latest.py](../.cnb/prepare_latest.py) 通过 [CNB OpenAPI](https://docs.cnb.cool/zh/develops/openapi.html) 获取上次正式 Latest，解析标签实际指向的提交，必要时补齐浅克隆历史。脚本复用已核验的四行摘要，生成 `build/latest.json`，把该文件自身的 SHA-256 传给上传步骤。接口异常、标签无法解析、历史不完整或文件超限时中止发布。
6. **按顺序上传。** 检查标签没有被占用，再使用 [git:release](https://docs.cnb.cool/zh/build/internal-steps/git/release.html) 建立非 Latest 的预发布。[上传脚本](../.cnb/upload_release.py) 再次比对 JSON、校验清单和四个安装包的信息，依次上传 `latest.json`、SHA256SUMS、Universal、x86_64、armeabi-v7a、arm64-v8a。CNB 目前把后创建的附件排在前面，同一秒创建的文件可能交换位置。申请上传地址和确认上传两个环节各自保持至少 1.1 秒间隔，传输已耗用的时间计入间隔。
7. **核验预发布。** 上传脚本分别复用 API 和对象存储连接，仅向指定的仓库 API 发送令牌。脚本在传输中重新计算摘要，每个文件匹配后才确认。六个附件上传完成后按 ID 回查同一预发布，核对标签、状态、附件数量、文件名、大小、顺序、创建时间和服务端提供的 SHA256。核验失败则中止发布，保留预发布和原 Latest。手动构建仍用 [cnbcool/attachments](https://cnb.cool/cnb/plugins/cnbcool/attachments) 上传提交附件。
8. **发布下载链接。** 远端核验通过后，以 `overlying: true` 在原 Release 上更新说明、保留附件。下载链接使用本次发布的标签，历史版本始终指向各自的文件。正文链接和清单按 [构建脚本](../.cnb/build_apk.py) 中 `VARIANTS["all"]` 的顺序生成。自动发布用 `trafarch-main-release` 锁排队，仅当远端 `main` 仍指向本次提交时才申请标记为 Latest。

以已通过 APK 核验的 `2.0.0-beta.5+2297` 为例，只有标题会简写 `beta.5`。

| 项目 | 示例 |
| --- | --- |
| 标题 | `TrafArch 2.0.0-beta5(2297)` |
| 标签 | `v2.0.0-beta.5-2297` |
| 64 位 ARM | `TrafArch-2.0.0-beta.5-2297-arm64-v8a.apk` |
| 32 位 ARM | `TrafArch-2.0.0-beta.5-2297-armeabi-v7a.apk` |
| 64 位 x86 | `TrafArch-2.0.0-beta.5-2297-x86_64.apk` |
| 通用包 | `TrafArch-2.0.0-beta.5-2297-universal.apk` |
| 共用校验清单 | `SHA256SUMS-2297.txt` |
| 构建后临时检出的下一号 | `2298` |

## Android 构建参数与计时

分架构、Universal 手动构建和 `main.push` 自动发布共用[准备脚本](../.cnb/prepare_android.sh)。脚本将下列固定配置写入本次流水线的 `$GRADLE_USER_HOME/gradle.properties`，不改变本机开发设置。

| 参数 | CNB 固定配置 |
| --- | --- |
| Gradle 最大并行工作数 | `org.gradle.workers.max=64` |
| Gradle 最大堆内存 | 16 GiB（`-Xmx16G`），使用 Parallel GC |
| R8 线程池大小 | `android.r8.threadPoolSize=48` |
| [Kotlin 编译方式](https://kotlinlang.org/docs/compiler-execution-strategy.html) | 独立 Kotlin Daemon（`kotlin.compiler.execution.strategy=daemon`） |

准备阶段的 `[cnb-perf] mode=...` 行应包含 `workers=64 heap=16GiB r8=48 kotlin=daemon`。比较耗时时，按构建模式区分新建镜像、换节点首次运行和热缓存复跑，分别记录从流水线启动到核验完毕、上传验收完毕、流水线结束的耗时。自动发布全程还包含摘要复核、标签检查、预发布、Latest 判断、缓存合并和容器清理。

签名核验后，手动构建在上传提交附件时显示耗时汇总，自动发布在核对摘要时显示同一份汇总。内容包括 Kotlin 和 Java 缓存命中数、R8、Flutter Hooks 和 Kernel 耗时，以及确认复用后三种架构中最慢的 AOT 耗时。只使用固定标签、计数和保留一位小数的秒数，缺失的计时标为 `n/a`。若构建页没有展开这些输出，可在日志中查找 `gradle_timing`、`flutter_timing` 和下列分项。计时不参与版本码分配、附件核验或 Latest 判断。

在全量日志中搜索 `[cnb-perf]`，可按以下顺序判断耗时来源。

| 日志 | 读法 |
| --- | --- |
| `populated`、`Gradle wrapper`、`Maven cache`、`Pub cache`、`Pub offline hit`、`Pub elapsed` | 区分节点已有目录、镜像依赖、离线成功和联网回退。目录有内容不代表 Gradle 命中任务缓存。 |
| `Gradle classpath indexes` | 记录从公开依赖镜像还原的内容摘要索引数，正常为 2。索引缺失时 Gradle 自行重算。 |
| `Gradle phases`、`initToGraph`、`Gradle tasks`、`JVM GC` | 初始化分为加载、项目配置、任务图生成。对照并行配置、任务缓存恢复数和垃圾回收耗时。[Gradle 初始化脚本](../.cnb/gradle-build.init.gradle) 列出耗时最长的 15 项，起点相对首个任务。 |
| `:app:compileReleaseKotlin`、`:app:compileReleaseJavaWithJavac` | 相同原生输入在新工作区恢复时应看到 `cached`。代码、依赖、变体或编译器配置变化后，正常重编显示 `executed`。 |
| `:app:compileFlutterBuildRelease`、`:app:minifyReleaseWithR8`、`:app:packageRelease` | 这三项和上面两个编译任务只要进入任务图就单独记录一次。用起始偏移加上耗时得到结束位置，检查 Flutter、R8 与签名打包的间隔。 |
| `reasons` | 把 Gradle 提供的重跑原因归类为缺少历史、输入或输出变化、强制执行等。新工作区常见 `no-history`，仅凭这一项无法确定任务缓存键为何变化。日志不输出原始原因、属性值和输入路径。 |
| `Flutter target`、`Flutter build including Gradle`、`Verified and staged` | 分别记录 Flutter 目标耗时、整个构建命令耗时和核验整理耗时。并行任务可能重叠，Flutter 目标也包含在构建命令中，避免相加。 |
| `Release upload`、`Release verified` | 依次记录各附件耗时和尝试次数，以及五附件上传验收总耗时和实际补足的等待时间。总耗时已包含等待。日志不记录上传地址、令牌或服务器响应正文。 |

[CNB 镜像缓存](https://docs.cnb.cool/zh/build/internal-steps/docker/cache.html) 分为两层。基础镜像包含 JDK、Flutter 工具、引擎和 Android SDK。[BuildKit](https://docs.docker.com/build/buildkit/) 可并行下载解压 Flutter 和安装 Android 工具。上层[依赖镜像](../.cnb/dependencies.Dockerfile)以基础镜像、锁文件、Wrapper、Gradle 构建文件和预热脚本为依据。只改版本码时两层都能复用，更新锁文件时仅刷新上层。首次建立基础镜像会等待推送完成。

[预热脚本](../.cnb/prewarm_android.sh)在独立构建阶段校验 Gradle 发行包并解析 Release 公开依赖。最终镜像只从该阶段取回 Pub、Wrapper、Maven 及两份公开依赖的摘要索引。准备阶段直接读取匹配的 Pub 依赖，离线未命中时切换到可写节点目录。Gradle 使用只读镜像依赖和节点补充缓存，正常构建仍检查完整依赖图。

Gradle 9.7.1 的 Kotlin DSL 编译与资源快照索引按内容摘要查找，可减少新容器重复分析插件 JAR 的工作。每次只将 `kotlinDslCompileAvoidanceClasspathHashCache.bin` 和 `resourceHashesCache.bin` 复制到临时目录。普通文件记录 `fileHashes.bin`、锁和执行历史不进入镜像。升级 Wrapper 时同时更新脚本中的发行包版本、官方 SHA256，复核索引格式与路径。

准备和打包命令使用 `--no-version-check` 和 `FLUTTER_SUPPRESS_ANALYTICS=true`，跳过 Flutter 工具的新版本查询和用量上报。应用自身的版本码、Firebase 配置与用户隐私开关保持原样。

[节点缓存](https://docs.cnb.cool/zh/build/pipeline-cache.html) 按事件分组，手动构建与自动发布分别积累。每次只合并一个写时复制卷，按目录存放补充依赖、Gradle 任务缓存、脚本编译、生成的 Gradle JAR 和依赖转换结果。用户级 Gradle 配置和缓存链接只通过本次流水线的临时数据卷在 Android 任务间共享。签名临时目录、工作区、`build/` 和用户级配置均不写入持久卷。

准备脚本只在 CNB 容器内启用 Gradle 多项目并行和 Kotlin 增量编译。新工作区缺少上次的 Kotlin 编译状态时，仍需首次编译或从任务缓存恢复。保留本机 Windows 设置，继续关闭配置缓存，让每次打包都重新读取版本码。应用的 Release 签名检查、Google 服务配置处理和最终打包任务不从 Gradle 任务缓存恢复。

### 跨版本码复用原生编译结果

应用模块关闭自动生成的 `BuildConfig`，避免把每次变化的 `VERSION_CODE` 作为 Kotlin 和 Java 的源码输入。[应用构建脚本](../android/app/build.gradle.kts) 根据 Android 变体的 `debuggable` 选择一份 `NfcLogBuildFlags`。Debug 和 Profile 保留调试能力，Release 关闭原始日志，所有变体均排除 FeliCa 原始帧。版本码继续从 `pubspec.yaml` 写入 Android 清单和 Dart 的 AppInfo。每次构建仍按所选模式签名并逐包核验实际版本码。

本机已有 Flutter 插件清单、Android SDK、Gradle 发行包和编译依赖时，可运行 `python -X utf8 .cnb/check_kotlin_cache.py`。检查使用两个版本码不同的临时项目，验证第二次编译能从 Gradle 任务缓存恢复。两个项目只运行原生编译任务，不打包、不使用签名材料、不消耗仓库构建号。

### R8 与 Flutter Hooks

当前 AGP 的 `minifyReleaseWithR8` 可使用 Gradle 任务缓存。四包构建的四个版本码、已链接资源和待打包清单均参与缓存键计算。即使 Kotlin 和 Java 都命中缓存，版本码变化仍会让 R8 重新执行。保留这些输入和资源压缩检查。

需要复查时运行 `python -X utf8 .cnb/check_kotlin_cache.py --r8`。三个临时项目只共享本次新建的任务缓存，分别使用 `31001 → 31002 → 31001`。Kotlin 和 Java 应依次显示 `executed → cached → cached`，R8 应显示 `executed → executed → cached`。最后一次用于确认相同版本确实能够复用缓存。检查排除 Flutter 编译、签名和 APK 打包，仅输出任务耗时和状态。这里的版本号不占用 CNB 计数器。

Flutter 3.47.6 可以并行调度 `build_hooks` 和 `kernel_snapshot_program`。比较 Hooks 优化时要看 `compileFlutterBuildRelease` 的总耗时。预编译的原生库仍由依赖校验内容摘要，节点持久卷不保存项目的 `.dart_tool/hooks_runner`、签名材料或工作区。

### 同一版本的 Flutter 和 Android 并行预热

两个 `web_trigger_apk` 手动按钮和 `main.push` 四包任务共用并行预热。三种模式都编译 ARM、ARM64 和 x86_64，区别在于正式打包时的输出组合。

| 入口 | Flutter 参数 | 正式产物 |
| --- | --- | --- |
| 分架构 APK | 传入 `--split-per-abi` | 三个独立 APK 和分架构校验清单，上传到本次提交 |
| Universal APK | 省略 `--split-per-abi` | 一个包含三种架构的 APK 和通用包校验清单，上传到本次提交 |
| `main.push` | 传入 `--split-per-abi`，另启用 Gradle 的通用包输出 | 四个 APK 和共用校验清单，进入自动发布流程 |

分配版本码后，[构建脚本](../.cnb/build_apk.py)先在本次工作区把 AppInfo 的版本名和构建号同步为已分配的值。为取得 Flutter CLI 实际传入的参数，脚本在临时工作区用[启动脚本](../.cnb/gradle_release.sh)转发 Gradle 调用，退出时恢复原始 Wrapper。预热只接受与当前模式匹配的编译参数。

1. 预热轮次调用原始 Wrapper 执行 `:trafArchWarmRelease`。[Gradle 初始化脚本](../.cnb/gradle-kernel.init.gradle)启动 Flutter 的 Kernel、Hooks 和三种架构的 AOT 编译，同时让 Gradle 处理 Android 资源、原生编译和 R8。这个轮次单独排除两个 Flutter 任务，避免重复编译，只生成中间文件。
2. 等待两边退出后，原始 Wrapper 按 Flutter 的完整参数执行 `assembleRelease`。正式任务保留 Flutter 编译和资产复制的依赖关系。Gradle 和 Flutter 重新判断每项输入是否变化，必要时重编。只有正式轮次负责打包和签名，无论生成几个 APK，构建号都只递增一次。各模式逐包验收通过后才上传，手动任务不创建标签或 Release，也不修改 Latest。

提前启动的 Flutter 子进程只继承工具链所需的环境变量。子进程报错时由正式 Flutter 任务重新判断是否需要编译。进入等待阶段超过 90 秒会终止子进程，无法确认退出或 Gradle 预热失败时停止构建。签名材料、Flutter 的编译目录和本次计时文件都不进节点持久卷。

日志中的 `lead` 是启动子进程到 Gradle 开始等候之间的时间，`wait` 是剩余等待时间。R8 只有在正式任务确认复用时才展示预热耗时。AOT 需要三个目标全部确认复用，汇总取最慢一项。两个阶段的详细计时都保留，实际收益以完整流水线耗时为准。

升级 Flutter、变体或最低 Android 版本时，重新核对实际传入的编译参数。在[流水线配置](../.cnb.yml)的共享环境 `androidEnv` 中，将 `TRAFARCH_PARALLEL_RELEASE` 改为 `"0"` 可退回仅提前编译 Kernel 的模式。将 `TRAFARCH_EARLY_KERNEL` 改为 `"0"` 可关闭两种预热。共享配置对三个入口都生效。

## 签名权限与发布排查

签名步骤通过 [CNB 密钥仓库](https://docs.cnb.cool/zh/repo/secret.html) 的 `imports` 引用 `TrafArch/taKeystore` 下 `main/androidSigning.yml`。要允许自动发布，请核对该仓库对 `TrafArch/TrafArch` 的 **main 分支 push 事件**授权，同时保留原有 `web_trigger_apk` 授权。无需把签名值填进本仓库或 GitHub Actions。

| 变量 | 临时用途 |
| --- | --- |
| `KEYSTORE_JKS_BASE64` | 开发者签名库 `upload-keystore.jks` |
| `KEY_PROPERTIES_BASE64` | 临时 `key.properties`，签名库路径指向同目录 |
| `GOOGLE_SERVICES_BASE64` | `google-services.json`，须包含当前 Android 包名对应的客户端 |

临时文件和 Firebase 链接在签名脚本退出时清理。发布步骤仅传附件和公开版本信息。应用内 Firebase 分析受首次确认与隐私设置控制。

| 现象 | 核对位置 |
| --- | --- |
| 同步后没有流水线 | 比对 GitHub 和 CNB 的 `main` 提交、该提交内的 `.cnb.yml`、镜像运行结果及跳过 CI 的标志。 |
| 版本分配、签名或发布失败 | 检查推送身份对应的元数据、标签、Release 和附件写入权限，以及密钥仓库的事件范围。不要在日志中打印环境变量或密钥内容。 |
| Release 显示上传中 | 先检查上传、远端验收和最终发布步骤。网络异常时脚本最多尝试三次，确认响应丢失时先回查远端。若附件不符，应保留预发布并查明原因。整条重跑会使用新号，已有标签不会被覆盖。 |
| 本地包无法覆盖云构建版本 | 核对原签名和实际 versionCode。本地发版需选用高于最新云端预留号的版本码。先备份卡包，直接卸载可能丢失数据。 |

升级构建环境时保持 Android 工具版本和核验脚本一致。CNB 镜像中的 UID/GID 应在 0–65535 范围内，解压 Flutter 时保留 `--no-same-owner`。Gradle 发行包及 Maven 依赖可复用缓存。[构建环境](https://docs.cnb.cool/zh/build/build-env.html) · [流水线缓存](https://docs.cnb.cool/zh/build/pipeline-cache.html) · [常见问题](https://docs.cnb.cool/zh/faq.html)

## 更新 transit 知识库

在 [CNB 仓库](https://cnb.cool/TrafArch/TrafArch)主页点击 transit 按钮，或在 Issue / PR 中输入 `@TrafArch/TrafArch(transit)`。请用公开原码提问，不要附原始读卡日志、完整卡号或个人行程。

| 检索样例 | 可核对的结果 |
| --- | --- |
| 福州滨海中央商务区有几个 TU 站码？ | [6 号线 `39100648` 与滨海快线 `39101543`](transit-data/tu/region-32.md)。 |
| 南京 S4 线和佛山广佛线各借用哪里的图标？ | [南京](transit-data/lines/3010.md)共用滁州宁滁线，[佛山](transit-data/lines/5880.md)共用广州广佛线。 |
| 厦门有 9 号线图标就能查到站点吗？ | [厦门](transit-data/lines/3930.md)分别列出参考表和 SVG，不能用素材推断站点或开通状态。 |
| 深圳终端后缀 `24000002` 能否一直匹配 M292？ | [CU 5180 历史记录](transit-data/cu/bus_routes-5180-05.md)带时间上限、交易类型、站点缺失和查询开关条件。 |
| 交通联合和八达通卡面标志从哪里来？ | [品牌标志来源](../assets/gallery/BRAND_SOURCES.md)保留来源与处理方式。 |
| 南京上秦淮西与无锡锡士路的站码是什么？ | [南京 3 号线 `3010000700EF`](transit-data/tu/region-7.md) 与[无锡 4 号线 `302004002C`](transit-data/tu/region-24.md)。 |
| 重庆璧铜线深色图标的文件名是什么？ | [重庆线路图标](transit-data/lines/6900.md)列出 `6900_Line_72_black.svg` 及对应摘要。 |

[生成器](../.cnb/transit_knowledge.py)只读打开 TU、CU 和独立公交资料，核对 TU／CU 发布清单与两处深圳历史映射，并根据线路映射、SVG 和城市标志生成可检索的 Markdown。修改参考包、图标、地铁标志映射、色板或收录的技术版本后，从根目录执行以下命令。

```sh
python -X utf8 .cnb/transit_knowledge.py
python -X utf8 .cnb/transit_knowledge.py --check
python -X utf8 -m unittest discover -s .cnb
```

把生成的 [docs/transit-data](transit-data/README.md) 与来源改动一起提交。只改 SVG 而路径不变时，也要刷新摘要。`--check` 只报告差异，不会更新文件。CNB 在 `main` 校验通过后执行 [knowledge:update](https://docs.cnb.cool/zh/build/internal-steps/knowledge/update.html)，按明确列出的文档范围索引，关闭 Issue 同步。首次新增索引范围会触发全量重建。

索引前的测试会展开 `include` 中的文件模式，核对匹配结果是否恰好覆盖全部生成页面和 12 份指定公开文档。新增同前缀的文档可能使范围检查失败，请先核对实际文件清单。当前筛选条件按逗号连接后为 246 字节，沿用本仓库已成功创建索引的配置长度。

知识库任务使用独立的 `trafarch-transit-knowledge` 锁排队。若写入前主分支已有更新，[`skipIfModify`](https://docs.cnb.cool/zh/build/grammar.html) 会跳过旧提交的索引步骤。请查看最新提交的任务结果。角色从默认分支的 [NPC 配置](../.cnb/settings.yml) 读取。[角色配置说明](https://docs.cnb.cool/zh/repo/settings-npc.html)

## 维护入口

| 需要改动的内容 | 对应文件 |
| --- | --- |
| 分支按钮文案、模式和事件 | [.cnb/web_trigger.yml](../.cnb/web_trigger.yml) |
| 流水线名称、步骤、附件和知识库范围 | [.cnb.yml](../.cnb.yml) |
| 自动发布摘要、应用更新清单、上传和远端核验 | [prepare_release.py](../.cnb/prepare_release.py)、[prepare_latest.py](../.cnb/prepare_latest.py)、[upload_release.py](../.cnb/upload_release.py) |
| NPC 名称、提示词、默认角色、入口及工作空间按钮 | [.cnb/settings.yml](../.cnb/settings.yml) |
| 城市与线路映射规则、补录依据、重绘记录 | [线路与图标说明](LINE_ASSETS.md) |

更改 `web_trigger_apk` 事件名须同步核对密钥仓库授权。更改 NPC 名称时同步更新 `defaultRole` 和提示词中的自称。
