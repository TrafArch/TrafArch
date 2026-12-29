import 'dart:convert';

import 'city_union_models.dart';
import 'cj_t331_fields.dart' as cj;

/// CJ/T 331-2016 表 9：电子钱包充值交易明细记录文件解析器
/// （SFI 0x1A，循环记录文件，单条记录长度 0x17=23 字节）。
///
/// 单条记录结构（字节编号按标准表格 1 起计数）：
/// - 01-02 电子钱包充值交易序号（HEX 大端）；03-05 预留（HEX 原样保留）；
/// - 06-09 交易金额（HEX 大端）；10 交易类型（02 充值）；
/// - 11-16 交易终端编号（BCD 12 位数字）；17-20 交易日期（BCD YYYYMMDD）；
/// - 21-23 交易时间（BCD HHMMSS）。
///
/// 责任边界与读取约定：
/// - 本解析器只接受单条完整 23 字节记录（READ RECORD 单条读取）；
///   0x17 为单条记录长度而非文件长度，不按 23 字节对整文件切片；
///   循环记录的选取（最新记录 / 覆盖顺序）由读取层按 COS/NFC 接口与
///   完整标准规则确认后逐条传入，不假定记录 1 是最新交易；
/// - 金额字段是 HEX 而非 BCD，且表 9 未定义金额单位与小数位，
///   本解析器只保留原始十六进制与十进制大端值，不擅自换算为元；
/// - 终端编号是 BCD，保留 12 位数字前导零（不转整数）；
/// - 记录长度、字节值范围等结构性错误抛 [FormatException]；
///   单字段 BCD / 日期 / 时间异常只标记该字段（[CjField]），
///   其他字段照常解析，不丢弃整条记录；
/// - 交易类型未知（非 0x02）不抛异常，按"未知类型"解析并保留
///   原始记录，便于排查与按标准扩展。
class CjT331WalletRechargeParser {
  CjT331WalletRechargeParser._();

  /// 文件 SFI（0x1A）。
  static const int sfi = CityUnionFileIds.walletRecharge;

  /// 单条记录长度 0x17（十进制 23 字节；该文件为循环记录文件，
  /// 读取层按记录边界逐条传入）。
  static const int recordLength = cj.walletRecordLength;

  /// 解析一条完整的 23 字节充值交易记录。
  ///
  /// [input] 为单条记录内容（23 字节，0 起 Dart 数组下标）。
  /// 长度不符或字节值越界（读取层错误）时抛 [FormatException]；
  /// 字段级编码 / 日期 / 时间异常不抛异常，记录在对应 [CjField] 上。
  static CjT331WalletRecharge parseRecord(
    List<int> input, {
    int? recordNumber,
    int? sourceSfi,
  }) => cj.parseWalletRecord(
    input,
    sfi: sfi,
    sourceSfi: sourceSfi,
    recordNumber: recordNumber,
    create: CjT331WalletRecharge.new,
  );

  /// 调试输出：解析结果格式化 JSON（含字段明细与原始值）。
  static String toPrettyJson(CjT331WalletRecharge record) =>
      const JsonEncoder.withIndent('  ').convert(record.toJson());
}
