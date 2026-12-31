# 卡包品牌标志来源

标志仅用于识别对应卡片，商标权归各品牌所有，不表示合作或背书。运行时读取本地文件，不联网获取标志。

- 交通联合 [tunion-logo.svg](tunion-logo.svg) 沿用项目已有的官方原色 SVG。
- Suica [suica-logo.svg](suica-logo.svg) 来自 [Wikimedia Commons](https://commons.wikimedia.org/wiki/File:Suica_logo.svg)。保留原始单色字标路径，去掉字腔内多余的白色填充以保持透明。暗色与图片卡面使用浅色单色版本保证可见性。
- 八达通 [octopus-logo.svg](octopus-logo.svg) 来自 [Wikipedia](https://en.wikipedia.org/wiki/File:Octopus_Card.svg)，来源记录指向[八达通官方宣传材料](https://www.octopus.com.hk/en/document/order-mpos-posm.pdf)。从原 SVG 提取彩色无限环标志，保留路径与原色，去掉卡片灰底和附属白色字标。
- 城市一卡通 [city-union-logo.png](city-union-logo.png) 为 2026-11-21 提供的原始 PNG，包含蓝色图形、红色 City Union 字样、白底和边框。
- [lingnan-tong-logo.png](lingnan-tong-logo.png) 和 [shenzhen-tong-logo.png](shenzhen-tong-logo.png) 为 2026-11-22 提供的岭南通、深圳通透明 PNG。项目在 [e040bb2](https://github.com/TrafArch/TrafArch/commit/e040bb2) 接入，未附运营方原始下载地址。

Suica 与八达通的外部素材检索于 2026-11-12。其余素材按各条记录追溯。交通联合与本地应用同时存在时可同时显示两个品牌，判定见[卡面组件](../../lib/gallery/gallery_components.dart)。品牌标志与[线路、城市标志](../../docs/LINE_ASSETS.md)分别管理。

## 四社通品牌标志

2026-12-31 获取。以下文件只用作品牌标志。卡面背景由 [Gallery 组件](../../lib/gallery/gallery_amusement_card.dart) 绘制。

- [Aime](aic-aime.png) 来自 [SEGA Aime 服务网站的图标](https://my-aime.net/apple-touch-icon.png)。
- [Banapass](aic-banapass.svg) 使用 [Bandai Namco 的紧凑版标志](https://bandainamco-am.co.jp/groupHeader/logo/groupLogo-01-sp.svg)，把样式表中的红色填充移到对应路径，便于 Flutter 直接绘制。卡包沿用读卡器的 Banapass 名称，参见[品牌更名说明](https://bandainamco-am.co.jp/am/NEWS/BandaiNamcoPassport.html)。
- [e-amusement](aic-e-amusement.png) 来自 [KONAMI e-amusement 网站的图标](https://p.eagate.573.jp/gate/p/images/common/elogo_256_256.png)。
- [NESiCA](aic-nesica.png) 来自 [TAITO NESiCA 网站的图标](https://nesica.net/Content/images/ico_117_nesica.png)。
