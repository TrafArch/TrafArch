# Adaptive Modal System

[总览](01-overview.md) · [布局](02-layout.md) · [色彩](03-color.md) · [导航](04-navigation.md) · [动效](06-motion.md)

## 现行基线与实施范围

半模态、右侧抽屉、居中确认和锚点菜单沿用 Gallery 的主题与返回优先级。贡献者和许可详情的可拖半模态以 57% 为初始位，可展开至 90%。行程详情按内容定高，最高 90%。切换为抽屉或切回半模态时，正文沿用当前详情的滚动位置。若滚动尚未结束，切换前记下当前偏移，按新视口的可滚动范围恢复。关闭后重新打开从顶部开始。 [2.x 设计规范](../../../design.md) · [Gallery 弹层](../../../lib/gallery/gallery_overlays.dart)

## 呈现与决策

| 内容 | 手机／不足宽窗 | 空间适合时 |
| --- | --- | --- |
| Contributors | Bottom Sheet | End Drawer，轻量 |
| 开源许可详情 | Bottom Sheet | End Drawer，阅读 |
| 年度足迹年末来信 | Bottom Sheet，约 90% 高 | End Drawer，阅读 |
| 行程详情 | Bottom Sheet | 有详情栏时复用详情栏，其他入口可用 End Drawer |
| 卡片详情 | 既有子页 | 拟评估详情栏或详情 Drawer |
| 简单确认、简短决策 | Centered Dialog | Centered Dialog |
| 年度足迹年份、天府通余额 | 右对齐的锚点菜单，宽度不足时选择按钮换行 | 沿用同一按钮和菜单，按最长选项为勾选标记留位 |
| 轻量选择器 | 保留原方式 | 保留原方式，可评估锚点 Popover |
| 图片裁切 | 专用编辑态 | 专用编辑态，按可用编辑空间重排 |

原 spec 列出裁切进入 Sheet 或 Drawer 的候选，并提出 Complex Editing 宽度类别。当前裁切采用专用编辑态。 [卡包与裁切](10-card-pack.md)

- **Bottom Sheet** 从底部进入，顶部圆角，拖动指示器按场景显示。正文独立滚动，提供关闭按钮，按场景支持遮罩点击和下拖关闭，遵循系统返回。表面和滚动视口都铺至底边，末尾内边距保证滚到底时末行完整避开手势条，不用外层安全区截短视口。图片裁切器的固定操作行自行避让。键盘已占用的高度不再计入底部留白。
- **End Drawer** 从主内容右侧进入，覆盖主内容而保持原页面布局宽度。主页面在遮罩下继续可见，左侧 Rail 保持独立固定。Drawer 内容独立滚动，关闭按钮和系统返回可用，避开系统手势区。
- **Centered Dialog** 承载短确认、简短选择与即时决策。复杂编辑走专用编辑态，长文本走阅读模板。

Resolver 先判断内容职责与已有宿主。活动子屏达到 840×480dp 的安全窗口门槛后，再按扣除 Rail 后的空间计算 Drawer 宽度。键盘改变面板可见高度，呈现决策使用稳定 Insets。当前窗口无法满足宽度预算时回退到相应的 Sheet 或内容宿主。 [布局](02-layout.md)

## 动态 Drawer 宽度

`W` 为扣除系统安全区及 Rail 等固定布局后的主内容宽度。首轮使用 280dp 主页面可见宽度预算。基于内容供给最小、理想、绝对最大宽度及相对上限。实际宽度计算如下。

```text
limit = min(maxWidth, W × maxRatio, W − 280dp)
readable = minWidth × textScale
preferred = preferredWidth × textScale
limit < readable → 回退呈现
其他情况 → clamp(preferred, readable, limit)
```

首轮实现的字号因子为 `max(1, textScaler.scale(15) / 15)`。宽度均以 dp 为单位。

| 类别 | 原 spec 比例范围 | 首轮最小／理想／最大 | 首轮占比上限 | 典型内容 |
| --- | --- | --- | --- | --- |
| Lightweight | 30–38% | 300 / 340 / 420 | .38 | Contributors、简短结构化信息 |
| Detail | 38–48% | 340 / 440 / 560 | .48 | 行程详情。卡片详情是后续候选 |
| Reading | 45–55% | 360 / 500 / 640 | .55 | 开源许可、长文本 |
| Complex Editing | 55–70% | 待确认 | 待确认 | 原 spec 的较大编辑容器，裁切沿用专用编辑态 |

贡献者使用紧凑行宽。许可正文控制可读行长。行程详情容纳摘要、进出站路径、金额和完整技术字段。编辑容器应给图片预览及控制区留出连续可用空间。 [行程模板](08-trip.md) · [卡包编辑](10-card-pack.md)

## Shell、状态与窗口变化

业务内容提供标题、操作、字段、可访问名称与滚动内容。统一 Shell 管理边界、遮罩、焦点、关闭、返回及动效。原 spec 建议 `ModalShell`、`ModalController`、`ModalResolver`、`ModalConfig`、`ModalMotion`、`ModalContent` 和 `DrawerSizingConfig`，命名随 Gallery 落地方式核对。

跨阈值时保留挂载内容、表单、当前记录、选中项、阅读与滚动位置、焦点和编辑状态。优先平滑换型或调整宽度，手势期间先保持连续性。无法平滑转换时，保留当前宿主并在下次打开时采用新呈现。宽度调整期间主页面保持原位，业务数据沿用原来源和缓存。 [动效](06-motion.md)

## 验收与待确认

- 命中门槛后检查宽度预算、字号放大、主页面可见区和回退。验证短名单、长许可及行程详情使用合适的宽度。
- 检查手机上的 Sheet、Drawer 覆盖主内容时的 Rail 和主页面、不同宿主的关闭／返回，以及旋转、缩窗和输入法出现时的状态保留。
- 待验证 Resolver 断点、规则优先级和各内容默认呈现，Drawer 最小／最大／比例和可见区预算，以及活动手势期间和窗口变化时的实时换型策略。Drawer 边缘拖动、遮罩和宽度动画待设备验证。 [动效](06-motion.md)

来源为 spec2 `2-Adaptive Modal Presentation Spec.md` 和 `3-Dynamic Drawer Sizing.md`，呈现方向已确认，参数为首轮验证值。
