/// JT/T 1179 表 18 证书样例（117 字节）：发卡机构 cn8 '01283910' ·
/// 失效 2030-12 · 序列号 010203 · SM2 公钥与签名字节占位（不解析）。
List<int> _sampleCertificate() => [
  0x24, // 记录头
  0x01, 0x01, 0x00, 0x00, // 服务标识（交通电子现金）
  0x01, // 中心 CA 公钥索引
  0x12, // 证书格式
  0x01, 0x28, 0x39, 0x10, // 发卡机构标识 BCD '01283910'
  0x12, 0x30, // 失效日期 MMYY：2030-12
  0x01, 0x02, 0x03, // 证书序列号
  0x04, // 公钥签名算法（SM2）
  0x04, // 公钥加密算法（保留）
  0x00, // 公钥参数标识
  0x21, // 公钥长度（33 字节）
  0x02, ...List.filled(32, 0x22), // 发卡机构公钥
  ...List.filled(64, 0x33), // 数字签名
];

/// JT/T 1179 表 2 二维码样例（335 字节）：
/// 支付账户号 Cn '6225880123456789'（右补 FF）· 用户账户号 ASCII
/// '1380013800' · 单次消费上限 2000 分 · 生成时间 1700000000 · 有效 300 秒。
List<int> sampleQr({DateTime? generated, int validitySeconds = 300}) {
  final epoch = generated == null
      ? 1700000000
      : generated.millisecondsSinceEpoch ~/ 1000;
  final body = <int>[
    ..._sampleCertificate(), // 3. 发卡机构公钥证书
    0x62, 0x25, 0x88, 0x01, 0x23, 0x45, 0x67, 0x89, // 4. 支付账户号
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    ...'1380013800'.codeUnits, // 5. 用户账户号（ASCII）
    ...'SHML'.codeUnits, // 6. 发卡机构代码
    ...'UNIO'.codeUnits, // 7. 发码平台代码
    0x01, // 8. 用户账户类型
    0x00, 0x07, 0xD0, // 9. 单次消费金额上限 2000 分
    0x02, ...List.filled(32, 0x11), // 10. 支付账户用户公钥
    0x77, 0x35, 0x94, 0x00, // 11. 授权过期时间 2000000000
    (validitySeconds >> 8) & 0xFF, validitySeconds & 0xFF, // 12. 二维码有效时间 300 秒
    0x03, // 13. 发卡机构自定义域长度
    0xAA, 0xBB, 0xCC, // 14. 发卡机构自定义域
    0x15, ...List.filled(64, 0x44), // 15. 发卡机构授权签名
    for (final shift in [24, 16, 8, 0])
      (epoch >> shift) & 0xff, // 16. 生成时间 1700000000
    0x15, ...List.filled(64, 0x55), // 17. 支付账户用户私钥签名
  ];
  return [0x80, (body.length >> 8) & 0xFF, body.length & 0xFF, ...body];
}
