import '../../bytes.dart';
import 'city_union_codec.dart';
import 'city_union_models.dart';

/// 校验字节值范围（0~255），防止调用方传入越界整数。
List<int> validatedWalletBytes(List<int> input) {
  for (var i = 0; i < input.length; i++) {
    if (input[i] < 0 || input[i] > 255) {
      throw FormatException('第${i + 1}字节超出有效范围：${input[i]}（应为 0-255）');
    }
  }
  return List<int>.unmodifiable(input);
}

/// CJ/T 331 表 7 至表 9 共用一个 23 字节布局。交易角色决定字段说明，
/// 原始 SFI 可与标准表号不同，必须单独保留。每次只解析一条完整记录。
const walletRecordLength = 0x17;

T parseWalletRecord<T extends CityUnionWalletTransaction>(
  List<int> input, {
  required int sfi,
  required int? sourceSfi,
  required int? recordNumber,
  CuWalletProfile profile = CuWalletProfile.standard,
  required T Function({
    required int sourceSfi,
    required int? recordNumber,
    required int sequence,
    required String sequenceHex,
    required String reservedHex,
    required int amountRaw,
    required String amountHex,
    required int transactionType,
    required String? terminalNumber,
    required String? transactionDate,
    required String? transactionTime,
    required List<CjField> fields,
    required String rawHex,
  })
  create,
}) {
  final recharge = sfi == CityUnionFileIds.walletRecharge;
  if (input.length != walletRecordLength) {
    final name = recharge ? '充值' : '本地消费';
    throw FormatException(
      '$name交易记录长度错误：期望单条记录 $walletRecordLength 字节，'
      '实际 ${input.length} 字节。'
      'SFI ${CityUnionCodec.sfiLabel(sfi)} 为循环记录文件，'
      '单条记录长度 0x17（$walletRecordLength 字节）而非文件长度；'
      '请先确认读取接口返回的是单条记录还是整个文件，'
      '由读取层按记录边界逐条传入，'
      '不要把整文件当作连续交易数组切分。',
    );
  }
  final data = validatedWalletBytes(input);
  final sequence = readBigEndian(data, 0, 2);
  final amountRaw = readBigEndian(data, 5, 4);
  final transactionType = data[9];
  final typeName = recharge
      ? CjT331WalletRecharge.transactionTypeLabel(
          transactionType,
          profile: profile,
        )
      : CjT331WalletLocalConsumption.transactionTypeLabel(transactionType);
  final terminal = bcdField(data, 10, 6, 'terminalNumber', '交易终端编号');
  final date = bcdDateField(data, 16, 'transactionDate', '交易日期');
  final time = bcdTimeField(data, 20, 'transactionTime', '交易时间');
  final sequenceField = hexField(
    data,
    0,
    2,
    'sequence',
    recharge ? '电子钱包充值交易序号' : '电子钱包消费交易序号',
    note: '十进制值 $sequence',
  );
  final reserved = hexField(data, 2, 3, 'reserved', '预留');
  final amount = hexField(
    data,
    5,
    4,
    'amount',
    '交易金额',
    note: '十进制值 $amountRaw（金额单位表 ${recharge ? 9 : 7} 未定义，不换算）',
  );
  return create(
    recordNumber: recordNumber,
    sourceSfi: sourceSfi ?? sfi,
    sequence: sequence,
    sequenceHex: sequenceField.decoded!,
    reservedHex: reserved.decoded!,
    amountRaw: amountRaw,
    amountHex: amount.decoded!,
    transactionType: transactionType,
    terminalNumber: terminal.decoded,
    transactionDate: date.decoded,
    transactionTime: time.decoded,
    fields: [
      sequenceField,
      reserved,
      amount,
      hexField(data, 9, 1, 'transactionType', '交易类型', note: typeName),
      terminal,
      date,
      time,
    ],
    rawHex: CityUnionCodec.hexSpaced(data),
  );
}

/// HEX 字段：原始字节转连续大写 HEX，可选附加可读说明。
CjField hexField(
  List<int> data,
  int offset,
  int length,
  String key,
  String name, {
  String? note,
}) {
  final segment = data.sublist(offset, offset + length);
  return CjField(
    key: key,
    name: name,
    offset: offset,
    length: length,
    format: CjFieldFormat.hex,
    rawHex: CityUnionCodec.hexSpaced(segment),
    decoded: CityUnionCodec.hex(segment),
    note: note,
  );
}

/// BCD 字段：数字字符串解码（保留前导零），非法半字节标记异常。
CjField bcdField(
  List<int> data,
  int offset,
  int length,
  String key,
  String name,
) {
  return _bcd(data, offset, length, key, name, _BcdType.digits);
}

/// 日期字段（4 字节 BCD YYYYMMDD）：
/// - BCD 非法：decoded 为 null，标记 "BCD 编码非法"；
/// - 日期非法（如 13 月 / 非闰年 2-29）：decoded 保留 BCD 数字串，
///   标记 "日期非法"（不猜测修正，原始字节保留在 rawHex）。
CjField bcdDateField(List<int> data, int offset, String key, String name) {
  return _bcd(data, offset, 4, key, name, _BcdType.date);
}

/// 时间字段（3 字节 BCD HHMMSS）：
/// - BCD 非法：decoded 为 null，标记 "BCD 编码非法"；
/// - 时刻非法（时 > 23 / 分秒 > 59）：decoded 保留 BCD 数字串，
///   标记 "时间非法"（不猜测修正，原始字节保留在 rawHex）。
CjField bcdTimeField(List<int> data, int offset, String key, String name) {
  return _bcd(data, offset, 3, key, name, _BcdType.time);
}

enum _BcdType { digits, date, time }

CjField _bcd(
  List<int> data,
  int offset,
  int length,
  String key,
  String name,
  _BcdType type,
) {
  final segment = data.sublist(offset, offset + length);
  final digits = CityUnionCodec.bcdString(segment);
  final (value, error) = digits == null
      ? (null, 'BCD 编码非法')
      : switch (type) {
          _BcdType.date =>
            CityUnionCodec.isValidDateDigits(digits)
                ? (CityUnionCodec.formatDateDigits(digits), null)
                : (digits, '日期非法'),
          _BcdType.time =>
            CityUnionCodec.isValidTimeDigits(digits)
                ? (CityUnionCodec.formatTimeDigits(digits), null)
                : (digits, '时间非法'),
          _BcdType.digits => (digits, null),
        };
  return CjField(
    key: key,
    name: name,
    offset: offset,
    length: length,
    format: CjFieldFormat.bcd,
    rawHex: CityUnionCodec.hexSpaced(segment),
    decoded: value,
    error: error,
  );
}
