# TrafArch 文档索引

## 使用与设计

| 文档 | 内容 |
| --- | --- |
| [项目首页](../README.md) · [支持的卡片](../SUPPORTEDCARDS.md) · [更新日志](../CHANGELOG.md) | 安装、读卡、档案管理、兼容性与版本记录 |
| [2.x 设计规范](../design.md) | 页面规则、排版、主题、导航与无障碍验收 |
| [Adaptive Design Overview](design/adaptive/01-overview.md) | 平板与折叠屏适配总纲、基础系统及五个页面规范 |
| [莫奈配色](design/TrafArch_monet_design.md) · [Motion 动效规范](design/TrafArch_motion_system.md) | 色阶、主题 Token、动效参数与实现映射 |
| [Gallery 指南](GALLERY.md) | 正式、实卡测试与内部样例入口，以及验证方法 |
| [卡面与品牌素材来源](../assets/gallery/BRAND_SOURCES.md) · [线路色号来源](../third_party/railmapgen_palette/README.md) | 资源署名、来源与许可 |

## 开发与维护

| 文档 | 内容 |
| --- | --- |
| [架构与代码所有权](ARCHITECTURE.md) | 功能入口、依赖方向、业务与平台分工 |
| [技术栈与项目实现](TECH_STACK.md) · [选卡 APDU 与读卡流程](APDU.md) | 源码入口、逐应用探测、兼容重试与状态字处理 |
| [Android 原生会话契约](NATIVE_SESSION_CONTRACT.md) | NFC、二维码和文件通道的参数及生命周期 |
| [CU 读取与显示边界](CU_READING.md) · [Amusement IC 来源](../third_party/amusement_ic/README.md) | 协议专项说明 |
| [迁移与接手](MIGRATION.md) · [卡片 JSON 格式](JSON_ARCHIVE_FORMAT.md) | 本机档案迁移、完整备份与字段交换 |
| [资料来源与测试](REFERENCE_DATA_TOOLING.md) · [城市资料更新](CITY_DATABASE_UPDATE.md) | 应用内下载、校验、离线使用和故障排查 |
| [线路图标展示](LINE_ASSETS.md) · [视觉包测试](../test/downloaded_visual_pack_test.dart) | 素材选择、主题适配与回归测试 |
| [CNB 发布与问答](CNB.md) · [项目协作约束](../AGENTS.md) | main 自动发布、手动构建、transit 维护和交付约束 |

## 历史记录

变更按实际日期记录在[更新日志](../CHANGELOG.md)中。各月实现与验收明细见 [2026 年 12 月](changelog/2026-12.md)、[11 月](changelog/2026-11.md)和 [10 月](changelog/2026-10.md)。

验收记录对应文中注明的版本和环境。当前界面规则见 [2.x 设计规范](../design.md)。

- **设计取舍与验收** · [设计记忆](DESIGN_MEMORY.md) · [2.x 视觉与交互验收](UI_DESIGN_REVIEW.md)
- **Windows Gallery 测试** · [原生进程访问冲突的实验记录](GALLERY_TEST_DIAGNOSIS_20261101.md)
- **JSON 档案实施** · [v7 迁移的首次验收](MIGRATION.md#历史迁移验收记录)
- **2026-10-21** · [原包名覆盖安装交付](UPGRADE_HANDOFF_20261021.md) · [完整重构验证](REFACTOR_VALIDATION_20261021.md) · [实卡回归验证](BUGFIX_VALIDATION_20261021.md)
- **2026-10-20** · [GitHub 拉取与合并](GITHUB_PULL_REVIEW_20261020.md) · [FeliCa／CUnion 合并](MERGE_FELICA_CUNION_20261020.md) · [读卡修复与复测](REPAIR_NOTES_20261020.md)
- **Suica／Amusement IC** · [Suica 历史设计](superpowers/specs/2026-11-16-suica-history-design.md) · [实施与验证记录](superpowers/plans/)
- **八达通** · [早期联网实验](superpowers/specs/2026-11-17-octopus-online-design.md) · [替换为本地余额读取及归档修复的验收](superpowers/plans/2026-11-17-octopus-thirdparty-replacement.md)

### 已归并的实施记录

- **2026-11-01 Gallery 内部预览** · 提交 `4f3195f` 首次引入内部预览，当时通过 beta 开关进入样例。交接的最后一轮测试中断，视觉比对暂缓，早期 APK 也未完成清单及签名核验。现行入口见 [Gallery 指南](GALLERY.md)。
- **2026-11-17 八达通联网统一入口** · 当时全量 3220 项、相关导航等专项 157 项通过，静态检查有 5 条既有 info。原签名 ARM64 Release `1.0.8-beta.2` 的 Android versionCode 为 2201，包名、显示名、签名、CRC 和 16 KiB 对齐通过，数据库及清单哈希一致。设备安装、实体卡和汇率更新未验收。后续切换为本地只读余额读取，现行行为见 [架构说明](ARCHITECTURE.md#八达通本地余额读取)。

以下命令从 `main` 与 `dev/makitoid` 的共同历史提交取回归并前的交接全文、任务清单和测试记录。

```powershell
$archiveCommit = '9ac2ced2361a8f0c8ad433e20d4322dd7de86f35'
git show "${archiveCommit}:docs/GALLERY_HANDOFF_20261101.md"
git show "${archiveCommit}:docs/JSON_ARCHIVE_DESIGN.md"
git show "${archiveCommit}:docs/JSON_ARCHIVE_PLAN.md"
git show "${archiveCommit}:docs/superpowers/plans/2026-10-20-project-refactor.md"
git show "${archiveCommit}:docs/superpowers/plans/2026-10-20-project-refactor-progress.md"
git show "${archiveCommit}:docs/superpowers/plans/2026-11-17-octopus-online.md"
git show "${archiveCommit}:docs/superpowers/plans/2026-11-17-octopus-unified-read.md"
git show "${archiveCommit}:docs/superpowers/specs/2026-11-17-octopus-unified-read-design.md"
```
