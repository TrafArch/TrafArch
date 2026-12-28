# TrafArch Motion · Adaptive Motion

[总览](01-overview.md) · [布局](02-layout.md) · [导航](04-navigation.md) · [模态](05-modal.md)

本篇继承 TrafArch Motion 1.2 的 Token、语义和无障碍规则。Bottom Sheet 与 End Drawer 进入／退出为 320／240ms，共用 0.40 遮罩。可拖 Sheet 吸附为 260ms，Drawer 调宽为 220ms，Rail 展开与收起为 300ms。居中弹窗为 260／180ms，锚点菜单为 180／140ms。同级页面切换为 200ms，子页进入／返回为 300／260ms。页面网格和 Master–Detail 的补充动效为拟议方向。 [Motion 1.2](../TrafArch_motion_system.md) · [GalleryMotion](../../../lib/gallery/gallery_motion.dart)

## Token 继承

时长沿用 `instant` 100ms、`fast` 160ms、`normal` 220ms、`medium` 300ms、`slow` 400ms。四个缓动角色取 `standard`、`emphasized`、`decelerate`、`accelerate`，跟手进度用 `linear`。对应原 spec 的 `easeStandard`、`easeEmphasized`、`easeDecelerate`、`easeAccelerate`、`easeLinear`。具体曲线、时长和场景别名由 GalleryMotion 统一维护，首轮值在设备上验证后统一定稿。 [基础 Token](../TrafArch_motion_system.md#71-基础-token)

## 模态转场

| 场景 | 入场／退场 | 连续性要求 |
| --- | --- | --- |
| Bottom Sheet | 底部上移进入，沿同一路径返回，遮罩同步 | 容器与内容连续，拖动进度跟手并可反向，释放后吸附、关闭或回弹 |
| End Drawer | 从主内容右侧进入并向右退出，遮罩同步 | 主页面位置稳定。内容可短暂延迟渐入。Drawer 边缘关闭手势为待验证条件 |
| Centered Dialog | 淡入时上移 18dp，淡出时下移 12dp，缩放 0.985–1 | 支持按钮、遮罩、系统返回及可关闭弹窗的下拉。删除确认的正文按可见高度裁切 |
| Drawer 动态宽度 | 以共享曲线重算并平滑调整 | 保留滚动、焦点和选中项，内容随宽度重排。手势中优先跟手，避免背景横移、文字及图片闪烁 |

从可测量的行程票据打开详情时，Bottom Sheet 和 End Drawer 从票据处展开并收回，内容随窗口等比缩放并在展开途中交接。没有源锚点时保持上表的默认转场。卡包从列表卡片展开到整个详情视口，宽屏时不覆盖侧栏；程序直达详情不触发。首页「年度总结」从入口按钮展开到整个年度足迹视口，返回时收回原按钮。年度足迹里的站点、线路、城市、月份和列表入口从点中位置展开到对应子页。见 [卡片与行程共享转场](../TrafArch_motion_system.md#310-卡片与行程共享转场)。

半模态和抽屉切换时，原票据由当前承载详情的窗口负责恢复。转场沿用同一笔票据的标识，即使缩窗时列表回收该行，放大后重新构建的行也保留占位。旧窗口销毁时保持票据隐藏。点遮罩或用系统返回手势关闭详情时，票据收回到原位置并减速落位，原票据在弹层消失的同一帧恢复显示和点按。

转场控制与业务内容解耦。可参考原 spec 的 `ModalMotionController`、`ModalTransition` 及 Sheet、Drawer、Dialog、Dynamic Sizing 转场职责，沿用实际 Gallery 路由、Token 与可逆进度。

## 导航、网格和窗口重排

- 底栏和 Rail 共用选中状态。切换导航形态时保留页面与滚动，固定标题区保持连续。
- Rail 展开／收起与 Glance 重排协调。图标和数值保持视觉关联，展开后标签渐入，收起时标签先淡出。Compact 点击展开、定位和短暂高亮。新的操作可以中断或反向。 [Navigation](04-navigation.md)
- 网格按局部约束重排，维持卡片身份、顺序、焦点和滚动锚点。Master–Detail 增减详情区时保留当前记录及列表上下文。 [Trip](08-trip.md) · [Experts](09-experts.md) · [Card Pack](10-card-pack.md)
- 旋转、分屏、缩放窗口或铰链变化时优先保留业务内容与编辑状态，随后调整布局。无法平滑换型时，可在下次打开时采用新的呈现方式。 [布局](02-layout.md) · [模态](05-modal.md)

## 返回、手势与中断

每次返回处理顶层可返回对象。现行顺序是根导航器浮层、Gallery 内层的菜单／弹层／裁切编辑，再到子页。预测性返回开始时锁定目标与可逆进度。手势更新驱动此层，取消恢复原态，完成运行剩余退出动画后只处理该层。根导航器上的居中弹窗与内层弹层共用这一跟手契约。所有模态共享返回契约，直至提交前保持内容挂载。Android 决定返回手势起始边缘，Drawer 处理自身视觉方向。 [Gallery 返回与路由](../../../lib/gallery/gallery_navigation.dart)

跟手路径使用线性进度，释放后使用统一缓动。反向或重算目标从当前状态接续，旧动画回调须让位于新的交互状态。退出中的内容退出触控、焦点和语义遍历。Drawer 如启用边缘拖动，需要检查系统返回、页面横滑和误关闭的冲突。拖动以外保留显式关闭入口。

开启减少动态效果时，自适应 Sheet 和 Drawer 使用 100ms 淡入淡出，宽度及 Rail 展开直接到达目标态。关闭、拖动与系统返回仍可操作。

## 验收与待确认

- 检查三种方向与遮罩、拖动反向和回弹、快速开关、预测性返回取消与提交，以及减少动态效果。确认焦点、列表和编辑状态保留。
- 检查窗口变化、网格重排、Drawer 动态宽度和 Glance 定位时的闪烁、跳位与重复入场。Android 真机验证手势竞争、输入法和帧率。
- 待统一各模态最终时长、曲线映射、遮罩透明度、Drawer 尺寸过渡时长、边缘拖动启用条件和多弹层动画优先级。Rail 展开／收起与速览定位动画时长随导航验收确认。

来源为 spec2 `5-Adaptive Modal Motion.md`，动效方向已确认，时长与曲线映射待整合。
