# 交通资料来源与测试

## 在线资料

[更新协调器](../lib/features/reference_data/application/reference_update_coordinator.dart)分别处理 TU、CU、视觉资料和 TU 公交四个通道。应用在本机验签、校验内容、启用资料。[城市资料更新](CITY_DATABASE_UPDATE.md)说明用户入口、失败处理和离线行为。

这些资料的来源整理、制备、清单签发和发布在独立的私有环境进行。请保留发布流程要求的库名、表名、原码、业务记录和前后 SHA-256 对账。不要把输入库、发布文件、清单、线路素材或导出的快照复制到应用仓库。构建 Flutter、配置 Gradle 和同步 CNB 项目问答均无需准备这些文件。

## 视觉资料 V2

新 App 只从 `/reference/v2/visuals/manifest.json` 检查视觉资料。签名清单保留 `kind: trafarch.visuals` 和 `version: 1`，`schemaVersion` 为 `2`；其 `gzip.path` 必须是同源 `/reference/v2/visuals/blobs/{sha256}.sqlite.gz`。验签、大小限制及压缩包和 SQLite 的 SHA-256 校验与 V1 相同。TU、CU 和 TU 公交仍检查各自的 V1 通道。

V2 SQLite 的 `PRAGMA user_version` 为 `2`，原 `visual_pack` 行（`version=1`、`metadata.format=1`）及旧表保持兼容。V2 附加下列文本表，引用必须完整：

| 表 | 字段与约束 |
|---|---|
| `operator_icon` | `operator_id`（主键，`OP-` 加大写 UUID v4）、`operator_name`、`sha256`（引用 `svg_blob`） |
| `city_operator_mapping` | `city_code`（主键）、`operator_id`（引用 `operator_icon`） |
| `line_operator_mapping` | `city_code`、`line_code`（联合主键）、`operator_id`（引用 `operator_icon`）；只登记已启用的线路覆盖 |
| `line_operator_alias` | `city_code`、`protocol`（`TU` / `CU`）、`source_line_code`（前三列联合主键）、`line_code`；`(city_code, line_code)` 引用已启用的线路覆盖 |

城市键是四位十进制 TU 视觉代码；CU 只按已登记的 `palette.cuToTu` 转换。线路代码使用 1–32 个 ASCII 大写字母或数字，排除全零并保留前导零。应用只从独立确认的端点读取这些键：原线路码按其协议从别名表精确查找，不直接以同形的原码查标准线路键。允许使用城市默认的场景在未命中线路覆盖时查城市映射；需要精确线路覆盖的场景不查城市默认。

V2 使用独立的 `visual-packs-v2` 目录和防回滚序号，不与保留的 `visual-packs-v1` 比较，不改写 V1 的激活记录。新版本首次离线或 V2 更新未通过时可继续显示原有 V1 资料；冷启动时不可用的 V2 不阻止读取有效的 V1，也不清除 V2 的防回滚记录。

发放新版 App 前须先在资料服务启用并核验 V2 清单与资料包；运营方尚未登记时可先发包含原视觉资料、运营方表为空的 V2 包。V2 返回 404 或校验失败都不会触发 V1 网络下载；本机无有效缓存时仍可读卡，但图标使用通用样式。继续保留 V1 通道给旧 App。

## 验证更新与查询

在仓库根目录运行以下测试。它们在测试进程内生成最小样例，使用临时目录模拟下载与重启，不访问生产资料源。

```sh
flutter test test/reference_update_coordinator_test.dart test/downloaded_visual_pack_test.dart test/downloaded_bus_tu_test.dart
flutter test test/visual_update_service_test.dart test/reference_gateway_client_test.dart
flutter test test/reference_cache_cleanup_test.dart test/protected_reference_storage_test.dart
flutter test test/tu_lookup_service_test.dart test/downloaded_bus_cycle_lookup_test.dart
```

- 用[站点和公交样例](../test/support/online_reference_fixture.dart)验证缺包、有效更新、错误摘要、拒绝回滚和损坏修复。用[视觉样例](../test/support/rail_visual_fixture.dart)验证图标加载及缺失时的展示。
- 用[查询场景](../test/support/tu_scenario.dart)构造少量记录，覆盖完整键、前导零、别名优先级、历史日期、歧义与同城限制。实卡日志回放保留原始报文和应用选择顺序。
- 资料本身的完整覆盖率、站名与图标目录由资料发布方验证。应用端测试只依赖数据契约和合成样例。

## Suica 原始站点包（2026-11-16）

Suica 独立使用 `assets/suica/suica_stationcode.db` 与 `manifest.json`。它不是
TU/CU 城市扩充表，不经过 TU/CU schema 或 `regions` 查询。发布命令仅从本次
用户提供的 Suica Reader APK 中提取原库，不执行 APK 代码、不联网、不改写
SQLite。

```powershell
python -X utf8 dev/suica/publish_suica.py --source-apk C:\path\suicareader.apk
python -X utf8 dev/suica/publish_suica.py --source-apk C:\path\suicareader.apk --verify
$env:TRAFARCH_SUICA_SOURCE_APK='C:\path\suicareader.apk'
python -X utf8 -m unittest discover -s dev/suica -p test_publish_suica.py -v
```

脚本固定核对所审阅 APK 的 SHA256；更换来源必须重新审阅，不能任意覆盖。
`--verify` 只读比较原始字节和可重现清单；发布保留原库名、两张表、两个索引、
全部 6435 条站点记录及 `user_version=20261017`。源表字段为 `_id`、`areacode`、
`linecode`、`stationorder`、`companyname`、`linename`、`stationname`，nullable 文本
不补默认值；查询按区域/线路/站点三键精确匹配，冲突匹配返回未知。

| 证据 | SHA256 |
|---|---|
| 来源 APK | `5b407a0456f7cf4592ce2964511c642fc6352b04d6a0cc23e855a268df14a132` |
| 原库及发布库（字节相同） | `57d4fe1af5154e9adab0a4a38619fe8095c7f509ac28c743bf554ba199a43abd` |
| 独立 Suica manifest | `1abde5038c9a5f60ff0b4c7c4006d8bf215e20351bf1d3880afc3f361985864f` |

归属保留 Suica Reader（包名 `yanzm.products.suicareader`），数据来自用户提供的
安装包，不将 APK 内第三方依赖的 Apache NOTICE 当作站点库本身的授权声明。
来源许可未核定，清单如实记录此状态。解析器为依据字段事实的独立 Dart 实现，
未复制或执行 APK 中的应用代码。

运行时先核对清单大小与 SHA256，缓存到独立摘要命名文件，再以 SQLite
`OpenMode.readOnly` 打开；异常时保留原始码、报告站名不可用。读卡不依赖网络。
包中记录并不保证为当前运营线路，也不保证卡片所记计费站就是实际上下车站。
原库 `areacode`、`linecode`、`stationorder` 的键值使用十六进制文本语义。
SQLite INTEGER 亲和性使纯数字键以整数存储，含 a–f 的键仍为文本；查询参数应
与原读取器一致，传小写、不补零、不带0x前缀的十六进制字符串。不得通过改写库
把这些键转成十进制，或在查不到时跨区域猜匹配。发布库回归逐项核验6435个源键。
Suica、TU、CU 各自加载、各自释放，用户档案由独立数据库管理。
