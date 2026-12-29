import 'dart:typed_data';

import '../../bytes.dart';

/// JT/T 1179—2018 表18：发卡机构公钥证书。
///
/// 只负责解析和基本格式检查，不代表证书已通过 CA 验证；
/// 第 13 项数字签名不做解析，原始字节保留在 [raw] 中。
class JtT1179IssuerCertificate {
  final Uint8List raw;

  final int recordHeader;
  final Uint8List serviceId;
  final int caPublicKeyIndex;
  final int certificateFormat;
  final Uint8List issuerIdBytes;
  final int expiryMonth;
  final int expiryYear;
  final Uint8List serialNumberBytes;
  final int signatureAlgorithm;
  final int encryptionAlgorithm;
  final int publicKeyParameter;
  final int publicKeyLength;
  final Uint8List issuerPublicKey;

  const JtT1179IssuerCertificate({
    required this.raw,
    required this.recordHeader,
    required this.serviceId,
    required this.caPublicKeyIndex,
    required this.certificateFormat,
    required this.issuerIdBytes,
    required this.expiryMonth,
    required this.expiryYear,
    required this.serialNumberBytes,
    required this.signatureAlgorithm,
    required this.encryptionAlgorithm,
    required this.publicKeyParameter,
    required this.publicKeyLength,
    required this.issuerPublicKey,
  });

  /// 服务标识：交通电子现金应用为 01 01 00 00。
  bool get isTransportEcashService =>
      bytesEqual(serviceId, const [0x01, 0x01, 0x00, 0x00]);

  /// 证书在该 MMYY 月份最后一天结束后失效。
  DateTime get expiryDateUtc => DateTime.utc(
    expiryYear,
    expiryMonth + 1,
    1,
  ).subtract(const Duration(days: 1));

  bool isExpired() {
    final current = DateTime.now().toUtc();
    final expiryEnd = DateTime.utc(expiryYear, expiryMonth + 1, 1);
    return !current.isBefore(expiryEnd);
  }

  /// cn8 为 8 位数字编码；这里按压缩 BCD 展示。
  /// 若原始值包含非十进制半字节，会抛出格式异常。
  String get issuerId {
    if (issuerIdBytes.isEmpty) return '';
    return bcdDigits(issuerIdBytes) ??
        (throw const FormatException('发卡机构标识不符合 BCD 数字编码'));
  }

  String? get issuerIdOrNull {
    try {
      return issuerId;
    } on FormatException {
      return null;
    }
  }

  String get serviceIdHex => compactHex(serviceId);
  String get serialNumberHex => compactHex(serialNumberBytes);
  String get issuerPublicKeyHex => compactHex(issuerPublicKey);

  Map<String, dynamic> toJson() => {
    'recordHeader': '0x${formatHexByte(recordHeader)}',
    'serviceIdHex': serviceIdHex,
    'isTransportEcashService': isTransportEcashService,
    'caPublicKeyIndex': caPublicKeyIndex,
    'certificateFormat': '0x${formatHexByte(certificateFormat)}',
    'issuerId': issuerIdOrNull,
    'issuerIdHex': compactHex(issuerIdBytes),
    'expiryMonth': expiryMonth,
    'expiryYear': expiryYear,
    'expiryDateUtc': expiryDateUtc.toIso8601String(),
    'isExpired': isExpired(),
    'serialNumberHex': serialNumberHex,
    'signatureAlgorithm': '0x${formatHexByte(signatureAlgorithm)}',
    'encryptionAlgorithm': '0x${formatHexByte(encryptionAlgorithm)}',
    'publicKeyParameter': '0x${formatHexByte(publicKeyParameter)}',
    'publicKeyLength': publicKeyLength,
    'issuerPublicKeyHex': issuerPublicKeyHex,
  };
}

class JtT1179CertificateParser {
  static const int certificateLength = 117;

  static JtT1179IssuerCertificate parse(List<int> input) {
    if (input.length != certificateLength) {
      throw FormatException('证书长度错误：预期 117 字节，实际 ${input.length} 字节');
    }

    if (input.any((b) => b < 0 || b > 255)) {
      throw const FormatException('证书包含无效字节');
    }

    final data = Uint8List.fromList(input);
    // 表 18 固定布局，先校验第 6 项 MMYY，再按原顺序验证固定标识。
    final month = _decodeBcdByte(data[11]);
    final shortYear = _decodeBcdByte(data[12]);
    if (month < 1 || month > 12) {
      throw FormatException('证书失效月份无效：$month');
    }

    const keyStart = 20;
    const keyLength = 0x21;
    const signatureStart = keyStart + keyLength;
    // 13. 数字签名（64 字节）：仅校验范围，字节留存在 raw 中。
    const end = signatureStart + 64;
    if (end != data.length) {
      throw FormatException('证书字段长度计算异常：$end/${data.length}');
    }
    final recordHeader = data[0];
    final certificateFormat = data[6];
    final publicKeyParameter = data[18];
    final publicKeyLength = data[19];
    if (recordHeader != 0x24) {
      throw FormatException(
        '记录头错误：应为 0x24，实际为 0x${formatHexByte(recordHeader)}',
      );
    }

    if (certificateFormat != 0x12) {
      throw FormatException(
        '证书格式错误：应为 0x12，实际为 0x${formatHexByte(certificateFormat)}',
      );
    }

    if (publicKeyLength != keyLength) {
      throw FormatException(
        '公钥长度标识错误：应为 0x21，实际为 0x${formatHexByte(publicKeyLength)}',
      );
    }

    if (publicKeyParameter != 0x00) {
      throw FormatException('未知公钥参数标识：0x${formatHexByte(publicKeyParameter)}');
    }

    return JtT1179IssuerCertificate(
      raw: data,
      recordHeader: recordHeader, // 1. 记录头
      serviceId: data.sublist(1, 5), // 2. 服务标识
      caPublicKeyIndex: data[5], // 3. 中心 CA 公钥索引
      certificateFormat: certificateFormat, // 4. 证书格式
      issuerIdBytes: data.sublist(7, 11), // 5. 发卡机构标识（cn8）
      expiryMonth: month,
      expiryYear: 2000 + shortYear, // 6. 两位年份按项目的 2000–2099 约定解释。
      serialNumberBytes: data.sublist(13, 16), // 7. 证书序列号
      signatureAlgorithm: data[16], // 8. 公钥签名算法标识
      encryptionAlgorithm: data[17], // 9. 公钥加密算法标识（保留项）
      publicKeyParameter: publicKeyParameter, // 10. 公钥参数标识
      publicKeyLength: publicKeyLength, // 11. 公钥长度
      issuerPublicKey: data.sublist(keyStart, signatureStart), // 12. 发卡机构公钥
    );
  }

  static int _decodeBcdByte(int value) {
    if ((value >> 4) > 9 || (value & 0x0F) > 9) {
      throw FormatException('无效 BCD 日期字节：0x${formatHexByte(value)}');
    }

    return bcdByteValue(value);
  }
}
