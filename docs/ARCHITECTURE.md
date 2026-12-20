# TrafArch 架构与代码所有权

## 2.x 界面与实卡接入

正式入口 `lib/main.dart` 和实卡测试入口 `lib/main_gallery.dart` 均通过 `LegalConsentGate` 显示 2.x 协议确认页，由 `TransitCardAnalyzerApp` 创建并管理 `AppDependencies` 后直接进入 2.x 实卡界面。实卡测试入口关闭自动更新检查。`InternalPreviewApp` 直接打开 2.x 样例，与实卡会话及真实档案隔离。

2.x 的主题、四项导航和读取交互位于 `lib/gallery/`。`_GalleryLiveRead` 连接实卡界面与 `AppDependencies`。首页首次启动时按需订阅档案。读卡或恢复现场后，`watchArchiveRowsForRead` 仅向界面返回当前指纹和行旅录应用证据匹配的档案。卡包通过 `watchWalletIndex` 读取排序和标识字段，已挂载的列表行另外读取展示所需的摘要和卡面。查看某张卡的详情时，`watchArchiveRowsForDetail` 加载所选卡及其配对档案。首页、行程和专家记录展示当前 `CardSessionSnapshot` 的投影。保存、改名、删除、冲突策略、导入导出、诊断和设置仍交给既有业务层。专家的「交通数据解析」直接消费业务层解析结果：余额、币种、卡种与机构字段并入固定展开的「交通应用信息」；0x1A 轨道／公交保留各自原有展开卡，全部 0x1E 记录合并到一张卡并按记录分组，交易明细也合并到一张卡并按交易分组，两类记录整体保持过程记录在前。CU 文件字段继续按 2.x 展开卡片展示。未知值不补猜。失败重读可在首页保留上次摘要，但本次行程和专家不展示旧证据；关闭失败、取消和迟到响应仍由现有会话屏障隔离。

行程卡片的两端线路标识由 `gallery_rail_line_badge.dart` 统一显示。实时读取时，`gallery_live_read.dart` 把已确认的端点城市系统、城市代码和名称写入展示记录；历史快照仍从已保存的端点证据恢复，不在查看时重查数据库。[线路目录](../lib/gallery/gallery_rail_line_catalog.dart)从已下载的视觉资料读取图标索引、SVG 和备用色板，支持线路别名、跨城共用与 `_black.svg` 深色版。CU 到 TU 的转换只用于定位展示素材。[线路图标展示](LINE_ASSETS.md)说明素材选择与降级方式。缺少 SVG 时，行程依次使用视觉包中的指定色、色板或通用徽章。应用内知识库保留线路文字。

线路图标、线路色号和城市地铁 Logo 由同一个视觉包提供。应用从已校验的本机副本读取 SVG 和配色，未下载时使用通用图标。RMG Palette 的[来源与许可](../third_party/railmapgen_palette/README.md)单独保留。

实卡卡包与详情沿用原预览的卡面、列表、统计和冻结交易组件，档案来源是 `SavedCard` 与 `ArchiveHistory` 投影。删除走现有确认流程，导出按当前卡或完整档案写入用户选择的 SAF 位置。消费统计按整数最小单位汇总明确的同币种扣款，同一份历史在详情内复用扣款投影。CU 复用冻结金额与镜像过滤，未知时间、币种和 Suica 余额差保留原义。行程按日期分组，同一组内的票据随滚动构建。业务设置使用 `SettingsController`。自定义卡面和裁切参数保存在应用私有目录，已持久化的卡面缓存最多保留 64 项、合计 16 MiB。手动排序在本次会话生效。

进入实卡界面时，`FileGalleryFaceStore` 枚举本机卡面文件，`walletFaceCandidates` 按卡包顺序一次性查询最多 8 张匹配卡片的标识和展示字段。后台逐张恢复图片，在屏幕外按列表布局解码并分析裁切，首页呈现无需等待。此过程不订阅卡包、不读取流水。预加载沿用 16 MiB 的原图缓存上限，优先保留靠前的卡面。卡包首批列表行复用同一份文件读取和亮度结果，提前进入时至多等待 1 秒。内存压力或界面销毁会停止后续预加载。

读卡结束后，`_GalleryLiveRead` 在整理阶段等候当前指纹的档案查询。更新已有档案时，会核对本次采集批次，避免临时标识先于正式卡片显示。品牌资源和卡面恢复并行执行，首页大卡按自身裁切准备原图和字色，再发布成功状态。档案等候和卡面准备各有 1 秒的回退上限。整个过程沿用原有 NFC 关闭时机。

交通联合消费统计沿用逐批次行程配对和跨批次合并结果。钱包明细之外的应用或过程记录有独立的扣款、币种与时间依据时，也可进入对应日期的统计。卡包详情和读卡后匹配档案时，大档案的 JSON 解码与行程整理交给后台 isolate。首页按本次快照、透支设置和配对的导入档案复用已整理的流水，后台结果仅应用到仍在查看的读取或卡片。

卡包先按索引绘制可点按的卡面，`walletPreview` 用同一条 SQLite 查询读取卡片摘要与身份相符的行旅录信息，避免多次往返占用详情查询的连接。列表的临时快照只从 `recordProvenance` 对象提取卡面核验需要的 `rawApplicationSerial`，保留缺失、显式空值与原码的差别。最新快照没有观察到余额时，按原档案中的来源恢复余额，大档案交给后台处理。

行旅录快照按导入顺序追加。卡包列表除最后一份卡片与应用摘要外，仅提取历史钱包身份、读取时间、余额及余额响应，交由详情所用的余额规则核对。旧快照的其他应用响应、原始记录和交易明细不随列表查询返回。

首页首帧显示后，`_WalletDetailPreloader` 等待空闲时段，通过 `walletDetailCandidates` 只取卡包顺序最靠前的 3 个标识，不依赖卡面文件，也不订阅全部卡片。首次进入卡包后停止首页任务，按首批索引保留仍在前列的结果与已开始的计算。卡包停稳后按可见顺序补齐至多 4 张，另保留最近打开的一张。滚动、切页、弹层、读卡期间及应用在后台时暂停追加任务。离开卡包或收到内存压力时释放缓存。

首页与卡包共用一个队列，每次只准备一张卡。`walletDetailInput` 仅读取未标脏、档案原文与最近快照合计不超过 2 MiB 的单卡数据。在同一个后台 isolate 中完成解码、行程配对和交易整理，不提前向控制器发布流水。点按时若预取仍在等原文，前台直接查询，若已在计算则接续该任务。

`watchArchiveRowsForDetail` 先订阅两张业务表的更新。每次打开或变更时，独立卡用一次 SQLite 查询同时核对卡片字段、原文、脏标记和导入索引。只有原始输入与透支设置一致，且能排除关联导入时才复用流水。待建索引、反向匹配、竞争导入、回退批次和档案变化都走完整事务。每次独立恢复可编辑的卡名与卡图，请求序号隔离快速返回和重开的后台结果。

详情与统计通过 `presentArchiveJourneys` 直接整理原始批次，有批次时省去汇总记录的第二份展示对象。交易原文、批次、行程端点和时间索引只用于缩小候选范围。完整配对、部分读取、金额证据及多义冲突继续按各自的规则核验。需要原始逐条展示的调用方仍使用 `presentArchiveTrips`。

专家页的“芯片提供机构”和“IC卡提供机构”由 `assets/data/card_provider_registry.json`
提供名称。该 JSON 保留源工作簿 SHA256、149 条来源行和重复备案码；运行时由
`KnowledgeBase` 与参考数据同时加载；TU、CU 缺失时独立降级，不从安装包恢复参考库。
`ResetProviderParser` 按已知复位布局读取两字节 HEX 备案码。交通联合部分实卡
的 ATS 历史字节以 `4D 54` 开头，第 3–4 字节是芯片备案码，第 7–8 字节是 IC
卡备案码。解析器兼容 PC/SC 的 `3B 8n 80 01` 封装，并校验历史字节长度和 TCK。
`CardProviderResolver` 分别查表，明确提取但未收录的备案码显示为「未知（备案码）」，
数据缺失或布局未识别时显示「未提供」。重复备案码列出所有匹配机构。专家的「信息获取」使用统一的展开卡、字段行、间距和主题颜色。

扫码使用 `QrReadContent`、`QrAcquisition` 与 `QrController`。`AppDependencies.runQrAcquisition` 先等待读卡 NFC 会话关闭，并独占相机／相册获取；离开路由或内存恢复使在途结果失效。2.x 知识库以当前 `KnowledgeBase.packagePaths` 启动后台只读索引；已校验包的实例变更后废弃旧索引，独立预览加载器不参与实卡路径。2.x 的主要页、档案详情、扫码和设置映射为现有恢复路由；恢复只展示冻结读卡证据，不重查参考库或自动归档。诊断由既有 `DiagnosticsController` 写本机文件，反馈只打开用户主动选择的外部链接。

`InternalPreviewApp` 承载样例模式：`GalleryApp` → `GalleryController` / `GalleryQrController` → 合成 fixtures，不连接真实读卡或档案。以下样例、模拟场景和设计回归说明只适用于该宿主的测试路径，不适用于 `lib/main_gallery.dart` 的实卡构建。

Gallery 的关于区内联在设置页，问题反馈使用独立页面，贡献者和许可详情使用半模态。许可按需读取 Flutter `LicenseRegistry`。公开联系地址集中在 `shared/app_support.dart`，现有设置页复用。`InternalPreviewApp` 仅注入用户点击时打开公开网页／邮件应用的回调：网页使用既有 `FeedbackBrowser`，邮箱使用 `url_launcher`。不自动访问外链，也不传递卡片、日志或档案数据。底栏共享一个 180ms 水平滑动胶囊，主页面按底栏顺序以 200ms 横向切换，跨项直达目标。子页面、二维码获取视图与弹层由稳定标识的只读导航栈驱动真实 Navigator 路由，退出内容保留自身展示上下文并停止交互；专家页列表和横向页签使用稳定滚动标识。

