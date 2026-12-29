library;

import 'dart:typed_data';

import '../../bytes.dart';
import '../../transport/transport_failure.dart';
import '../tunion/tunion_apdu.dart';

const suzhouCitizenCardName = '苏州市民卡';

/// Earlier captures used the local application name as the product name.
String? currentLocalCardLabel(Object? label) => switch (label) {
  '苏薪卡' || '苏州·苏薪卡' || '地方交通卡 · 苏州·苏薪卡' => suzhouCitizenCardName,
  final String name => name,
  _ => null,
};

/// Keep raw local identifiers intact. Callers decide whether their source
/// permits surrounding whitespace before checking a numeric TU prefix.
String? tuIdentityDigits(String? value) {
  if (value == null || !RegExp(r'^[0-9]+$').hasMatch(value)) return null;
  return value.replaceFirst(RegExp(r'^0+'), '');
}

/// 单次 APDU 请求/响应记录（含行程记录字段）
class ApduRecord {
  ApduRecord();

  ApduRecord.frame(
    this.commandHex,
    this.response,
    this.label, {
    this.directory,
  });

  /// The 23-byte purse layouts share only these physical fields. Their
  /// amounts, clocks and evidence copies belong to the individual reader.
  ApduRecord.purse(
    List<int> body,
    this.recordNumber, {
    this.fileSelector = 0xC4,
  }) : assert(body.length == 23),
       posType = body[9],
       terminalHex = compactMaskedHex(body.sublist(10, 16));

  String? commandHex;

  /// Selected application or DF that owns this APDU or transaction.
  String? directory;
  List<int>? response;
  String? label;
  int type = 0; // 2 = 城市卡通用流水
  int balanceDelta = 0;

  /// Signed number of rides on a count-based record (CIKA or TFT DF 1002).
  int? tripDelta;
  int? observedBalanceAfter;
  int get balanceAfter => observedBalanceAfter ?? 0;
  set balanceAfter(int value) => observedBalanceAfter = value;
  DateTime timestamp = DateTime.fromMillisecondsSinceEpoch(0);

  /// Zero is the existing unknown-time marker. Keep the original snapshot
  /// intact if a stored timestamp cannot be represented by DateTime.
  static DateTime restoreTimestamp(int millis, {required bool isUtc}) {
    const limit = 8640000000000000;
    return DateTime.fromMillisecondsSinceEpoch(
      millis >= -limit && millis <= limit ? millis : 0,
      isUtc: isUtc,
    );
  }

  bool isMetro = false;
  bool isBus = false;
  bool isFerry = false;
  bool isOtherA = false;
  bool isOtherB = false;
  int cityCode = 0;
  bool hasError = false;
  Uint8List? rawBody;

  int recordNumber = 0;
  int fileSelector = 0;
  int statusCode = 0;
  int posType = 0;
  String? terminalHex;

  /// Offline terminal identification captured after the NFC session.
  int? terminalCarrier;
  String? terminalStation;
  List<int>? identity;
  bool isTransfer = false;
}

/// 一张被读取卡的汇总
class CardInfo {
  String cardNumber = '';

  /// Printed/display number when it differs from the stable raw card number.
  String? displayCardNumber;
  String issuerCode = '';
  String issuerCode2 = '';
  String? currencyCode;
  int cityCode = 0;
  int terminalCode = 0;
  int? _observedBalance;

  /// Legacy calculations retain their zero default; partial results use the
  /// nullable observation so an unread wallet is not presented as zero.
  int get balance => _observedBalance ?? 0;
  set balance(int value) => _observedBalance = value;
  int? get observedBalance => _observedBalance;
  int previousBalance = 0;
  int deposit = 0;
  int bonus = 0;
  int extraBalance = 0;
  int? _remainingTrips;
  int get remainingTrips => _remainingTrips ?? 0;
  set remainingTrips(int value) => _remainingTrips = value;
  int? get observedRemainingTrips => _remainingTrips;
  int validFromDays = 0;
  int cardTypeCode = 0;
  int subtypeCode = 0;
  DateTime? issueDate;
  DateTime? expiryDate;
  DateTime? startDate;
  int timezoneOffsetMinutes = 0;
  List<int>? rawInfo;

