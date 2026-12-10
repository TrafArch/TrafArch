import 'dart:convert';

import 'city_union_codec.dart';
import 'city_union_models.dart';
import 'cj_t331_fields.dart' as cj;

/// CJ/T 331-2016 表 5：公共应用基本信息文件解析器
/// （SFI 0x15，0x1E=30 字节）。
///
/// 读取层（NFC）负责选卡、选应用并读取 SFI 0x15 的完整 30 字节内容；
/// 本解析器只做数据解释，不含写卡或密钥操作：
/// - 按标准表格固定字节偏移逐字段解析，BCD 与 HEX 分别处理；
/// - BCD 字段保留前导零（不转整数），日期字段做真实日历校验；
/// - 字段级异常（BCD / 日期非法）只标记该字段并保留原始字节，
///   其他字段照常解析，不丢弃整张卡的其他解析结果。
class CjT331PublicInfoParser {
  CjT331PublicInfoParser._();

  /// 文件 SFI。
  static const int sfi = CityUnionFileIds.publicBasicInfo;

  /// 标准文件长度 0x1E（十进制 30 字节，非 30 个字符）。
  static const int expectedLength = 0x1E;

  /// 解析表 5。
  ///
  /// [input] 为 SFI 0x15 完整文件内容（30 字节，0 起 Dart 数组下标）。
  /// 长度不符或存在越界字节值（读取层错误）时抛 [FormatException]；
  /// 单字段编码/日期异常不抛异常，记录在对应 [CjField] 上。
  static CjT331PublicInfo parse(List<int> input) {
    if (input.length != expectedLength) {
      throw FormatException(
        '公共应用基本信息文件长度错误：'
        '期望 0x1E（30 字节），实际 ${input.length} 字节',
      );
    }
    final data = _validate(input);

    // 01-02 发卡方代码（BCD，保留前导零）
    final issuer = cj.bcdField(data, 0, 2, 'issuerCode', '发卡方代码');

    // 03-04 城市代码（HEX；附十进制值便于核对）
    final cityDecoded = CityUnionCodec.hex(data.sublist(2, 4));
    final city = cj.hexField(
      data,
      2,
      2,
      'cityCode',
      '城市代码',
      note: '十进制值 ${int.parse(cityDecoded, radix: 16)}',
    );

    // 05 多算法支持（BCD；具体含义待核对标准注释，不做推断）
    final multiAlgorithm = cj.bcdField(
      data,
      4,
      1,
      'multiAlgorithmSupport',
      '多算法支持',
    );

    // 06 行业代码（BCD）
    final industry = cj.bcdField(data, 5, 1, 'industryCode', '行业代码');

    // 07-08 预留（原样保留）
    final reserved1 = cj.hexField(data, 6, 2, 'reserved1', '预留');

    // 09 互联互通启用标识：00 未启用，非 00 启用
    final enabled = cj.hexField(
      data,
      8,
      1,
      'interconnectionEnabled',
      '互联互通启用标识',
      note: data[8] == 0x00 ? '未启用' : '已启用',
    );

    // 10 应用版本（HEX）
    final appVersion = cj.hexField(data, 9, 1, 'applicationVersion', '应用版本');

    // 11-12 互联互通标识（标准资料说明与城市/项目代码相同；
    // 仅对不一致给出提示，两个字段仍分别展示，不擅自修改卡片数据）
    final interopDecoded = CityUnionCodec.hex(data.sublist(10, 12));
    final interopId = cj.hexField(
      data,
      10,
      2,
      'interconnectionId',
      '互联互通标识',
      note: interopDecoded == cityDecoded
          ? '与城市代码一致'
          : '与城市代码不一致（城市代码 $cityDecoded）',
    );

    // 13-20 用户卡应用序列号（8 字节，按发卡方实际编码自适应解码为纯数字）
    final serial = _cardNumberField(
      data,
      12,
      8,
      'applicationSerialNumber',
      '用户卡应用序列号',
    );

    // 21-24 应用启动日期（BCD YYYYMMDD）
    final startDate = cj.bcdDateField(
      data,
      20,
      'applicationStartDate',
      '应用启动日期',
    );

    // 25-28 应用有效日期（BCD YYYYMMDD）
    final expiryDate = cj.bcdDateField(
      data,
      24,
      'applicationExpiryDate',
      '应用有效日期',
    );

    // 29-30 预留（原样保留）
    final reserved2 = cj.hexField(data, 28, 2, 'reserved2', '预留');

    final fields = <CjField>[
      issuer,
      city,
      multiAlgorithm,
      industry,
      reserved1,
      enabled,
      appVersion,
      interopId,
      serial,
      startDate,
      expiryDate,
      reserved2,
    ];

    return CjT331PublicInfo(
      issuerCode: issuer.decoded,
      cityCode: city.decoded,
      multiAlgorithmSupport: multiAlgorithm.decoded,
      industryCode: industry.decoded,
      reserved1: reserved1.decoded,
      interconnectionEnabled: enabled.decoded,
      applicationVersion: appVersion.decoded,
      interconnectionId: interopId.decoded,
      applicationSerialNumber: serial.decoded,
      applicationStartDate: startDate.decoded,
      applicationExpiryDate: expiryDate.decoded,
      reserved2: reserved2.decoded,
      fields: fields,
      rawHex: CityUnionCodec.hexSpaced(data),
    );
  }

  /// 调试输出：解析结果格式化 JSON（含字段明细、异常与原始值）。
  static String toPrettyJson(CjT331PublicInfo info) =>
      const JsonEncoder.withIndent('  ').convert(info.toJson());

  /// 校验字节值范围（0~255），防止调用方传入越界整数。
  static List<int> _validate(List<int> input) {
    for (final b in input) {
      if (b < 0 || b > 255) {
        throw FormatException('发现非法字节值：$b');
      }
    }
    return List<int>.unmodifiable(input);
  }

  /// 卡号类字段：BCD 优先解码为纯数字；非 BCD 时按原始字节大写 HEX
  /// 展示（如上海 CU 单标卡），原始字节始终保留在 rawHex。
  static CjField _cardNumberField(
    List<int> data,
    int offset,
    int length,
    String key,
    String name,
  ) {
    final segment = data.sublist(offset, offset + length);
    final result = CityUnionCodec.decodeCardNumber(segment);
    return CjField(
      key: key,
      name: name,
      offset: offset,
      length: length,
      format: CjFieldFormat.auto,
      rawHex: CityUnionCodec.hexSpaced(segment),
      decoded: result.displayValue,
      note: result.note,
      error: result.error,
    );
  }
}