Gallery 运行时样式由 GalleryPalette／GalleryTokens、GalleryTypography 和 GalleryCardFace 集中定义，资源和业务样例保持独立。Android 12 及以上的原生开屏由 `LaunchTheme` 直接引用系统中性色与强调色。Flutter 首次协议动画和主界面通过 dynamic_color 1.9.x 共用系统取色逻辑，主界面在前台恢复时刷新。全局主题一次性应用，首页 SVG 标志映射有效主题色，不接入业务数据库或 NFC。当前规则见 [2.x 设计规范](../design.md)，历次取舍见 [设计记忆](DESIGN_MEMORY.md)。

底栏点按或悬浮栏拖选提交后触发同级页面转场。正文组件各自处理横向手势。页面按稳定 key 构建并沿用 PageStorage，底栏胶囊保留平滑移动，专家内部标签只点击选择，其横向滚动独立消费手势。底栏、列表留白与提示条共用 GalleryNavigationLayout，从根 viewPadding／viewInsets 计算系统导航避让，键盘高度仍由 Scaffold 单独处理；两种底栏按钮行均在系统安全区之上。

可见底栏目的地由 `GalleryController.visibleMainPages` 明确列出首页、行程、专家、卡包四项，不依赖枚举数量计算。足迹前端、主页面分类和冻结场景保留供内部预览，用户场景列表通过 `visibleScenes` 隐藏足迹，不提供设置开关。下沉选中指示器固定使用当前主题色，仅对 alpha 动画，避免透明黑颜色插值造成灰黑中间帧。

`assets/gallery/fixtures.json` 保存内部样例场景、合成卡片、二维码和固定演示时钟。`dev/gallery/extract_demo.cjs` 提取时会丢弃设计稿中的交通知识库快照。样例不含地区、线路或站点目录。正式界面使用本机已启用的资料，界面回归测试用临时生成的示例数据。

Gallery 预测性返回使用 Flutter 公开的手势生命周期与自定义 PageRoute／PopupRoute：子页面水平跟手，抽屉向下跟手，取消恢复当前路由，提交从当前进度完成并仅返回一次。手势取消不取消二维码获取，真正返回时才取消；获取在手势中完成或场景重置时使旧手势失效。系统减少动画、关闭选项或不支持时保留普通返回，根主页面退出仍由系统处理。

`InternalPreviewApp` 通过既有 `SettingsStore` 注入 `GalleryPreferences` 的读写回调，新增 `gallery_predictive_back_enabled` 文本键（默认开启），不创建数据库。偏好跨新版会话及应用重启保留，读写失败在设置中显示重试入口，串行保存及修订标识防止迟到结果覆盖新选择。Gallery 不直接访问文件；其余新版样例状态仍不持久化。底栏文字、图标使用统一显式颜色动画与固定字重，无投影或触摸状态描边，键盘焦点单独绘制。

Gallery 周统计在独立展示模型中按固定演示周汇总，使用样例的明确币种及最小货币单位；只统计有明确日期的对应币种扣款。人民币／港币保留两位小数，日元使用整数；未知币种保留不可用，不从真实卡号、地区或当前时间推断。

卡包列表与共用大卡面通过纯展示帮助模型 `GalleryBalancePresentation` 分离币种与数字，输入现有余额文本和明确币种代码，统一显示 CNY ¥、JP￥、HK$、USD $、MOP ¥。裸 ¥／$ 不补猜币种；原余额字段、交易明细、导出与周统计接口不受展示格式影响。

Android Gradle 根据 Dart target 的文件名识别 2.x Gallery 构建。Gallery 默认应用 Google Services 插件并包含 Firebase Analytics 依赖；需要完全离线的预览包时可通过 Gradle 属性 `galleryAnalytics=false` 显式关闭。包名、显示名称、原签名和每次打包预留下一构建号的流程保持统一。详见 [GALLERY.md](GALLERY.md)。

Android 版本码直接使用 pubspec 的构建号，`force-version-code-ignoring-abi=true` 固定关闭 Flutter 拆分 APK 的 ABI 偏移；Gradle 拒绝用 false 覆盖，避免 AppInfo、更新比较与安装版本码分离。2.x 关于页显示 `AppInfo.buildNumber`，不再对历史 4xxx 产物额外加减 2000。打包前同步 AppInfo、成功打包后预留下一号的机制继续沿用；测试和配置检查不消耗号码。可通过 `dev/gallery/verify_version_codes.gradle` 只读核对 Debug／Profile／Release 各输出的配置版本码，最终交付仍须以 APK/AAB 清单为准。

## 八达通本地余额读取

逐应用探测的结果列表将八达通 FeliCa 排在交通联合前。NFC-F 通过 Polling 选择系统 `8008`（请求系统码），以该系统返回的 IDm 执行 Request System Code，再用 Read Without Encryption 读取服务 `0117` 的块 0。普通八达通只需 NFC-F。全国通同次读取保存两种应用的独立证据，香港账户使用 HKD，TU 交易及 TU 侧读到的金额使用 CNY。

Android 开始普通读卡时重新启动寻卡，同时轮询 NFC-A、B、F、V。系统先交付 ISO-DEP 时，先在该连接上完成逐应用探测，再尝试 NFC-F。先交付 NFC-F 时，先读取 FeliCa，发现八达通证据后再探测 ISO-DEP。组合全国通结果需要两侧产品证据相符，并重新发现起始接口核对其 UID。单侧成功的读数可独立保留。跨制式核对以一次只贴一张卡为前提；两张相同产品同时在场时，公开字段不足以唯一对应两侧卡号。

