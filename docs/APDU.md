# TrafArch 选卡 APDU 与读卡流程

## 从首页到物理会话

1. 在首页点「开始读取」进入等卡状态。一次读取完成后，点「再次读取」发起下一次。离开首页会退出等卡状态。入口见 [Gallery 实卡界面](../lib/gallery/gallery_live_read.dart) 和 [前台监听条件](../lib/gallery/gallery_foreground_read.dart)。
2. [AppDependencies](../lib/app/app_dependencies.dart) 连接界面和 [ScanController](../lib/features/scan/application/scan_controller.dart)。Dart 通过 `transit_card_analyzer/nfc` 调用 Android，按 `sessionId` 区分物理会话。取消和关闭须等原生层回执，防止旧响应进入新会话。
3. [CardReadCoordinator](../lib/features/scan/application/card_read_coordinator.dart) 先读取当前连接的接口。ISO-DEP 使用 `transceive` 的 `apdu` 参数，NFC-F 使用 `transceiveFelica` 的 `frame` 参数，由 [FelicaReader](../lib/protocols/felica/felica_reader.dart) 处理。双接口结果合并前还需核对同卡证据。[原生会话契约](NATIVE_SESSION_CONTRACT.md)

## ISO-DEP 如何逐应用探测

[LocalCardReader.scan](../lib/features/scan/application/local_card_reader.dart) 依次探测本地应用并为每项保存选择结果、读取证据和错误。一张卡可以有多个钱包，选中第一个钱包后仍会继续。通信可继续时，最后由 [TuCuWalletScan](../lib/features/scan/application/tu_cu_wallet_scan.dart) 依次探测 CU、交通联合电子钱包和交通联合电子现金。

