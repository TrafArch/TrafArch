import 'dart:typed_data';

import '../felica/cards/felica_card_profiles.dart';
import '../felica/protocol/felica_command.dart';
import '../felica/protocol/felica_protocol.dart';
import 'octopus_balance.dart';

/// The 8008 public purse uses service 0117, block 0. Amounts are unsigned
/// big-endian HKD tenths and include the reserve. No printed number is needed.
abstract final class OctopusBalanceReader {
  static const serviceCode = 0x0117;
  static const blockListElement = 0x8000;
  static const blockSize = FelicaCommand.blockSize;

  static Future<FelicaPollingResult> poll(FelicaProtocol protocol) async {
    final polling = await protocol.polling(
      systemCode: FelicaKnownSystemCodes.octopus,
      requestCode: 1,
    );
    final data = polling.requestData;
    if (data.length != 2 || data[0] != 0x80 || data[1] != 0x08) {
      throw const FelicaProtocolException(
        'Polling',
        '应答未确认八达通系统 8008',
        reason: FelicaFailureReason.mismatchedRequest,
      );
    }
    if (!isValidIdm(polling.idmHex)) {
      throw const FelicaProtocolException(
        'Polling',
        '八达通返回的 IDm 无效',
        reason: FelicaFailureReason.mismatchedRequest,
      );
    }
    return polling;
  }

  /// Physical product observations on system 8008 from PTDex:
  /// https://github.com/ry4000/ptdex#felicity-cards-felica
  /// 0101 + 043B China T-Union, 0101 + 0144 Mini, 0101 + 0332 On-Loan.
  /// IC code denotes the silicon, so these are product profile matches.
  /// An undated On-Loan match uses the current class limit by user preference.
  static OctopusPhysicalProfile physicalProfile(List<int> idm, List<int> pmm) {
    if (idm.length != 8 ||
        pmm.length != 8 ||
        (idm.first & 0x0f) != 1 ||
        idm[1] != 1) {
      return OctopusPhysicalProfile.unknown;
    }
    return switch ((pmm[0] << 8) | pmm[1]) {
      0x043b => OctopusPhysicalProfile.chinaTUnion,
      0x0144 => OctopusPhysicalProfile.mini,
      0x0332 => OctopusPhysicalProfile.onLoan,
      _ => OctopusPhysicalProfile.unknown,
    };
  }

  static bool isValidIdm(String idm) =>
      RegExp(r'^[0-9A-F]{16}$').hasMatch(idm) && idm != '0000000000000000';

  static Future<FelicaBlockReadResult> readBlock(
    FelicaProtocol protocol,
    List<int> idm,
  ) => protocol.readWithoutEncryption(
    idm: idm,
    serviceCodes: const [serviceCode],
    blockListElements: const [blockListElement],
  );

  // Only the entire 0117 block can be a fill pattern. A zero amount with
  // other observations (e.g. the counter) is still a valid reading.
  static bool isBlankBalanceBlock(List<int> block) =>
      block.length == blockSize &&
      (block.every((b) => b == 0) || block.every((b) => b == 0xFF));

  static OctopusPurseValue decodeBalanceBlock(
    List<int> block, {
    OctopusIssueType issueType = OctopusIssueType.unknown,
  }) {
    if (block.length != blockSize) {
      throw const FelicaProtocolException(
        '八达通港币余额',
        '八达通余额块长度无效。',
        reason: FelicaFailureReason.malformed,
      );
    }
    if (isBlankBalanceBlock(block)) {
      throw const FelicaProtocolException(
        '八达通港币余额',
        '余额块全为 00 或 FF，无法确认余额。',
        reason: FelicaFailureReason.malformed,
      );
    }
    final data = ByteData.sublistView(Uint8List.fromList(block));
    return OctopusPurseValue(
      data.getUint32(0, Endian.big),
      issueType: issueType,
    );
  }
}
