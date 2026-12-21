# 线路图标的选择与显示

[行程卡片](../lib/gallery/gallery_rail_line_badge.dart)和应用内「知识库」从已校验的视觉资料中选择图标。视觉资料与站点识别分开加载。图标是否存在不能证明卡片记录属于某条线路，也无法判断运营状态。

## 从读取结果到图标

1. 行程两端分别使用本次已确认的城市与线路证据。历史行程沿用读取时保存的证据。
2. [GalleryRailLineCatalog](../lib/gallery/gallery_rail_line_catalog.dart) 读取已下载的视觉资料，按显示名称和已登记的别名定位素材。跨协议转换只用于显示，不改变原始交易的归属。
3. 深色主题优先选择可用的深色 SVG。加载失败时尝试常规图标。缺少可用图标时，行程可使用配色或通用徽章，知识库保留线路文字。
4. 城市交通方式图标由 [JourneyTransportIcon](../lib/features/trips/journey_transport_icon.dart) 选择。卡片品牌标志单独管理，详见[素材来源](../assets/gallery/BRAND_SOURCES.md)。

## 显示与验证

- 图标索引中的宽高须与 SVG 的 `viewBox` 一致。按原比例显示，避免主题切换时挤压线路文字。
- 视觉包应提供使用内联填充色的 SVG。渲染器对 CSS 类选择器支持有限，图标不可用时保留文字或通用徽章。
- 图案来源和具体文件的绘制者应分别记录。缺少来源时，不将文件标为官方绘制。色板归属见[来源与许可](../third_party/railmapgen_palette/README.md)。
- 相关回归见[线路标识](../test/rail_line_assets_test.dart)、[交通方式图标](../test/metro_journey_icon_test.dart)和[视觉资料校验](../test/downloaded_visual_pack_test.dart)。
