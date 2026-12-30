import 'city_union_models.dart';
import 'cj_t331_fields.dart' as cj;
import 'cj_t331_public_info_parser.dart';
import 'cj_t331_wallet_local_consumption_parser.dart';
import 'cj_t331_wallet_recharge_parser.dart';

/// City Union（CJ/T 331-2016）文件解析统一入口。
///
/// 职责边界：NFC 读取层只提供（SFI, 原始字节），本层按文件类型分发到
/// 具体解析器，页面按统一的 [CityUnionFileView] 展示原始值、解码值与
/// 异常信息；后续扩展发行基本信息、城市轨道交通应用信息等文件时，
/// 在 [CityUnionFileIds] 登记 SFI 并在本类 switch 中挂接解析器，
/// 无需重写基础结构。
class CityUnionFileParser {
  CityUnionFileParser._();

  /// The same CU file can contain both credits and debits. Determine the
  /// role from the observed 23-byte wallet layout and its transaction type.
  static CityUnionTransactionKind? walletRecordKind(
    int sfi,
    List<int> data, {
    CuWalletProfile profile = CuWalletProfile.standard,
  }) {
    if (data.length != CjT331WalletRechargeParser.recordLength) return null;
    if (profile == CuWalletProfile.chongqingLegacy) {
      // L0.d.e: 0x10 is the CU foreign log. The transaction type, not
      // just the file number, determines the direction of the amount.
      if (!profile.recordFiles.contains(sfi)) return null;
      if (profile.isCredit(data[9])) return CityUnionTransactionKind.recharge;
      if (data[9] != 0x06 && data[9] != 0x09) return null;
      return sfi == 0x10
          ? CityUnionTransactionKind.foreignConsumption
          : CityUnionTransactionKind.consumption;
    }
    return switch ((sfi, data[9])) {
      (0x18 || 0x10 || 0x1A || 0x06, 0x02) => CityUnionTransactionKind.recharge,
      (0x18, 0x06 || 0x09) => CityUnionTransactionKind.consumption,
      (0x06 || 0x1A || 0x19, 0x06 || 0x09) =>
        CityUnionTransactionKind.foreignConsumption,
      _ => null,
    };
  }

  static bool hasVerifiableWalletFields(
    CityUnionWalletTransaction record, {
    CuWalletProfile profile = CuWalletProfile.standard,
  }) {
    final invalidClock = record.fields.any(
      (field) =>
          field.hasError &&
          (field.key == 'transactionDate' || field.key == 'transactionTime'),
    );
    final magnitude = profile == CuWalletProfile.chongqingLegacy
        ? record.amountRaw & 0xFFFFFF
        : record.amountRaw;
    final empty =
        magnitude == 0 &&
        (record.kind == CityUnionTransactionKind.recharge ||
            (record.sequence == 0 && record.terminalNumber == '000000000000'));
    return !invalidClock &&
        !empty &&
        record.interpretedAmountFen?.abs() == magnitude;
  }

  /// The reader identifies a wallet role from SFI, length and transaction type.
  /// For example, 0x1A can contain recharge or foreign consumption records.
  /// Keep [parse] available for the standalone CJ/T standard table layouts.
  static CityUnionWalletTransaction parseWalletRecord(
    int sfi,
    List<int> data, {
    required CityUnionTransactionKind kind,
    required int recordNumber,
    CuWalletProfile profile = CuWalletProfile.standard,
  }) {
    // 异地消费沿用表 7 的字段说明，保留实读 SFI 和独立交易角色。
    return cj.parseWalletRecord(
      data,
      sfi: kind == CityUnionTransactionKind.recharge
          ? CityUnionFileIds.walletRecharge
          : CityUnionFileIds.walletLocalConsumption,
      sourceSfi: sfi,
      recordNumber: recordNumber,
      profile: profile,
      create: switch (kind) {
        CityUnionTransactionKind.recharge
            when profile == CuWalletProfile.chongqingLegacy =>
          CjT331WalletRecharge.chongqingLegacy,
        CityUnionTransactionKind.recharge => CjT331WalletRecharge.new,
        CityUnionTransactionKind.consumption =>
          CjT331WalletLocalConsumption.new,
        CityUnionTransactionKind.foreignConsumption =>
          CjT331WalletOfflineTransaction.new,
      },
    );
  }

  /// 按 SFI 分发解析。
  ///
  /// 已接入的 SFI 返回对应解析结果；未接入的 SFI 返回
  /// [CityUnionRawFileView] 原始占位（仅保留原始字节，不猜测字段布局）。
  /// SFI 0x18（电子钱包本地消费交易明细记录文件）与 0x1A（电子钱包充值
  /// 交易明细记录文件）均为循环记录文件，[data] 必须是单条完整 23 字节
  /// 记录；记录选取（最新记录 / 循环覆盖顺序）由读取层确认后逐条传入，
  /// 不按 23 字节对整文件切片。
  static CityUnionFileView parse(int sfi, List<int> data) => switch (sfi) {
    CityUnionFileIds.walletLocalConsumption =>
      CjT331WalletLocalConsumptionParser.parseRecord(data),
    CityUnionFileIds.walletRecharge => CjT331WalletRechargeParser.parseRecord(
      data,
    ),
    CityUnionFileIds.publicBasicInfo => CjT331PublicInfoParser.parse(data),
    _ => CityUnionRawFileView(sfi: sfi, raw: data),
  };
}
