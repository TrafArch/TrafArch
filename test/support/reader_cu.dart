/// 构造表 5 示例文件（默认全字段合法；按需覆盖单个字段）。
List<int> cuPublicFile({
  List<int> issuer = const [0x01, 0x23],
  int enabled = 0x01,
  List<int> interop = const [0x0A, 0x01],
  List<int> serial = const [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88],
  List<int> start = const [0x20, 0x24, 0x01, 0x01],
  List<int> expiry = const [0x20, 0x30, 0x12, 0x31],
}) => [
  ...issuer, // 01-02 发卡方代码（BCD）
  0x0A, 0x01, // 03-04 城市代码（HEX）
  0x01, // 05 多算法支持
  0x26, // 06 行业代码
  0x00, 0x00, // 07-08 预留
  enabled, // 09 互联互通启用标识
  0x02, // 10 应用版本
  ...interop, // 11-12 互联互通标识
  ...serial, // 13-20 用户卡应用序列号
  ...start, // 21-24 应用启动日期
  ...expiry, // 25-28 应用有效日期
  0x00, 0x00, // 29-30 预留
];

/// 表 7 消费、表 9 充值的字段位置一致，分别注入不同交易类型和时刻。
/// 两者均返回全新的 23 字节样本，可单独修改边界字段。
List<int> cuRecord({
  bool recharge = false,
  int? type,
  List<int>? date,
  List<int>? time,
  List<int> amount = const [0x00, 0x00, 0x03, 0xE8],
  List<int> terminal = const [0x12, 0x34, 0x56, 0x78, 0x90, 0x12],
}) => [
  0x00, 0x01, // 01-02 电子钱包消费 / 充值交易序号（HEX）
  0x00, 0x00, 0x00, // 03-05 预留
  ...amount, // 06-09 交易金额（HEX 大端）
  type ?? (recharge ? 0x02 : 0x06), // 10 交易类型（06 消费 / 09 复合消费 / 02 充值）
  ...terminal, // 11-16 交易终端编号（BCD）
  ...(date ??
      (recharge
          ? const [0x20, 0x26, 0x01, 0x01]
          : const [0x20, 0x24, 0x05, 0x01])), // 17-20 交易日期（BCD）
  ...(time ??
      (recharge
          ? const [0x12, 0x30, 0x45]
          : const [0x08, 0x30, 0x00])), // 21-23 交易时间（BCD）
];