紧接天府通的 CU 探测同时覆盖重庆宜居畅通卡（老版）。选择 CU 后读取 `00 B0 95 00 1E`，用完整公共文件的前四字节确认钱包格式。命中 `00 00 40 00` 时查询 `80 5C 00 02 04`，依次读取 `00 B2 nn C4 17`、`00 B2 nn 84 17`、`00 B2 nn D4 17`，其中 `nn` 为各文件的物理槽号。整个过程共用一次 CU 选择，随后继续探测 TU。详见[重庆老版钱包](CU_READING.md#重庆宜居畅通卡老版)。

先读取电子钱包的身份、余额、交易和过程记录，再选择电子现金。部分卡在电子现金应用内拒绝重新选择主文件，随后也找不到电子钱包。探测顺序不受卡片名称、城市、目录是否存在或目录排序影响。仅在选择主文件已返回完整 `2PAY.SYS.DDF01` 目录时，核对 `6F/A5/BF0C/61/4F` 中的钱包和现金 AID 作为各自的重试依据。不主动选择支付目录或银行应用。目录不作为余额、卡号或交易依据。

TU 选择主文件、电子钱包或电子现金时，若 SELECT 本身返回 `6700` 或 `6A86`，去掉末尾 Le 再试一次。明确声明电子钱包的目录与钱包选择结果 `6A82` 矛盾时，也尝试不带 Le 的钱包命令。GET RESPONSE 返回非零 `6Cxx` 时只修正本条续帧的 Le，续帧拒绝不触发无 Le 重选。钱包选择被拒绝时仍可尝试现金应用。传输中断立即停止，保存已读证据。电子现金 `0B` 日志返回 `6A83` 不代表电子钱包没有行程。

同次扫描内，较早的地方应用也可能在选择主文件时收到目录。仅在分段响应完整拼接且状态成功后核对应用声明。之后的空目录不抹去该声明，下一次扫描重新判断。当卡片声明电子钱包、实际选择却被拒绝时，钱包步骤保留 `PPSE 4F` 中核对过的公开 AID，选择状态仍为拒绝。首页据此区分未能读取该钱包和仅有电子现金应用的卡片。

已选中电子钱包且目录明确列出电子现金时，如果直接选择现金返回 `6A82`，尝试回到 MF。复位成功后再选择一次现金 AID，重新核验 FCI。续帧返回的 `6A82` 不触发复位。复位时移卡也保留之前读出的钱包。

下表展示各步骤常用的只读命令。字节以十六进制表示，空格仅用于分组。每行是对应步骤的例子，各应用按自身响应决定后续命令。

| 用途 | 命令 APDU | 如何判断 |
| --- | --- | --- |
| 选择主文件 MF | `00 A4 00 00 02 3F 00 00` | 按文件标识符选择 `3F00`。CU 收到 MF 拒绝状态后仍可继续按 AID 选应用 |
| 选择 CU 钱包 | `00 A4 04 00 09 A0 00 00 00 03 86 98 07 01 00` | `09` 是后面 9 字节 AID 的长度。核对选择状态及返回的文件控制信息 FCI |
| 选择 TU 电子钱包 | `00 A4 04 00 08 A0 00 00 06 32 01 01 05 00` | 电子钱包与电子现金分别确认。FCI 明确指向其他 AID 时不接受该结果 |
| 读取公共信息 | `00 B0 95 00 1E` | `READ BINARY` 从 SFI `15` 的偏移 0 请求 30 字节 |
| 查询 TU 电子钱包余额 | `80 5C 00 02 04` | `GET BALANCE` 请求 4 字节余额，另行读取的透支额度有不同含义 |
| 读取一条交易明细 | `00 B2 01 C4 00` | `READ RECORD` 的 P1 为记录 1，P2 由 SFI `18` 与模式 `04` 组合 |
| 选择 TU 电子现金 | `00 A4 04 00 08 A0 00 00 06 32 01 01 06 00` | 核对 FCI 中的 AID 和 `9F4D` 声明的消费日志入口 |
| 获取电子现金日志格式 | `80 CA 9F 4F 00` | 用 `GET DATA` 读取日志字段布局，格式缺失时保留原始证据 |

以 CU 的 `SELECT` 为例，`00 A4 04 00` 是 CLA、INS、P1、P2，随后是长度 Lc、应用标识 AID 和期望响应长度 Le。遇到卡片拒绝时，CU 先在 CLA `00` 下尝试带 Le 和不带 Le 的形式，再按相同顺序尝试 CLA `80`。每种尝试都要检查返回结果。TU 电子钱包有自己的选择逻辑。详见 [CU 选择](../lib/protocols/transit/city_union/city_union_reader.dart)、[TU 钱包](../lib/protocols/transit/tunion/tunion_reader.dart)、[电子现金日志](../lib/protocols/transit/tunion/tunion_cash_log.dart)和[命令构造](../lib/protocols/transit/tunion/tunion_apdu.dart)。

## 如何判断响应与重试

- `9000` 表示当前命令成功。仍需检查应用身份、文件长度和记录结构。一次选择成功不能证明余额和交易均已读到。
- `61xx` 表示有后续响应，`6Cxx` 提示调整 Le。是否继续、如何处理 `6100`、`6C00` 或 `6700` 由各协议的交换策略决定。无 Le 的 Case 3 命令要保留最后一个数据字节。[APDU 交换引擎](../lib/protocols/iso7816/apdu_exchange_engine.dart)
- TU 的 READ BINARY 在 GET RESPONSE 中断时，保留之前已拼接的响应数据，不拼入状态字或失败帧。公共文件的完整卡号仍须经过身份校验，已收前缀与 SELECT 中的公共信息冲突时不借用后者补齐。
- TU `0x18` 批量或逐槽响应在续帧中断时，只从已收前缀中提取边界与时钟都有效的完整交易。保留中断原因与响应前缀，不再发送后续指令。
- 读记录遇到 `6A83` 时，需结合当前文件和槽位判断是否到达末尾。卡片返回的拒绝状态与标签离场、连接中断等传输错误分开处理。终止性传输错误会停止后续探测，已成功取得的证据仍保留。

## 从交易记录到行程

TU 的 `0x18` 交易明细、`0x1A` 变长过程记录、`0x1E` 循环过程记录分别解析。批量读取可能只返回文件前缀，读卡器会按记录格式核对并补读。逐槽读取 `0x18` 成功但仅返回非空片段时，保留该槽原文，再检查下一个物理槽。CU 按实际文件和槽位保存响应。[CU 文件说明](CU_READING.md) · [协议机制](ARCHITECTURE.md#协议机制)

采集结束后先等待物理连接关闭，再完成资料匹配和结果发布。新卡由「自动保存」决定是否直接入包，旧卡按「已存在的记录」策略处理。历史行程从已保存批次恢复，保留各次读取的来源。[本机档案](JSON_ARCHIVE_FORMAT.md)

排错时可先用[多应用共存测试](../test/multiapp_coexistence_test.dart)、[钱包选择测试](../test/tu_cu_wallet_scan_test.dart)和[等卡异常测试](../test/scan_polling_failure_test.dart)核对行为。回放只能证明给定输入下的处理结果。反馈实卡问题时请提供设备、系统、应用版本和脱敏后的命令及状态字，隐去完整卡号、UID、行程和原始响应中的个人信息。
