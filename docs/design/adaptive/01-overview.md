# Adaptive Design Overview

本规范面向 TrafArch 2.x 的平板、折叠屏、横屏及可调整大小的窗口，延续手机端的读卡、行程和档案工作流。大屏适配以可读性、连续操作与主页面上下文为先。窗口改变时优先保留选中项、焦点、滚动、查询、编辑及读取状态。基础视觉、语义和手机端行为以现行规范为基线。 [2.x 设计规范](../../../design.md) · [设计记忆](../../DESIGN_MEMORY.md)

## 文档关系

| 编号 | 规范 | 职责 |
| --- | --- | --- |
| 02 | [Responsive Layout System](02-layout.md) | 安全窗口、断点、分屏和铰链 |
| 03 | [Adaptive Color System](03-color.md) | 继承现有色彩引擎，定义大屏表面角色 |
| 04 | [Adaptive Navigation & Sidebar Glance](04-navigation.md) | 底栏、Rail 和用户自定义速览 |
| 05 | [Adaptive Modal System](05-modal.md) | 呈现决策、内容模板和 Drawer 宽度 |
| 06 | [TrafArch Motion · Adaptive Motion](06-motion.md) | 导航、重排、模态、手势与返回 |
| 07 | [Home Adaptive Layout](07-home.md) | 首页中央极简布局 |
| 08 | [Trip Adaptive Layout](08-trip.md) | 行程主从布局和详情模板 |
| 09 | [Experts Adaptive Layout](09-experts.md) | 专家网格及卡片密度 |
| 10 | [Card Pack Adaptive Layout](10-card-pack.md) | 卡包网格、卡片详情和裁切 |
| 11 | [Knowledge Base Adaptive Layout](11-knowledge-base.md) | 两级浏览、常驻搜索及命中定位 |
| 12 | [年度足迹](12-annual-footprints.md) | 跨卡年度统计、排行与明细 |

页面规范引用基础系统的断点、色阶、动效和交互约束，并记录各自的内容与验收。

## 实施顺序与状态

代码从 `32ec726` 同步后开始实施。下表记录首轮交付顺序，具体尺寸与动效参数是 Flutter 回归和真机验收的基准。

| 顺序 | spec2 来源 | 文档落点 | 状态 |
| --- | --- | --- | --- |
| 1 | `2-Adaptive Modal Presentation Spec.md` | [Modal](05-modal.md) | 贡献者、许可证详情和行程详情使用自适应呈现 |
| 2 | `5-Adaptive Modal Motion.md` | [Motion](06-motion.md) | 共用遮罩、转场、预测性返回与减少动态效果 |
| 3 | `3-Dynamic Drawer Sizing.md` | [Modal](05-modal.md) · [Motion](06-motion.md) | 按内容类别、空间和字号求宽度 |
| 4 | `4-Trip Detail Sheet.md` | [Trip](08-trip.md) | 统一交易摘要、路径、基础字段与可复制技术信息 |
| 5 | `1-Sidebar Glance Specification.md` | [Navigation](04-navigation.md) · [Motion](06-motion.md) | 两态速览支持添加、排序、恢复默认及本地金额隐私 |

`0-overview.md` 提供整理顺序和页面方向。五份专项规范的行为、参数和待验证项目归到上表对应文档。Home、Trip Master–Detail、Experts、Card Pack 和 Knowledge Base 的大屏重排为拟议的页面工作。

## 技术约束

- Flutter Gallery 的正式、实卡测试和样例入口共用页面与主题。以活动窗口和内容约束适配，系统手势区、键盘和实体铰链由共享窗口策略处理。 [布局](02-layout.md) · [Gallery 指南](../../GALLERY.md)
- 呈现层复用已有控制器和业务数据。保留读卡只读边界、原始匹配证据及本地隐私约定。 [架构](../../ARCHITECTURE.md) · [项目约束](../../../AGENTS.md)
- 主题沿用 Monet 和六套预设。动效沿用 GalleryMotion、系统减少动态效果与 Android 返回契约。 [色彩](03-color.md) · [动效](06-motion.md)

## 验收

- 对照手机、平板、横屏、分屏、自由窗口和有实体铰链的活动子屏。检查门槛两侧、字号、键盘、手势／三键导航以及主页面和浮层使用同一坐标。
- 窗口、主题与导航形态切换后，核对滚动、选中项、输入、裁切和读取状态。确认无重复取数、无交互层跳出、每次返回只处理目标层。
- 使用浅色、暗色、六套预设及有效／无效的系统莫奈，验证表面层级、文字与焦点对比。检查读屏、键盘、关闭按钮、拖动和减少动态效果。
- Widget 检查覆盖布局与状态，Android 真机检查系统预测性返回的取消与提交、手势冲突、输入法和帧率。项目暂缓事项按协作约束登记。 [项目约束](../../../AGENTS.md)
