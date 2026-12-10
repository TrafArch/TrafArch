# Adaptive Color System

[总览](01-overview.md) · [布局](02-layout.md) · [导航](04-navigation.md) · [模态](05-modal.md)

## 版本继承

本篇是 **Monet Adoptive Canvas 1.2x 的自适应布局扩展**。配色专题保留 V1.1（2.6）的设计记录，其「1.2x 当前实现」及 2.x 设计规范描述现行配色。该版本链继续提供种子色、色阶、Token、持久化 ID 和全局过渡。本篇增加大屏角色映射及对应验收。 [Monet Adoptive System](../TrafArch_monet_design.md) · [2.x 设计规范](../../../design.md)

## 现行引擎与表面

- HCT 构建交互、固定语义及图表色阶。OKLCH 生成 Canvas 与表面色，并通过降低色度映射至 sRGB。交互色随主题，成功、警告、错误和信息的语义保持稳定。 [颜色引擎](../../../lib/gallery/gallery_color_engine.dart) · [图表色板](../../../lib/gallery/gallery_chart_palette.dart)
- Android 默认启用壁纸莫奈，启动及回到前台读取系统 Primary、Secondary、Tertiary。辅助色缺失由主色生成，系统主色不可用时回退靛蓝，关闭莫奈恢复手动预设。预设为靛蓝、青绿、藤紫、蔷薇、麦金、雾灰，共用相同语义角色。卡面及其裁切与应用取色独立。
- 亮色 Canvas 低彩度染色，OKLCH 明度 0.972，彩色种子的画布色度范围 0.008–0.018。普通内容卡片保持中性白。暗色 Canvas 近中性，明度 0.145、彩色种子色度 0.003，内容卡片与浮层分层染色，明度分别为 0.239、0.350。以上为现行专题中的基准。
- 复用 Canvas、Surface、Surface Elevated、Surface Container／High、Outline、Primary／On Primary 和现有语义前景。浅影配细线，悬浮面与模态各用对应表面、阴影和遮罩，暗色通过表面明度和细边界分层。 [主题实现](../../../lib/gallery/gallery_theme.dart)

## 拟议的大屏组件映射

| 组件 | 角色与状态 |
| --- | --- |
| 主页面、Master–Detail、页面网格 | 共用 Canvas，详情表面和卡片走 Surface，通过间距或 Outline 划分。阅读栏保持层级和行长 |
| Rail／Glance | Rail 使用语义导航表面，选中、键盘焦点和速览定位高亮使用现有交互层级。速览数值主显，标签使用次级前景，分隔线使用 Outline |
| End Drawer／Sheet／Dialog | 继承现有模态表面和边界。Drawer 遮罩作用于主内容区。技术字段、分隔线及操作按现有语义角色取色 |
| 行程路径、金额和图表 | 线路 SVG／色号按既有匹配证据解析，回退到通用徽章。配合标签、图标或正负符号表达方向。图表保留分类 ID 和连续数值色阶 |
| 卡包网格与图片卡面 | 卡片外层走内容表面。自定义图片使用亮暗模式各自的中性黑遮罩，按当前裁切的整体和局部亮度调整 |

## 验收与待确认

主题过渡同步更新常驻导航、正文及浮层，继续使用现行 260ms 颜色过渡与系统减少动态效果规则，并保留路由、滚动和焦点。测试六套预设和莫奈的亮暗组合，检查实际背景上的小字号文字对比度至少 4.5:1、标准模式图形以 3:1 为目标，验证阴影、分隔、焦点、选中与隐私占位。Rail 的表面层级、主从区域边界和 Drawer 遮罩强度待在大屏样例中验证。 [动效](06-motion.md) · [项目约束](../../../AGENTS.md)