  bool isSuzhou = false;
  bool isTU = false;
  bool isCU = false;
  bool isBeijing = false;
  bool isBmac = false;
  bool isWHCTC = false;
  bool isTFT = false;
  bool isMacauPass = false;
  bool isSZT = false;
  bool isYCT = false;
  bool isLNT = false;
  bool isSuxin = false;
  bool isCika = false;
  bool isCikaMode = false;
  bool specialLocal = false;
  int lastSeenRecordIndex = -1;

  /// 独立汇总副本；未观察到的余额保持 null，原始字节也独立复制。
  CardInfo copy() => CardInfo()
    ..cardNumber = cardNumber
    ..displayCardNumber = displayCardNumber
    ..issuerCode = issuerCode
    ..issuerCode2 = issuerCode2
    ..currencyCode = currencyCode
    ..cityCode = cityCode
    ..terminalCode = terminalCode
    .._observedBalance = _observedBalance
    ..previousBalance = previousBalance
    ..deposit = deposit
    ..bonus = bonus
    ..extraBalance = extraBalance
    .._remainingTrips = _remainingTrips
    ..validFromDays = validFromDays
    ..cardTypeCode = cardTypeCode
    ..subtypeCode = subtypeCode
    ..issueDate = issueDate
    ..expiryDate = expiryDate
    ..startDate = startDate
    ..timezoneOffsetMinutes = timezoneOffsetMinutes
    ..rawInfo = rawInfo == null ? null : List<int>.of(rawInfo!)
    ..isSuzhou = isSuzhou
    ..isTU = isTU
    ..isCU = isCU
    ..isBeijing = isBeijing
    ..isBmac = isBmac
    ..isWHCTC = isWHCTC
    ..isTFT = isTFT
    ..isMacauPass = isMacauPass
    ..isSZT = isSZT
    ..isYCT = isYCT
    ..isLNT = isLNT
    ..isSuxin = isSuxin
    ..isCika = isCika
    ..isCikaMode = isCikaMode
    ..specialLocal = specialLocal
    ..lastSeenRecordIndex = lastSeenRecordIndex;

  /// 是否属于地方卡（非通用 TU/CU）识别出的卡种 —— 供上层判定是否认领。
  bool get isLocalCard =>
      isBmac ||
      isBeijing ||
      isWHCTC ||
      isYCT ||
      isSZT ||
      isSuzhou ||
      isTFT ||
      isMacauPass;

  /// 卡种可读名（用于展示层回退标题）。
  String get cardKindLabel {
    if (isBmac) return '北京市政交通一卡通（BMAC）';
    if (isBeijing) return '北京互通卡';
    if (isWHCTC) return '武汉通';
    if (isLNT) return '岭南通';
    if (isYCT) return '羊城通';
    if (isSZT) return '深圳通';
    if (isSuzhou) return isCika ? '苏州·计次卡' : suzhouCitizenCardName;
    if (isTFT) return '天府通';
    if (isMacauPass) return '澳门通';
    if (isTU && isCU) return '交通联合 + 城市一卡通（双应用）';
    if (isTU) return '交通联合';
    if (isCU) return '城市一卡通';
    return '地方交通卡';
  }
}

/// READ RECORD 的文件选择子（P2）；SFI = p2 >> 3。
enum TripFile {
  metro(196), // 0xC4 地铁
  bus(76), // 0x4C 公交
  ferry(52), // 0x34 轮渡
  suxinTx(132), // 0x84 苏州通行流水
  other(212); // 0xD4 其它交易流水

  const TripFile(this.p2);
  final int p2;
  int get sfi => p2 >> 3;

  List<int> readCommand(int number) =>
      TUnionApdu.readRecord(sfi, number, mode: p2 & 7, le: 23);
  String recordLabel(int number) => '0x${formatHexByte(sfi)} #$number';
}

/// 一张卡除基本信息外的“扩展槽位”。
class CardExtras {
  List<int>? dateRaw;
  int? amount;
  final Map<String, Object?> slots = {};
}

/// 一次读卡产出的完整结果：卡信息 + 记录（含行程）+ 扩展槽位。
class ReadResult {
  ReadResult({
    required this.info,
    required this.records,
    required this.extras,
    this.readError,
    this.transportFailure,
  });
  final CardInfo info;
  final List<ApduRecord> records;
  final CardExtras extras;

  /// Failure evidence is independent of the successfully observed card data.
  final Object? readError;
  final TransportFailure? transportFailure;

  /// 已解析出的乘车流水（type==2 的记录）
  List<ApduRecord> get trips =>
      records.where((r) => r.type == 2).toList(growable: false);
}
