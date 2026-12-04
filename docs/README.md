# TrafArch 文档索引

## 使用与设计

| 文档 | 内容 |
| --- | --- |
| [项目首页](../README.md) · [支持的卡片](../SUPPORTEDCARDS.md) · [更新日志](../CHANGELOG.md) | 安装、读卡、档案管理、兼容性与版本记录 |
| [2.x 设计规范](../design.md) | 页面规则、排版、主题、导航与无障碍验收 |
| [莫奈配色](design/TrafArch_monet_design.md) · [Motion 1.0.1](design/TrafArch_motion_system.md) | 色阶、主题 Token、动效参数与实现映射 |
| [Gallery 指南](GALLERY.md) | 正式、实卡测试与内部样例入口，以及验证方法 |
| [卡面与品牌素材来源](../assets/gallery/BRAND_SOURCES.md) · [线路色号来源](../third_party/railmapgen_palette/README.md) | 资源署名、来源与许可 |

## 开发与维护

| 文档 | 内容 |
| --- | --- |
| [架构与代码所有权](ARCHITECTURE.md) | 功能入口、依赖方向、业务与平台分工 |
| [Android 原生会话契约](NATIVE_SESSION_CONTRACT.md) | NFC、二维码和文件通道的参数及生命周期 |
| [CU 读取与显示边界](CU_READING.md) · [Amusement IC 来源](../third_party/amusement_ic/README.md) | 协议专项说明 |
| [迁移与接手](MIGRATION.md) · [卡片 JSON 格式](JSON_ARCHIVE_FORMAT.md) | 本机档案迁移、完整备份与字段交换 |
| [参考数据工具](REFERENCE_DATA_TOOLING.md) · [城市库维护](CITY_DATABASE_UPDATE.md) | 离线数据发布、校验与维护 |
| [交通卡与线路资料](transit-data/README.md) · [参考数据测试样例](../test/fixtures/reference/README.md) | TU／CU 公开资料与测试数据说明 |
| [CNB 云构建与问答](CNB.md) · [项目协作约束](../AGENTS.md) | 构建入口、配置、开发与交付约束 |

## 历史记录

按记录中的日期和分支查阅交接、排查与验收。当前界面规则见 [2.x 设计规范](../design.md)。

- **设计取舍与验收** · [设计记忆](DESIGN_MEMORY.md) · [2.x 视觉与交互验收](UI_DESIGN_REVIEW.md)
- **Gallery 交接与排查** · [内部预览交接](GALLERY_HANDOFF_20261101.md) · [Windows 测试退出排查](GALLERY_TEST_DIAGNOSIS_20261101.md)
- **JSON 档案实施** · [设计记录](JSON_ARCHIVE_DESIGN.md) · [实施计划](JSON_ARCHIVE_PLAN.md)
- **2026-10-21** · [原包名覆盖安装交付](UPGRADE_HANDOFF_20261021.md) · [完整重构验证](REFACTOR_VALIDATION_20261021.md) · [实卡回归验证](BUGFIX_VALIDATION_20261021.md)
- **2026-10-20** · [GitHub 拉取与合并](GITHUB_PULL_REVIEW_20261020.md) · [FeliCa／CUnion 合并](MERGE_FELICA_CUNION_20261020.md) · [读卡修复与复测](REPAIR_NOTES_20261020.md)
- **专题方案** · [规格](superpowers/specs/) · [实施计划](superpowers/plans/)