16 字节余额块的前四字节为大端无符号数，单位为 0.1 港元，包含可透支额度。原始整数乘 10 得含额度港仙数，减去已识别产品的额度后得净余额，允许为零或负数。卡面号位数不参与计算。系统号、IDm 厂商部分与 PMm 芯片型号的组合用于匹配已有实卡样本；芯片型号本身不编码租售属性。匹配不到卡类时保留含额度的金额，净余额及额度显示未确认。[Sony FeliCa 技术资料](https://www.sony.co.jp/en/Products/felica/business/tech-support/) · [实卡样本表](https://github.com/ry4000/ptdex#felicity-cards-felica)

全国通实体卡为销售版，额度 HK$35。租用卡以 2017-10-01 为官方发行日期分界，此前 HK$35，当日起 HK$50。对已匹配为租用版但发行日期未知的卡，现按开发组指定的临时口径取 HK$50，等待后续讨论。这个数是按卡类推定的额度。[八达通种类](https://www.octopus.com.hk/en/consumer/customer-service/faq/get-your-octopus/octopus-types.html) · [全国通说明](https://www.octopus.com.hk/en/consumer/customer-service/faq/get-your-octopus/china-t-union.html)

设置中的上海与八达通开关分别控制各自的余额显示。八达通快照保存含额度的原始整数及卡类依据，切换开关不改写快照；旧快照里的卡面号位数不再充当额度依据。TU 侧观察值和交易金额不参与港币净余额计算。

## 小窗与分屏布局

Android 主 Activity 显式声明 `resizeableActivity=true`，沿用 Flutter embedding 处理窗口尺寸、方向与密度配置变化。界面按当前 Flutter 窗口约束布局，不锁定设备方向。卡片 JSON 导出和日志管理器使用可滚动的 AlertDialog，将标题、说明及选项放在同一滚动区域，操作按钮留在底部；导出模式根据窗口可用宽度和字体缩放改为纵向排列。悬浮导航在可用宽度不足以容纳四项及选中文字时改用等宽图标，保留选中态和语义标签，宽度恢复后显示文字。窗口调整不重建应用依赖，也不清空当前页签和弹窗选择。自动化窗口回归不替代厂商真机的标题栏、相机资源争用与 NFC 焦点切换验收。

## 内存预警与现场恢复

`TrafArchApplication` 持有 `HonorMemoryCoordinator`，通过 Application context 动态注册荣耀 `itgsa.intent.action.TRIM`／`KILL`；Android 13+ 使用 `RECEIVER_EXPORTED`，不绑定 Activity 生命周期。每条通知以类型、ID 和 Binder 隔离，接收器工作线程在 2.4 秒内完成一次回报；Flutter 未就绪、超时或写入失败回报失败。Binder 使用 `FIRST_CALL_TRANSACTION`、oneway，参数依次为 notifyType／notifyId／result／Bundle，不读取 one-way 回复。此公开广播协议未提供可验证的发送方权限；严格校验载荷，收到 KILL 只本地保存和中止读卡，不主动退出、不上传数据。

独立通道 `transit_card_analyzer/memory` 的原生→Dart `onMemoryPressure({'kill': bool, 'expiresAtMillis': int})` 返回 bool；原生 UI 队列与 Dart 消息队列均拒绝已过期通知。Dart→原生 `readRecovery`／`writeRecovery({'content': String})`／`clearRecovery` 只操作 `noBackupFilesDir/memory_recovery.json`。Android `AtomicFile` 发布完整文件，限制 UTF-8 8 MiB，不进入系统备份；有效期 24 小时，读取成功后消费，损坏／过期文件清理，新读取和确认操作作废旧现场。没有新增 SQLite 文件、表、迁移或后台服务。

`AppDependencies` 将 TRIM 与 `WidgetsBindingObserver.didHaveMemoryPressure` 统一为可重建缓存清理；不销毁借给当前展示的参考库连接，不删除原始帧／日志／未保存结果。KILL 同步失效当前读卡代次，发起但不等待物理 NFC 关闭；现场写入、诊断、已接受的设置及档案操作共用 1.8 秒等待预算。超时或仍有设置未保存时返回失败。恢复启动就绪前不自动扫描。恢复主 Tab 和设置／二维码／档案详情入口；临时弹窗返回父页面，不恢复相机或 NFC 句柄。交通卡沿用捕获快照的历史展示器，FeliCa 保留已读字段与物理证据，不重跑协议、匹配或自动归档。恢复文件保留快照原文；待保存内容由恢复面板显式确认，沿用原读取时间和捕获解析版本，新档案继续执行既有保存观察元数据策略。

设置控制器关闭后拒绝新输入，已接受的写入依次完成，同一设置仍以最后一次选择为准。关闭存储与更新安装前的检查也等待这些写入，已释放的界面不再接收通知。
冷启动读取或清理恢复文件遇到原生 `RECOVERY_IO_FAILED` 时各重试一次。读到的有效内容仍可恢复，清理失败不影响展示。文件无法读取时保留原件，后续内存回收仍等待其他写入，但不写空现场且返回失败。仅开始等待或取消等卡不丢弃未读文件，发现新标签后再由新读取接管。

恢复时独立校验页面地址、主页面索引和各组筛选项。无法解码的详情地址不跳转，越界索引回首页，类型异常的筛选组整体忽略。版本、大小、有效期、快照与待保存内容一致性检查仍生效。
恢复摘要和待保存项各自校验原读取时间，缺失或日期越界时可采用同一现场另一项的有效读取时间。两者都无效时拒绝恢复该次读取，不用确认保存的时间重排读卡批次。
扫码字节与 NFC 结果分开校验。扫码字段不是完整的 0–255 整数列表时，跳过整段扫码数据及对应获取时间，保留有效的 NFC 现场。格式完整的字节即使解析失败也保留原文。

## Amusement IC Access Code

`FelicaReader` 对 Android 已选的 `88B4` 系统，或 PMm IC Type 为 `F0/F1`
的 Lite/Lite-S，使用明确的系统 Polling，跳过不受支持的 Request System Code。
普通 FeliCa 保持原有系统发现；若发现列表选中了 AIC 适配器，则先重新 Polling
`88B4` 并使用该响应的 IDm 读块，不借用其他系统的 IDm。

`AmusementIcAdapter` 仅通过服务 `000B` 依次读 `82` 身份块和 `00` SPAD0。
系统码仅为候选；身份块 DFC 确认发行方后才读取 SPAD0，未知 DFC 只保留证据。
纯 Dart `AmusementIcParser` 解码 20 位 Access Code，校验版本、BCD 和公司前缀；
适配器再核对前缀与 DFC。格式检查不代表发行方校验和或卡片真实性验证。
公开逆表隔离在 MPL-2.0 文件，出处和许可随应用打包并注册到开源许可列表。

`AmusementIcData` 独立保存 Access Code、发行品牌、DFC 和原始块，不替代 IDm
或逻辑交通卡号，不生成钱包、余额或行程。主页和专家页共享可选择复制的字段；
本地诊断与恢复现场冻结同一结果，恢复时不重新解码、读卡或自动归档。
旧版非 AIC 的 MIFARE 卡不在此读取路径范围内。

`captureAmusementIcArchive` 将已确认的 Code 和发行品牌共同保存到 v3 快照的
`amusementIc` 扩展，复用新卡确认、旧卡更新与恢复后确认保存。指纹使用
`felica:amusement_ic:access-code:<20 digits>`，RF IDm 变化不产生重复卡片；
未读到有效 Code 或品牌时不创建或覆盖档案。卡号、余额、币种、交易条数保持未知，
数据库结构不变，完整备份保存快照原文及批次。

`projectAmusementIcArchive` 核对卡型、扩展版本、身份上下文和指纹，从同一个
历史批次恢复 Code 与品牌；未来或损坏格式保留诊断并可回退旧有效批次，不跨批次
拼接字段。卡包详情显示冻结身份与读取时间，可选择品牌、复制完整 Code，并保留
用户自定义名称及历史证据，不显示交通余额或空行程占位。

卡包列表、详情与保存确认的默认名称统一为 `Amusement IC ( 发行品牌 )`，
由 `AmusementIcArchiveIdentity` 从有效冻结资料派生，不回写旧档案名称。
自定义名优先，副标题保留完整默认名。卡号位置显示五组四位的 Access Code；
详情与保存确认只显示分组号码，复制仍为连续20位。列表在已有完整历史投影中
恢复品牌和号码，身份值相等参与流去重；无有效快照时明确未知，不借标量品牌
或IDm拼接身份。实时读卡与恢复摘要保持原先的原码展示。

## Suica 历史与离线站名

`SuicaAdapter` 在已验证的 `0x090F` 服务中读取块 0..19；块 0 同时提供
当前余额与最新历史，保留单次读取结果，不重复发请求或读取越界块 20。
读取中断保留成功块。`SuicaRecordParser` 只解析原始字段，
`SuicaTransactionDetails` 区分物理块号与卡内 16 位流水号、铁路/公交/购物/
特殊/未知布局、时间精度和站点状态；只有同次读取中物理相邻、有效且流水
严格正向的记录提供独立余额差。卡内流水允许跳号，但缺块、无效字段、日期
倒序、流水重复/倒退/回绕和最旧记录不猜差额。交易金额原字段仍是交易后余额，
币种明确为 JPY。

`KnowledgeBase` 独立加载 `SuicaStationRepository`，读取经 SHA256 校验的
`assets/suica/suica_stationcode.db`。此原库来自用户提供的 Suica Reader APK，
由 `dev/suica/publish_suica.py` 离线原样提取；原表、索引和 6435 条记录不改。
查询使用区域、线路、站点三键；特殊端点、未匹配及歧义均不补猜站名。
源库三键采用小写、不补零的十六进制文本语义：虽然列声明 INTEGER，
SQLite 会将纯数字键存为整数、含 a–f 的键存为文本。运行时必须把协议字节
转换为十六进制字符串参数，不能直接绑定十进制整数，否则会漏匹配或选错站。
加载失败只令 Suica 站名不可用，不影响原码解析及 TU/CU 数据。

`ScanPresentation` 在读卡完成后生成 `SuicaTripPresentation`，现有行程页使用
`SuicaTripList` 展示全部记录。每条铁路记录的两端来自同一原块，不跨记录配对；
只有日期的记录不显示假定的时分。首页和专家摘要显示最近五条，并指向行程页。
Suica 行程的地区标签为“日本”；090F 铁路履历有有效日期但没有时分时显示
“仅记录日期”，列表说明当前履历不含进出站时刻。购物记录有明确时分时照常显示。
行程票卡复用国内交通卡的底部布局，显示带正负号的 `JP￥` 金额与“行程后余额”，
不提供席别或商务座判断；余额已知时独立显示，金额未知不再将余额隐藏。
“余额差”来源说明保留在详情与冻结 JSON 中，票卡只去掉金额的说明前缀；
旧捕获不重新解析、不跨批次补算金额。国内进行中行程继续不显示最终金额与余额。
当前未读取另一个 108F 闸机记录服务，不将其可能提供的少量近期时刻推定到090F历史。
内存恢复冻结已解析字段、站名、参考包哈希和展示投影，重启不重跑解析或查库；
诊断包含原字段与展示投影。Suica 通过独立的 `felica:suica:idm:<16 HEX>`
本地指纹关联同一卡片，严格校验 IDm，逻辑卡号仍为 null，不把 IDm 当卡号。
档案使用既有 v3 快照的 `suica` v1 扩展保存原始块、状态、日期精度及冻结行程，
不改 SQLite 表结构；JPY 最小单位为整数日元，context 小数位为 0，展示统一 `JP￥`。
历史投影仅恢复捕获时站名，跨批次凭完整原始记录和卡内流水证据去重，不依靠会移动的块号，
同批重复出现保留次数。卡包详情、累计计数、字段 JSON 与文本导出消费同一投影；
余额差不当作票价，读取失败不冒充空历史。完整备份保留所有捕获原文。

Suica 的公开 IDm 与卡面 IDi（例如 JE 开头编号）分开显示。卡面编号位于
加密区域，当前无密读取不提供该字段；缺少 IDi 不标成“本次卡号未读到”。
档案展示核对已保存的 IDm 与指纹，冲突时显示标识异常，不任取一个值。
用户可在卡包详情填写、修改、清除和复制卡面编号，独立标为“手工填写”。
显示格式为首组两字母加三位数字，后续三组各四位，例如 `JE123 4567 8901 2345`；
不采用 Access Code 的每四位均分规则，复制时保留连续完整编号。
`CardArchiveDocument.cardExtensions.suicaManualNumber` v1 保存 `source: user`、
规范化的 `value` 和 `updatedAt`；不占用已观察的 `cardNumber`、不修改指纹、
读取时间、行程快照或批次。清除保存 `value: null`，重复刷卡与改名保留用户字段。
完整备份携带此扩展；不同手工值沿用档案的显式冲突保护，旧备份不能静默覆盖修改
或恢复已清除编号。不支持的扩展版本或损坏字段保留原文，拒绝覆盖。

090F 未使用槽位除全零外，还可为完整16字节且仅第4字节为 `80` 的初始化模式。
`SuicaRecordParser.isBlankHistoryBlock` 仅匹配这两种模式，不按未知日期、零余额
或未知处理码过滤。实时交易与旧档案展示共用判定，所有原始块、旧记录快照仍保留。
结构化导出和已保存计数跟随投影过滤；已完整观察但仅包含空槽的旧档案显示0条，
未成功观察历史时仍显示未知，不将读取失败视为空历史。

## JSON 档案与文件交换

`CardArchiveDocument` v1 是按卡片保存的完整 JSON 表示。自数据库 v7 起，`archive_documents` 保存文档，原摘要、批次和观察时间表承担索引及事务写入。升级在同一事务内补齐旧档案，保留读取快照 v1/v2/v3 原文。文档格式版本、SQLite schema 与解析版本分别演进。旧调用方直接写索引时由触发器标记文档过期，仓库读取前事务刷新，保留导入行和未知扩展。

数据库 v8 持久化行旅录和本机 CU 的配对键，以及各自待核对的卡片 ID。持久触发器在档案写入的同一事务中维护这些状态，对独立 SQLite 连接的写入同样生效。旧库升级时登记已有 ID，首次发现 ISO-DEP 卡即可在射频通信期间处理待核对的行旅录证据，需要反向匹配时再处理 CU 捕获证据。已处理的卡在下次开库后直接复用结果，含行旅录来源的档案继续按导入方处理。开库只通过索引定位缺失或标脏的文档，完整备份仍使用原始档案 JSON。

UI → `AppDependencies.archiveTransfer` → `ArchiveTransferController` → `CardRepository` / `ArchiveDocumentStore`（平台）负责导入导出。文件通道 `transit_card_analyzer/archive_documents` 的 `openJson` / `saveJson` 调用 Android SAF，读取和写入严格 UTF-8，上限为 32 MiB。取消返回 null，错误向调用方报告。应用关闭等待已开始的操作，选择器迟到结果不能启动导入。导出在同一事务内按所选 ID 批量取完整 JSON，缺失或标脏的文档沿用档案修复流程。导入预览和确认分别批量核对卡片及批次归属，写入请求按 64 张卡分组并共用一个事务。大文件的 JSON 解码、记录投影与编码在后台 isolate 执行。

完整备份以 `trafarch.archive` 封装完整卡片文档；字段导出使用独立 `trafarch.records` 平铺投影，不调用快照原文的 encode 来裁剪。TU/CU 各用冻结数据生成记录，只有已保存的确定关联才合并。字段文件导入在独立身份命名空间保存，不推断 NFC 身份、币种或缺失的字段。格式、字段和示例见 [JSON_ARCHIVE_FORMAT.md](JSON_ARCHIVE_FORMAT.md)。

行旅录补导先核对来源卡、应用 ID、交易行 ID、AID、SFI、原始字节与日期。唯一匹配且已知应用卡号不冲突时，即使其中一次没有卡号，也保留为同笔交易的多次观察。其他交易继续按原分组和出现次数匹配，每次导入中一个既有位置只使用一次。

行旅录卡片资料和身份索引共用快照选择规则。最后导入的快照缺少 0x15 时，只有同一来源卡下全部应用的 ID、AID 和应用卡号均一致，且每个应用都有严格更晚的读取时间，才可使用较新的完整快照。候选公共信息原文冲突、缺时间或最后快照已有 0x15 时不回退。索引只查询待处理卡片的身份与时间字段及公共信息，不读取交易明细到 Dart，不调整历史顺序。

合并时被替换的原始摘要保存在 `retainedSummaries`，按稳定身份进入历史与字段导出投影，来源为 `imported_summary`；不写成 NFC 读取批次，也不作为余额来源的批次证明。摘要字段与其观察时间一起选取，完整导入显式写入 null 并同步观察时间索引，避免刷新复活旧币种或旧时钟。

卡片列表与详情的 `ArchiveRecordCount` 复用 `projectArchiveRecords` 的去重记录行计数，不修改 `SavedCard.transactionCount`（最近一次交易文件观察数量）。计数包含 TU、CU、字段导入及保留摘要；上海 CU 镜像保留独立来源行，不等于票卡数量。旧数字摘要无明细时明确回退“最近读取交易”。`watchArchiveCardSummaries` 监听卡片表和读取批次表的变动，在一个读事务中批量取档案文档。完整且干净的文档直接提供历史，只有缺少文档或标脏的卡需要再查询批次索引。标脏的文档仍提供 JSON 独有字段。每卡文档或输入投影错误只令该卡记录数待核实。列表 state 保存流，重建不重复订阅。

日期：2026-10-21。批准设计见 `superpowers/specs/2026-10-20-project-refactor-design.md`，实施基线 `8a4818e7d4dc848432a3e39a69195255138a3b95`。本文件描述当前源码；更早的审计 / 合并报告是带日期的历史证据。

## 目录

`features/trips/journey_presentation.dart` 负责纯展示投影，live 与 archive adapter 分别提供当前与捕获时的证据。只有同应用、币种、时钟、方式和共同读取批次内的明确进出事件才可配对，两端分别需要有效受理城市，允许城市不同；依据为唯一同一 1A、相邻连续交易序号或可靠连续 1E 原始槽位。公交还要求相同非空线路。跨城 `isCrossCity` 从有效两端城市派生，标题省略单一城市前缀；同城异地卡不省略城市。相邻序号及槽位配对不能跳过未知或中间记录，明确同一应用记录的双侧沿用自身关系。不能使用过滤后的列表序号代替原始槽位。各侧 payload 保留独立详情；票卡数量不替代交易笔数，UI 筛选不重新配对。

2.x 行程和档案详情将已识别的充值和 TU `0x18` 确认消费按时间列入同一历史列表。充值使用独立交易卡，标题为「充值」。来源筛选仍按 `0x18` 交易，未知方式仍可用“其他”筛选。分组使用已观测消费证据，城市、线路、站点与进出站继续以卡内字段和参考匹配为准。

`trip_journey_evidence.dart` 和归档 adapter 仅在已保存关联的时间、城市、方式、角色、金额与唯一性均通过时，把原始 1E 槽位传给交易代表事件；POS 包含关系本身不建立行程。交易序号与物理槽位是独立证据，两个已知交易的序号缺口不能被槽位覆盖。1A/1E 同侧另需有效且严格相等的完整终端号；公交上车不使用标注金额作为扣款。模型在配对前折叠不同来源家族的已验证同侧操作，保留每个原始 `JourneyEvent`，详情和来源筛选仍可访问全部 payload。归档关联逐批次证明，不能经合并历史借用另一批次的身份。

轨道 `0x07`／`0x08` 与明确的补票状态映射到独立 `fareAdjustment`，不转换为普通进站。补票与出站仅走相邻连续证据路径，不走 1A 普通进出站关系；同钱包共同批次内，前一出站之后若已有未闭合进站或另一补票，则不能选取当前补票替代起点。可靠的连续交易序号也不能覆盖已知槽位冲突。补票配对保留各侧原始事件，`start` 仅表示补票地点与时间，`startsWithFareAdjustment` 控制补票站名右上角的小字标签；孤立补票根据事件角色复用同一站名组件，`duration` 留空。补票金额由 `fareAdjustmentAmountText` 独立传给卡片，`amountText` 仍是出站金额。行程后余额只沿用已确认的出站余额，补票不参与普通进站或公交的局部余额闭合。仅此展示投影变化不升级捕获解析版本、不改写快照或 JSON。

TU 0x18 与 1E/1A 的展示关联按来源分别执行两轮：先在全部事件间分配秒级时间对应，再对未使用的双方按有效 POS 包含关系补缺；同强度候选保持原顺序。重复使用同一终端时，POS 不能抢占其他事件的精确时间对应。该展示策略从解析口径 v11 起保存。v16 起，两轮关联都先校验交易方向。钱包充值只参与 1E 充值记录的关联，1A 乘车信息保留给其他交易。旧批次展示和导出时忽略类型冲突的已存关联。余额仍使用独立的严格时间、金额、方向与双向唯一验证。

TU 1E 金额与记录余额默认按大端解析。v12 起，`TUnionProcessParser` 仅对同时满足 EP 进出站类型 `03/04`、轨道应用分类 `01`、受理城市 `2210`、终端前缀 `22104131`、收单机构 `1217221000000000` 的已核实沈阳格式采用小端；判断逐条使用受理方原始证据，与发卡地区无关，不以金额大小切换。该格式与同卡的大端 EC 轨道、EP 公交可以共存。原始 HEX、站点字段及币种不变，金额与余额解析值统一进入实时分析、新批次、历史投影与字段 JSON；旧档案继续消费捕获字段，不调用新解析器重写。记录余额的字节序修正不证明它是交易后余额，行程余额仍须通过下述独立局部证据核验。

行程余额投影的 `walletDeltaFen` 仅由明确的 0x18 消费或充值提供，且要求该笔余额已由钱包连续账本确认；归档还须全部来源版本不低于 v8 并显式保存 `balanceAfterIsRecorded=false`，旧展示兼容值不能成为新的独立佐证。对进出原始余额相同的完整行程，允许通过同批次唯一相邻的下一笔 1E 消费局部闭合：该消费须精确继承 0x18 关联和物理槽，原始记录余额等于已确认扣后余额，金额及有符号变化一致；区间内只准同钱包、同批次、同时钟的明确充值，每笔充值后的确认余额必须与累加结果一致。未知时间、同刻事件、缺槽、重复、未知操作或金额冲突均拒绝，不把充值前的候选余额用于延伸整条 1E 账本。单次公交 05/06 可通过与进出站相同的精确唯一验证继承原始槽位，不因此获得 1A 身份或参与进出站配对。此为展示投影增强，解析版本保持 v12，原始快照、HEX 和字段 JSON 的记录余额不改写。

`reference_data/domain/tu_cycle_station_resolver.dart` 统一当前展示、交易分析与新快照捕获的 TU 轨道查询。原始最长前缀结果若只有线路而无站名，仅可使用既有严格片段匹配补全同一原始来源和前缀内的站点；输入还须逐字符符合原线路字节与原站点字节各自后补 `00` 的格式，不丢弃未知站码或非零低字节，不转换原码进制。完整匹配、歧义和查询错误保持优先，未知站点不填默认值。SQLite 和 manifest 不因此改写，补全结果保留线路前缀与站点原始键的证据。历史档案仍按捕获值展示。

北京 TU `appTypeCode=00` 另有只用于地点查询的来源例外：城市必须为 `1000`，合法 16 位 HEX 终端须以 `0000` 开头，且 TripReader `m750d` 的原终端前缀分类明确为轨道。仅查询原始 `city + pos` 来源键，不启用片段兜底。分类码、资金类型和原始记录不变，关联交易不因该地点赋予轨道 `stationType`，独立事件仍是 `other/unknown`，不将 `type06` 解释为退资。解析口径 v10 捕获新地点；归档普通卡和行程适配均消费 `capturedDisplay`，旧档案不重新查询参考库。

独立 1A 按两侧各自的城市、线路、站点和时间保存 `capturedDisplay`；独立 1E 保存本条记录的显示结果。归档消费捕获值，不用当前参考库重算。交易的 `resolvedBusLineLabel` 只来自公交解码／匹配结果，随 `capturedDisplay.line` 保存；票卡只为这种已解码数字线路添加“路”，原始线路码及前导零保持原样。历史身份比较忽略新增的 `capturedDisplay` 显示元数据，原字段与全部来源批次仍完整保留；其他未知原字段继续参与精确比较。

完成行程的金额和席别取出站事件，行程后余额优先采用已确认的出站交易后余额；v8+ 捕获仍须显式 `balanceAfterIsRecorded: false`。独立 1E 另以 `JourneyProcessBalanceEvidence` 传递原始金额、余额和自身来源槽位，在共享投影内逐行程验证：明确配对且同批次唯一可靠连续槽，进站金额为零，进出记录余额之差等于出站扣款时采用出站余额；两端余额相等时，还须更晚相邻 1E 的零金额进站余额等于原余额减扣款，并拒绝两个证据区间内的其他操作。同批次未知时间事件也阻断。只适用于已确认人民币直接钱包；1A 原始余额、未知解释、跨批次及冲突不提供证据。同侧折叠前按余额原事件的来源与槽位过滤，防止合并来源借证。不能沿 1E 全链倒推，因充值可能不写入 1E；单侧记录不凭原始余额直接生成行程后余额，单次公交仅适用下述独立局部闭合规则；进行中记录始终隐藏行程后余额。实时和档案共享此展示规则，旧档案有足够来源证明时可重新投影；不改写原始字段、快照 JSON、导出语义、数据库结构或捕获解析版本。仅有进站事件时隐藏金额、行程后余额与席别。用户确认的大兴机场线人民币 5000 分消费规则通过 `journeySeatLabel` 同时用于 live/archive；深圳 11 号线仍无启用规则。合并历史的显示字段和上下文均取最新捕获，各来源保留自己的参考包版本。

逐应用探测选中 TU 钱包后，行程分析按该应用 0x15 中的序列号识别上海产品，并兼容旧版上海解析器标识。缺少 TU 1E/1A 注解时，按流水中的上海本地终端查询 CU 2000 的线路和站点，行程城市使用 TU 2900，账本和余额取自 TU 钱包。方向推断来源 `shanghai-cu-ledger-inference` 随 v9 解析结果保存，详情明确显示。上海 TU 和 CU 的 `0x18` 可以保存同一条流水，CU 的 `0x06` 还会保留较早的充值。解析器用 23 字节钱包记录中的类型 `02` 确认充值。行程按完整原文、序号、金额、终端和卡内时钟核对不同文件的副本，每个来源文件独立计算出现次数。旧档案可以从保留的 CU 原文恢复金额方向，归档的原始内容保持可追溯。

上海、哈尔滨与杭州双应用卡折叠同一笔 TU、CU 0x18 消费时，按原文、序号、金额、终端号和卡内时钟核实两侧记录。杭州通（TU 发卡城市 3310）的 CU 0x1A 充值同样按完整 23 字节与同批 TU 钱包流水逐笔配对。重读时，如果 TU 流水已滚出，档案可沿用同一钱包内先前确认的配对，每次读取的 CU 文件都须能唯一定位该条原文。若 TU 没有可用的过程或终端地点证据，保留 CU 的运营分类、已匹配的线路站名及其文件来源。CU 受理地区码与 TU 城市码分别解释，终端匹配本身只提供地点和方式。

独立单次公交须由同钱包、同批次的前后相邻物理槽形成局部余额闭合：前一完整行程的零金额进站余额减该行程扣款，必须等于其出站记录余额；该出站余额再减单次公交扣款，必须等于后一零金额进站的记录余额。单次记录原值须等于本次扣前或扣后值。仅有后一条锚不足以核实余额，因为充值可能不写入 1E。全部槽位须唯一可靠，所有区间均拒绝已知中间操作及同批次未知时间事件；受理城市可以不同，已确认数值冲突、未知币种及缺槽继续阻断。该结果仅为保存记录的局部闭合投影，不声称补齐卡片未保存的资金事件。原始记录余额保留，配对详情另外标注出站后余额。

旧档案仅在同批次物理帧足以证明目标 TU AID 的 SELECT 与成功 `00 B2 slot F4 Le` 响应时，派生可靠 1E 槽位来源。响应需与记录原始 HEX 唯一一致；仅有旧 `tu_process_record` 的自动编号或 `cycle[]` 下标不足以证明槽位。会话、帧顺序、应用选择、重复槽位／响应及明确不可靠标志都参与拒绝判定。该来源用于历史投影，快照、原始 HEX、捕获版本及 JSON 导出原文不被升级或改写。

```text
lib/
  main.dart
  app/                          根组件、依赖装配、协议确认、版本
  gallery/                      2.x 导航、主题、页面和实卡展示适配
  protocols/
    iso7816/                    APDU 模型、交换策略、有界 BER-TLV
    transport/                  平台无关的传输失败
    transit/{tunion,city_union,local,qr}/
    felica/                     帧、协议、探测、卡适配器
  platform/{nfc,qr,storage,browser}/ MethodChannel、目录、设置、导出、日志、反馈浏览器
  features/
    scan/{application,domain}/  会话、采集、协议编排、当前读取展示
    reference_data/             发布包、用户库与查询接口
    archive/                    档案模型、Drift、快照、统一历史查询与展示投影
    settings/                   设置与诊断控制器及共用组件
    qr/                         独立扫码页、相机 / 相册获取、字段 / 证书 / 原始数据展示
    transit_analysis/           识别、交易解码、行程分析
    home/ 与 expert/            读卡结果和技术字段格式化
    trips/                      行程条目、筛选与展示投影
  shared/                       生命周期基类和少量展示常量
android/app/src/main/kotlin/com/kajolno/TrafArch/
  MainActivity.kt
  browser/                      Custom Tabs 支持检测与默认浏览器回退
  nfc/                          会话、连接、FIFO 调度、元数据
  platform/                     OnceResult
  qr/                           图片选择
  storage/                      下载目录导出
```

本轮按迁移映射移动 159 个文件，移除旧 `lib/core` / `lib/state` / `lib/database` 中的产品实现；没有建立旧路径转发文件链。现有测试源码的 import 随文件更新，回放传输器只留在 `test/support`。精确映射见 `REFACTOR_FILE_MAP_20261021.json`。

## 依赖与装配

### 边到边显示与系统安全区域

Android targetSdk 保持 37，遵守 Android 15 起强制边到边显示的要求，不设置退出项。`main.dart` 显式启用 `SystemUiMode.edgeToEdge`，Android 30+ 明暗两套 LaunchTheme／NormalTheme 均声明 `windowLayoutInDisplayCutoutMode=always`，启动窗口与 Flutter 内容一致允许延伸至刘海区域。

`MaterialApp.builder` 通过 `AnnotatedRegion<SystemUiOverlayStyle>` 根据实际主题背景设置导航栏图标亮度，AppBar／SliverAppBar 继续根据自身背景决定状态栏图标；黑色扫码页面单独声明浅色系统栏图标，退出后由当前页面恢复。透明系统栏颜色仅用于兼容较旧 Android，不依赖 Android 15 已停用的栏颜色 API 防遮挡；三按钮导航保留系统对比度保护，手势导航保持透明。

顶栏、正文、底栏和弹层按当前子屏的系统安全区布局。两种底栏共用 `GalleryNavigationLayout`，不重复计算键盘高度；半模态表面延伸到系统导航区，按钮仍由底部安全区保护。

规范来源：https://developer.android.com/about/versions/15/behavior-changes-15#edge-to-edge

### 窗口与折叠屏布局

扫码页拥有外部 MobileScannerController，因此自行监听 WidgetsBinding 生命周期，将相机 stop/start 串行化，处理权限请求尚未结束时进入 inactive 的情况，失败后允许用户重试；窗口布局变化不重建相机控制器。预览比例和旋转交给现有 CameraX／mobile_scanner，NFC 通道与会话契约保持不变。模拟回归不能证明厂商内外屏、相机独占资源、物理 NFC 连接或系统强杀行为，仍需真机验收。

2.x 使用 `GalleryWindow`，在 MaterialApp.builder 的 Navigator／Overlay 外复用 `FoldableDisplayScope` 过滤普通折痕。实体铰链分隔时选最大子屏，等面积优先左、上。`removeDisplayFeatures` 调整 Insets 后显式更新 `MediaQuery.size`。

活动子屏扣除稳定安全区后，宽至少 840dp 且高至少 480dp 时启用左侧 Rail。Rail 与 Gallery 内层 Navigator 并排，弹层的面板和遮罩由内容窗格承载。贡献者、许可详情和行程详情在满足各自宽度预算时使用右侧抽屉，缩窗时共用同一弹层的内容和滚动状态。标题与正文在内容窗格内居中限宽 720dp。 [大屏布局](design/adaptive/02-layout.md) · [弹层规则](design/adaptive/05-modal.md)

布局缩放保持 `GalleryController` 和路由身份。展示层锚点注册表按布局、滚动和窗口指标变化重测。`GalleryRouteEntry.anchorId` 连接真实触发器，样例可回退到 `anchor`。Android captionBar 的 Insets 由 Flutter embedding 注入系统安全区。回归覆盖见 `gallery_window_layout_test.dart` 与 `gallery_adaptive_modal_test.dart`。

规范来源：
- https://www.itgsa.com/documents/5242001394058240
- https://developer.android.com/develop/ui/compose/layouts/adaptive/list-detail
- https://developer.android.com/develop/ui/compose/layouts/adaptive/foldables/make-your-app-fold-aware
- https://developer.android.com/about/versions/17/changes/ff-restrictions-ignored

`AppDependencies` 是根装配与展示门面，组合 Scan、ReferenceData、Archive、Settings、QR、Diagnostics 控制器。可变状态、异步工作和资源由各控制器负责。协议代码只依赖 Dart、协议领域模型和注入的传输函数，不反向引用 app、features、Flutter 平台通道或 SQLite。

```mermaid
flowchart TD
  UI[页面与展示组件] --> APP[AppDependencies]
  APP --> SCAN[ScanController / CardReadCoordinator]
  APP --> REF[ReferenceDataController]
  APP --> ARC[ArchiveController / ArchiveHistory]
  APP --> SET[Settings / QR / Diagnostics]
  SCAN --> PROTO[protocols: TU / CU / 地方交通卡 / FeliCa]
  SCAN --> NFC[platform/nfc]
  NFC --> NATIVE[原生 session / FIFO / captured connection]
  REF --> PACK[只读 TU / CU 发布包]
  REF --> USER[reference_user.sqlite]
  ARC --> DB[Drift 档案库]
```

目录层次不等同于强制编译模块；边界由源码依赖清单和静态检查约束。协议有意保留本地卡特例，没有用同一组默认值抹平不同卡族行为。

主程序与预览入口均先挂载 `LegalConsentGate`。它只从本机 `SettingsStore` 检查 EULA 与隐私政策的共同同意记录，未确认时不挂载业务界面，也不启动更新检查、读卡或档案恢复。查看协议不写入同意记录；显式确认且持久化成功才放行。

同意记录同时保存可选 Firebase 分析的选择（`v2:analytics-on` / `v2:analytics-off`）；旧的 `true` 不表示已授权分析。Android 清单将 `firebase_analytics_collection_enabled` 默认设为 `false`，宿主通过独立的 `transit_card_analyzer/analytics` 通道查询可用性并调用 `setAnalyticsCollectionEnabled`。运行时开关与是否打包 SDK 是两回事；未配置或离线构建不采集。设置页通过同一个宿主更新选择，不发送读卡或行程参数。

反馈问卷、EULA 和隐私政策使用 `FeedbackBrowser` 的独立 `transit_card_analyzer/browser` 通道。主界面经 `AppDependencies → SettingsController` 调用，首次确认弹窗直接复用同一浏览器实现，无需启动业务依赖。原生先通过 `CustomTabsClient.getPackageName(activity, null)` 检测已安装浏览器的 Custom Tabs 支持，不限制包名；有提供方则显式指定该包打开 Custom Tab，没有提供方或启动失败则用 `ACTION_VIEW` 交给默认浏览器直接打开原网址（未设置默认浏览器时由系统选择）。通道返回提供方包名或 `default_browser` 表示打开成功，仅两种方式均失败时返回 null，由 Dart 复制链接并提示。QQ 群入口经 `AppDependencies → SettingsController` 使用 `url_launcher` 的外部应用模式，优先以 `mqqapi://card/show_pslcard` 打开指定群资料页；启动失败时改用原 HTTPS 邀请页，两种方式均失败则提示用户复制群号搜索。

## 采集和取消

Android 实卡界面由 `_GalleryLiveRead` 根据前台状态、导航、弹层及写入流程调度 `AppDependencies.waitForTag`。首页点按读取入口后进入等卡状态，离开首页或取消时退出。正式版已停用非首页持续等卡，旧偏好不参与运行。新卡确认、导入、卡片编辑与相机获取期间暂停。等卡单独占用物理会话，收到标签后沿用同一 ID 进入 `ScanController.scanOnce` 的逐应用探测、日志和关闭流程。完成后下一次读取需再次点按。[前台监听条件](../lib/gallery/gallery_foreground_read.dart) · [应用选择与 APDU](APDU.md)

Android 通过独立的 `transit_card_analyzer/nfc_status` 事件通道发布 NFC 适配器状态。`AppDependencies` 持有订阅，两套首页共享同一状态。关闭 NFC 会取消正在等待或读取的会话；重新开启后发起的新读取仍等待旧会话释放。

ScanController 在发现标签前分配 UUID，并把它传到 ISO-DEP / NFC-F 通道。每个异步完成重新核对当前代次；旧结果不能更新新读取。物理指令和响应在采集边界保存不可变副本，后续 APDU 拼接不替代原始帧。原生返回的非空 sessionId 必须匹配。

普通 ISO-DEP 和 NFC-F 在最后一帧返回后先等待本次 session 的 close 回执，再进行参考数据匹配、结果发布和归档。原生释放失败单独报告。多系统 FeliCa 保存逐系统结果，每个受支持系统使用自己 Polling 返回的 IDm；主卡展示和历史档案保留各自语义。

Android 主线程拥有 session 和回复集合，普通 I/O 走共享单线程队列。取消先从 active 脱离，关闭工作捕获旧 session 的句柄；abort 与最终 sweep 形成 retirement barrier，后续连接等它完成。释放超时和引擎销毁返回明确失败，不冒充物理连接已释放。旧 MethodChannel 名称和旧参数形式保留。

## 协议机制

TU 1E 的 mode 05 成功响应可能只是文件前缀。平铺 48 字节响应按原始字节长度计算下一 P1，空槽占位不压缩；后续用 mode 04 逐槽补读，遇状态字拒绝、空响应、首条回卷或 P1 物理上限结束，不设城市或 30 条的人工截断。模板批量的兼容编号不证明物理槽，从 P1=1 逐条核实，每个完整且严格解包为 48 字节的响应只替换一个相同批量项，未核实项保持编号不可靠。异常长度响应保留原文但不解释为单槽行程。补读通信失败向上传递，已拆批量与成功补读前缀仍由 `read()` 的 `finally` 发布；无法切分的原始批量也保留。新读取可能增加少量末尾探测；旧档案缺少的过程记录需重新贴卡才有机会补齐。

共享 APDU engine 保留各族自己的 6100 / 6C00 / 6700、GET RESPONSE CLA、Le 修正顺序和资源上限。有效最终命令决定长度校验；Case 3 不把数据尾字节当 Le。共享 BER-TLV 树保留原始值、偏移与错误，深度 / 节点 / 字节有界。

传输失败是 `TransportFailure`；只在平台层把准确的原生异常类映射为卡片离场，通用 TRANSCEIVE_FAILED 保持未知。FeliCa 保留已读取数据、服务访问结果和终止失败；不发明未公开服务。

ISO-DEP 入口由 `CardReadCoordinator` 调用 `LocalCardReader.scan()`。每张卡先后探测岭南通 PAY.APPY、PAY.TICL，再探测澳门通、深圳通、武汉通、北京 DF 1001、MOT.BMAC001、苏州市民卡、苏州计次和天府通。最后三个应用依次是 CU、交通联合电子现金和 TU 电子钱包。每个应用各自记录选择和读取结果，选中应用或收到卡片拒绝状态后都继续探测下一项。遇到终止性传输错误时保留已读资料，余下应用标记为未探测。

岭南通的两个应用放在最前，兼容选择其他目录后会锁定本地钱包的卡。身份文件被拒时仍尝试读取钱包。北京 DF 1001 只选择一次，依据根目录文件区分已知布局。MOT.BMAC001 独立探测，原样保留 03 文件第 1 槽。武汉通资料文件缺失时仍选择 AP1.WHCTC，余额只从选中后的钱包读取。

`TuCuWalletScan` 在 CU 应用内采集公共资料、余额及 18、10、1A、06、19 文件。CU 支持带 Le 与无 Le 的选择变体。独立探测电子现金后，选中 TU 电子钱包，一次连续读取身份、余额、交易和 1A、1E 过程记录。随后使用本次 TU 已读资料离线核对 CU 公共身份及重复流水，保留原始文件与槽位。CU 两个余额选择子有冲突时保留原文，余额待定。TU、CU 均有有效钱包资料时，主卡沿用 TU，另列 CU 余额与流水。

CU 的实时行程、档案详情与恢复现场通过 `cu_trip_presenter.dart` 适配 2.x 的行程票据和详情半模态，来源按 CU 实际文件筛选，方式采用已解码的运营分类或唯一匹配类别；充值进入按时间排列的交易历史，未知方式保留「其他」筛选。金额展示沿用 Trip Reader 1.7.17 的可追踪规则：金额字段字节 07-09 按卡内分解释，消费为负、充值为正；字节 06 仍包含在四字节原字段中，详情完整保留 `amountHex`、`amountRaw` 与解释依据，不从余额反推交易金额。琴岛通 CU 0x19 的进、出站时刻分别唯一对应同批 0x18 钱包流水，且符合顺序与票价规则时，实时与档案均按同一条已验证关联展示一趟地铁。站名缺失时显示「站点未记录」。其他缺少方向证据的 CU 消费保持独立事件。票卡显示交易金额，但行程后余额保持未知。详情保留线路站点编码、HEX、异常与全部保存来源。日期使用 CU 捕获的 UTC+08 卡内时钟，不随手机时区换日；实时 CU 补齐卡名、卡号、当前余额与可见记录数摘要。异地标识只比较 CU 命名空间内的发卡地区与受理地区，历史要求每份来源均能独立核实；上海双应用的镜像折叠继续保留。筛选不改变快照、解析版本或数据库。

苏州市民卡（`SUXIN.DDF01`）在逐应用探测中选择成功后，先用默认 PIN `123456` 执行 VERIFY（`00 20 00 00 03 12 34 56`），再读取受保护文件；VERIFY 被拒时应用不标记为已确认。应用从 `0x15` 分别提取原始卡号、卡面显示号、发卡日期和有效期。钱包余额与 `0x18` 流水独立记录读取结果。卡片返回 `6982` 时保留相应文件的拒绝状态及已读资料。余额查询被拒时，余额显示为未知。`0x19` 首条 50 字节记录独立于钱包余额读取。按 Trip Reader 1.7.17-cn 的苏州字段布局，偏移 8 起的 4 字节依次以 6、4、5、5、6、6 位表示自 2000 年起的年、月、日、时、分、秒（UTC+08:00），偏移 38 为所属自然月的地铁优惠累计次数。卡内时间有效时展示月份与次数，含零次。苏州计次应用 `SZPK_ZYY` 独立确认应用、余次与有效期。各应用只读取可以直接访问的文件。

天府通（TFT）主应用读取钱包余额、以分计的交易，以及 `0x1A` 第 2 条记录中的成都地铁优惠统计（月、累计使用金额和次数）。选中 `1002` 后，按月份读取次卡余次和以次计的流水。两个目录分别去重，逐条保留物理 APDU。按读卡识途 1.7.17-cn 的 `C0304d.m789e`，六字节终端精确命中成都 BRT 表 `M0.b.a` 时识别为快速公交。该表收录于 TU 库的 `6510`，天府通本地受理城市代码为 `6100`。其余终端按本地载体前缀查询，仍未命中时只有次卡目录可归为公交。交易时间按 UTC+08:00 解码，档案保存读取时解析的终端类型和站名。

CU 从同一会话收集到零金额与正金额的消费时，可核对 19 文件槽 3／7 的时钟。只有布局、时间、交易序号和槽位均能互相验证时才附加进出站方向。原始记录始终保留，主卡身份、余额或其他应用的字段不能补齐缺失的证据。

交通联合电子现金消费日志由 `TUnionCashLogReader` 读取。通信可继续时，独立选择固定 AID `A000000632010106`。FCI 中的 AID 须匹配，且 `9F4D` 须声明 `0x0B` 日志入口。用 `GET DATA 9F4F` 取得字段布局并保留原始槽位、格式和记录字节。行程页与恢复现场单独列出有明确时间、消费类型和人民币金额的记录，站点和行程余额保持未知。该日志独立于电子钱包交易和交通过程记录。

逐应用证据通过 `ApplicationEvidence.toJson`／`tryParse` 序列化，读取快照保存 `applicationEvidence` 扩展。只有专家页展示各应用的探测状态和记录原码入口，以及 FeliCa 逐系统详情。恢复现场遵循同一规则。卡片信息继续展示主卡资料，文本导出与诊断 `card_info` 事件保留逐应用清单。旧档案没有该扩展时沿用原展示。档案详情按批次展示解码状态与记录来源，恢复页使用快照中的结构化字段。逐帧 JSON 由诊断日志导出，原始快照随完整备份保存。

物理连接关闭并成功解析后，`ArchiveController.autoSave` 在同一事务中通过 `CardRepository.matchRead` 查找同指纹档案或可唯一归属的行旅录导入档案，并按策略处理。首页读取由 `AppDependencies._scanOnce` 判断保存方式。`auto_save_enabled` 为 `true` 时按默认卡名新建档案。其他情况使用 `existingOnly`，新卡留待首页点按保存。

首页自动保存成功后在卡面显示「已自动保存」。新卡写入失败时保留待保存项，可以通过保存按钮重试。档案匹配出错时只提示失败，不判为新卡。确认操作绑定采集 ID，旧卡询问还会复核目标档案 ID。

`archive_conflict_policy` 缺省采用 `overwrite`，按观察时间更新摘要并去重等价批次，保留自定义名称和不同批次的历史。`skip` 保留原档案，`ask` 通过右上角悬浮条确认，点击「更新」执行覆盖，关闭或超时执行跳过。导入卡的实卡指纹只在实际写入时关联。恢复现场仍须显式确认保存。


通用地方交通卡（武汉通 / 北京互通卡 / 深圳通本地 / 苏州市民卡、苏州计次卡 / 天府通，parserId `localCard`）的行程同样经 `local_card_trip_presenter.dart` 适配到共享票据式行程卡：实时行程页、已保存卡片详情与恢复现场共用卡片、来源／方式筛选与详情弹层，行程来源按记录文件（地铁／公交／轮渡／通行流水／其他）映射，方式随地铁（轨道交通）与公交（公共汽电车）分类，钱包充值优先按「充值」展示并进入交易历史，其余未知方式归其他记录。金额沿卡内 `balanceDelta` 分字段展示（消费为负、充值为正），未知时间为空、未重建余额不展示（与 CU 一致，不把默认 0 当作真实余额）；终端 HEX、类型字节、状态字节、城市代码与原始字节进入详情。快照以 `localCardTrips` 扩展保存行程流水（版本 1），历史投影与文本导出经 `restoreLocalTripRecord` 还原后复用同一票据卡；通用地方卡由 `CardIdentificationService` 按解析器级系统标识 + 应用到卡号生成稳定指纹并建档（缺卡号不建档、不猜测城市），岭南通／澳门通／BMAC 继续各自专属面板。数据库与 manifest 不变，不改写已有快照。

## 参考数据和档案

深圳通本地钱包、苏州市民卡和苏州计次卡的 SFI 0x18 流水在重读时可能换槽。档案展示和字段导出按钱包与完整的 23 字节原文核对，保留单次读取中同一原文实际出现的最多槽位数。苏州按应用及目录区分钱包与次数，原文相同也分别保留。序号不同或证据不完整的流水不按换槽合并。完整备份保留原始批次。

地方卡快照的毫秒时间或已知时区换算结果超出可表示范围时，展示和字段导出沿用未知时间语义，保留其余交易字段和原始快照。可核对的扣款仍可计入总额，不分配到具体日期。

交通联合旧档案的零时间戳由 `captured_archive_time.dart` 结合独立保存的时钟核对。没有有效证据时，行程端点、交易文本、消费统计与字段导出均保留未知时间。带明确偏移的时钟还需与时间戳一致，按原当地日展示。仅有可显示的日期不增加跨记录配对依据。历史层继续保留原始毫秒值及其排序。

完整备份的 `importedRecords` 允许保留数值、文本、布尔值或空值。行旅录展示按字段读取文本并核对日历日期，消费统计只接受有币种和整数分依据的扣款。异常字段不会阻断其他记录，也不改写原始行。

行旅录导入经系统文档选择器读取 SQLite 备份。SQLite 输入以只读方式打开临时副本，按 `cards.card_id → card_app.app_id → raw_records / transactions_archive` 归档。卡号、钱包余额和读取时间保留在原应用行，`read_at=0` 表示无读取时间，`resolved_date` 仅提供归档日期。选择弹窗为当前备份建立来源归属与目标名称索引，来源与目标列表各自按视口构建。未更改选择时沿用首次匹配结果。确认时批量复核所选档案，原资料保存在档案文档中，经同一事务提交。地点匹配复用当前 TU/CU 参考数据，保留匹配依据、原值及参考包版本。卡包可重新解析行旅录档案。导入和重解析沿应用行及其公共信息、管理信息和余额响应重建卡片资料，再用 TA 卡种目录与发卡机构数据识别。应用资料的派生结果随档案文档保存，保留行旅录原值和既有本机读卡摘要。

应用仓库、Gradle 和 CNB 构建都不需要 TU、CU、视觉或 TU 公交资料及其发布清单。应用在下载后校验元数据与必需列，再以只读模式打开资料。TU 与 CU 的城市命名空间独立，受约束的查询必须有对应上下文。歧义、未知和不可用分别表达。Suica 独立使用随包提供的站名库和清单。

启动或手动检查时，应用从固定 HTTPS 源匿名 GET `/reference/v1/{stream}/manifest.json`，依次检查 TU、CU、视觉库、TU 公交库（`bus-tu`，清单 `kind` 为 `trafarch.bus-tu`），无选装，不发送设备身份、Bearer 或下载授权。四库共用同一更新客户端与校验流程：先用内置固定公钥验证 Ed25519 签名、校验清单并拒绝回滚；只有新版或当前版本的原包需要修复时才 GET `/reference/v1/{stream}/blobs/{sha256}.sqlite.gz`。启用前限制压缩包及解压后的 SQLite 大小并校验各自 SHA-256；每库独立切换，不等待其他库。

TU 公交库不打包进 APK，不写入既有 TU/CU 库；只读检查独立 SQLite schema 和完整性后，将内容与发布身份保存在应用支持目录 `bus-tu-packs-v1`，以原子替换激活记录切换。缓存包缺失或损坏时保留已接受的发布身份，允许同序号、同摘要修复，不能降级。已有校验通过的私有目录资料可离线使用；缺库时只降级对应参考匹配或视觉展示，不影响原始读卡和档案。

公交补查仅处理本次读取中原始字段完整、载体明确的 TU `0x1E` 公交或 BRT 记录。优先使用 TU 库和线路解析规则。明确未命中时可用 TU 公交库补查。上海线路别名先查 TU，缺少时可查公交库。深圳历史线路名按终端、载体、交易时间和当前线路号核对。这两种名称补充均保留已有站点与运营方证据。主库缺失、查询异常或歧义时不补查。一次读取共用一个只读连接，采集时记录实际用到的 `referencePackages.BUS_TU` 发布序号和 SHA-256。查看档案时不重新匹配。

深圳历史线路名与卡内解出的线路号按完整数字段核对，比较时可略去前导零，展示仍保留原名。号码不符时保留卡内线路，不将该历史名称记为本次命中。未解出号码的记录沿用原终端及时段约束。

档案有自己的数据库与生命周期。采集时上下文、余额观察、原始帧、解析版本、参考包版本和逐记录来源一起存入快照；展示层的记录抑制不决定归档。`ArchiveHistory` 同时服务详情与导出，不读取当前贴卡对象来补旧档案。时间 / 币种未知显式保留，详见 `MIGRATION.md`。

手动保存使用档案事务内刷新文档得到的卡片。事务提交且读取会话仍匹配时，控制器才把最终卡片提供给成功提示。点击「重命名」时再按指纹查询并核验卡片 ID。

若读取时间相同或较早，写入时可能直接复用已有等价批次，保留该批次原始读取标识与时间。仓库将复用的批次 ID 随卡片返回，控制器只在事务成功后关联本次读取。首页核对档案中的实际批次，跳过或放弃保存不会建立此关联。

已保存行程通过 `ArchiveHistory.projectRecords` 从每个 `ArchiveBatchEvidence` 的原始快照独立投影，匹配时保留同批次的每个记录路径。`ArchiveTripProjection.journeys` 只合并已经在各自批次内完成验证的展示结果，2.x 界面直接消费此投影，不再次配对。聚合记录与计数仍沿用精确历史身份，避免旧的可变 1A、展示关联或余额捕获干扰新批次的唯一性。跨批展示身份由完整交易／1E 原码及原始字段、钱包和时钟上下文构成；可变 1A 只按原码重新核实本侧字段，不借另一侧、站名或数组位置判断身份。每批余额仍使用其原捕获解释，跨批合并不重新推导金额或余额；重复候选和已知冲突不择新覆盖。全部来源及原始详情继续保留，JSON、数据库结构与解析版本不变。

CU 在 v3 快照扩展 `cuProjection` 中保存独立记录与捕获时的匹配结果（内部版本 1），原始文件仍同时存入 `rawEvidence`。历史详情与导出恢复冻结结果，不按当前参考库重新解释旧数据；不支持或损坏的扩展保留原始快照并给出诊断，不改变 Drift 表结构。

## CDN 更新契约

`AppDependencies` 为 Android 默认配置 [CNB latest.json](https://cnb.cool/TrafArch/TrafArch/-/releases/latest/download/latest.json)，向根 `UpdatePrompt` 与设置页注入同一个 `UpdateController`。协议确认后的主界面首帧领取进程内唯一一次自动检查机会。手动刷新复用未完成的请求，完成后再次点击会重新检查。只用系统实装版本码比较，版本名用于展示。打包、构建号预留与 `AppInfo` 同步规则不变。

`CnbRelease` 验证完整 v1 元数据并按系统 ABI 顺序推荐安装包。`CnbTransport` 仅对 CNB 官方源及资产域逐跳验证 HTTPS。用户确认后由 `BackgroundApkDownload` 在独立 isolate 内下载锁定标签的单个文件并流式计算摘要。Android 通道复核私有缓存、签名和身份，通过 `FileProvider` 和隐式 `ACTION_VIEW` 把单个 APK 交给系统选择的安装器。只有外部安装器无法打开或明确失败且用户选择备用安装时，才检查来源授权并通过 `PackageInstaller` 提交可恢复的会话。下载进度只通知弹窗和相关设置行。弹窗让读卡、扫码、恢复与导入导出优先，安装前等待已接手的写入并核对待保存记录。详细边界与验收见 [Android 应用内更新](ANDROID_UPDATES.md)。

显式传空 `--dart-define=UPDATE_MANIFEST_URL=` 禁用检查。显式自定义 CDN 继续使用旧 v1 字段 `format_version`、`app.build`、`app.version`、`app.notes`、`app.download_url` 和外部浏览器。旧下载器与 TU/CU 参考库请求只接受无凭据、无片段、无重定向的 HTTPS。连接超时 10 秒，总下载超时 30 秒，清单上限 256 KiB，单库上限 128 MiB。可选的 `references` 以 TU / CU 为键，每项为 `{url, package}`，其中 package 来自离线发布的 reference_manifest.json。应用更新不触发参考库安装。

旧版自定义清单可通过 `references.installUpdate` 显式安装单库。正式应用的交通资料由 [ReferenceUpdateCoordinator.production](../lib/features/reference_data/application/reference_update_coordinator.dart) 独立调度。TU 和 CU 通过 `activateVisualReference` 切换，视觉和公交资料分别由 `installDownloadedVisualPack` 和 `installDownloadedBusTu` 启用。候选参考包校验失败时保留当前 `KnowledgeBase`。旧实例保留至控制器释放，供已有结果继续查询。冷启动时某个已激活的站点包不可用，只影响该包的匹配，等后续检查修复。

冷启动时，控制器成功恢复激活记录并完整载入知识库后，清理 `trafarch_reference` 和 `trafarch_suica_reference` 目录中按协议与 SHA256 命名的历史运行副本。当前包及正在安装或查询的副本均予保留。恢复或加载异常时推迟清理。下载原件、用户站点、旧迁移源和卡片档案各自在独立目录或文件中保存。

## 所有权与失败

参考控制器负责关闭 TU、CU 和用户库；初始化结束时若已销毁则立即释放返回资源。AppDependencies 关闭自建档案库前等待已接受的保存，外部注入库由调用者拥有。Notifier 销毁后丢弃通知。设置写入串行排队，读取旧文件失败会传播，完整临时文件写好后才替换正式文件。

## 本地诊断日志

响应字段在扫描产物可用时以 `response_fields` 事件按帧号、命令和响应原文冻结，日志导出不重新调用解析器。TU 基本文件复用 `CommonUnitTu.decodeCardInfo` 纯方法，其余 TU 交易／过程、CU 文件、地方卡记录和 FeliCa 产品记录直接消费当前解析结果；同时检查已选应用、来源坐标与原始字节，双应用切换不借用最终卡型。无响应、空响应、状态拒绝、未解析及旧日志未捕获分别标注；分段／批量／模板数据缺少单帧唯一对应时只保留原文。完整导出 v3 中物理帧的 `response` 为 `{parserId,state,statusWord?,fields}`，`raw` 为原始字节；有序 events 中物理帧使用相同投影，`rawJsonl` 仍保留存储原文。字段时间保持解析器的本地时钟口径，不把交易时间转换为 UTC。

设置页原“导出日志”入口改名为常驻的“日志管理器”，开关只控制新增持久化记录；关闭后仍可选择、清理及导出已有记录，管理界面只提供完整读卡诊断。

日志首次启用可接管已经处于 waiting、尚未发现卡片且从未开始记录的 NFC 会话，沿用原 sessionId，不重启物理扫描；开关操作时立即接入，发现卡片前再次核对。已经开始读取或已有 recordingStopped 结束标记的会话不重新接入，不追记关闭期间的数据。日志 sink 的 recording 状态用于判断实际是否接管成功。

扫描产物在解析完成时记录 `card_info` 与逐条 `process_record`，完整性不依赖用户是否保存卡片。卡号保留展示值及原始应用序列号，完成展示准备后复用当次识别结果补充正式名称、卡种与依据状态；未知字段留空，UID／IDm 不冒充逻辑卡号。`shared/diagnostics/raw_data_category.dart` 为专家原始页与日志提供统一分类：应用／文件选择、余额、0x15／0x16／0x17／0x18、0x1A／0x1E、FeliCa 及其他。命令只按文件坐标分类，协议阶段、已选应用及物理序号独立保留，不把 CU 0x1A 等同于 TU 轨道过程。TU 过程记录另分 0x1A 轨道、公交、整体／其他及 0x1E，保留全部原字节、槽位与可靠性，空白或解析失败记录也不丢弃。完整 JSON 通过 `cardInfo`、`apduGroups`、`processRecords` 提供索引，并继续保留有序 `events` 和原始 `rawJsonl`。旧日志仅在导出时派生命令分类，不回写文件。

`shared/diagnostics/diagnostic_event.dart` 定义平台无关的会话记录接口、事件和读取快照。`AppDependencies` 注入 `AppLogger` 到 `ScanController`；每次读取使用既有 NFC sessionId，物理通信只在扫描边界记录，协议代码不引用文件、平台或日志实现。事件包含递增序号、UTC 时间和原时区偏移、单调耗时、采集版本、阶段、命令与响应、错误分类；失败、空响应与状态拒绝保持区分，迟到响应只属于其原会话。读取失败与释放失败分别记录，当前原始帧及文本展示仍独立于持久化日志开关。

`AppLogger` → `LogStore` 串行保存到应用文档目录 `trafarch_diagnostics_v1/<sessionId>.<segment>.jsonl`，无需数据库或索引迁移。默认 200 ms／32 KiB 分批刷新，错误、结束、导出和后台切换时刷新；内存写入队列上限 1 MiB，单会话上限 8 MiB，超限保留缺失标记。文件以批次边界在约 1 MiB 分段，按完整会话执行总量 20 MiB、30 次、7 天保留；正在记录或仍有排队写入的会话受保护。异常末行可损坏但完整前缀保留，缺开始、缺结束、序号间隙和持久化故障均不得报告为完整。批量写入无法保证进程被强杀时最后一批不丢失。

记录默认关闭，设置初始化先于用户扫描；中途关闭以 recordingStopped 结束持久化记录，再开启不补写缺失开头。仅新增 scan 读卡会话，不再写入二维码、设置开关或归档等应用操作日志；旧 application 文件保留但不列入管理和导出；应用退出等待已接受的扫描及档案操作后刷新日志。`DiagnosticsController` 在串行队列内冻结所选会话边界，通过现有 `saveToDownloads(fileName, content)` 通道导出标准 `.json` 文件，Android MediaStore 标注为 `application/json`。导出封装为 `format: trafarch.diagnostic_export`、`version: 3`、`kind: full`、`exportedAt` 与 `sessions` 数组；完整诊断每会话包含截止序号、完整性、`events` 数组及 `rawJsonl` 原始字符串。command／raw 字节数组与 response 字段对象在单行内编码，其他 JSON 结构保持缩进；完整事件保留原时区和未知字段，损坏尾行只进入原始字符串，不破坏外层 JSON。异常原文与原始通信只进入完整诊断；旧 `app_log.txt` 以 `legacyText` 保存原文，只有用户显式清理才删除。全部诊断留在本机，不自动上传。
