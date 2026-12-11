library;

import '../detection/octopus_detector.dart';
import '../../octopus/octopus_balance.dart';
import '../../octopus/octopus_balance_reader.dart';
import '../felica_failure_mapping.dart';
import '../felica_hex.dart';
import '../protocol/felica_protocol.dart';
import '../models/cross_border_payment.dart';
import '../models/felica_card_type.dart';
import '../models/felica_models.dart';
import 'felica_card_adapter.dart';
import 'felica_card_profiles.dart';
import 'felica_wallet_factory.dart';

/// 证据采集器：把协议层已验证的特征交给 [OctopusDetector]。
typedef OctopusEvidenceBuilder = OctopusDetectionEvidence Function(
  FelicaCardContext context,
);

/// 默认仅识别八达通族，由逐应用探测独立验证交通联合。
OctopusDetectionEvidence _noVerifiedProductEvidence(
  FelicaCardContext context,
) => const OctopusDetectionEvidence.unverified();

/// 读取当前 8008 系统的港币钱包；其他钱包需独立验证。
class OctopusAdapter implements FelicaCardAdapter {
  const OctopusAdapter({
    this.detector = const OctopusDetector(),
    this.evidenceBuilder = _noVerifiedProductEvidence,
  });

  final OctopusDetector detector;
  final OctopusEvidenceBuilder evidenceBuilder;

  @override
  String get cardType => FelicaCardProfiles.octopus.cardType;

  @override
  Future<bool> matches(FelicaCardContext context) async =>
      context.systemCodes.contains(FelicaKnownSystemCodes.octopus);

  @override
  Future<FelicaScanResult> read(FelicaCardContext context) async {
    final product = detector.detect(evidenceBuilder(context));
    final profile = product ?? FelicaCardProfiles.octopus;

    final physicalProfile = OctopusBalanceReader.physicalProfile(
      context.idmBytes,
      context.pmm,
    );
    final wallets = markWalletsUnsupported(
      createWalletPlaceholders(profile),
      product == null
          ? '$_serviceUnavailable；产品类型未确认，不预设第二钱包'
          : _serviceUnavailable,
    );
    final statuses = <FelicaReadStatus>[];
    final blocks = <FelicaRawBlock>[];

    const stage = '八达通港币余额';
    OctopusPurseValue? purse;
    List<int>? block;
    FelicaReadState state = FelicaReadState.failed;
    String message;
    FelicaProtocolException? error;
    if (!OctopusBalanceReader.isValidIdm(context.idm ?? '')) {
      message = '8008 系统未返回有效 IDm';
    } else {
      try {
        final response = await OctopusBalanceReader.readBlock(
          context.protocol,
          context.idmBytes,
        );
        if (response.ok) {
          block = response.blocks.single;
          final type = profile.type == FelicaCardType.octopusTUnion
              ? OctopusIssueType.sold
              : physicalProfile.issueType;
          purse = OctopusBalanceReader.decodeBalanceBlock(
            block,
            issueType: type,
          );
          message = '已读取 0117 服务余额块';
          state = FelicaReadState.success;
        } else {
          message = '余额块拒绝读取（${FelicaHex.wordCode(response.statusCode)}）';
          state = FelicaReadState.accessDenied;
        }
      } on FelicaProtocolException catch (failure) {
        error = failure;
        message = failure.message;
        state = failure.readState;
      }
    }
    blocks.add(
      FelicaRawBlock(
        label: '0117 / 0',
        bytes: block ?? const [],
        error: purse == null ? message : null,
      ),
    );
    statuses.add(
      FelicaReadStatus(
        stage: stage,
        state: state,
        message: message,
        rawResponse: error?.raw,
        transportFailure: error?.transportFailure,
      ),
    );
    final index = wallets.indexWhere(
      (wallet) => wallet.kind == FelicaWalletKind.octopusHkd,
    );
    final wallet = wallets[index];
    wallets[index] = FelicaWallet(
      walletId: wallet.walletId,
      kind: wallet.kind,
      name: wallet.name,
      balanceMinorUnits: purse?.balanceMinor,
      octopusPurseValue: purse,
      currency: wallet.currency,
      fractionDigits: wallet.fractionDigits,
      readState: purse == null
          ? FelicaWalletReadState.failed
          : FelicaWalletReadState.success,
      note: purse == null
          ? null
          : (purse.reserveMinor == null
                ? '已读取含透支额度金额，卡类未确认'
                : '按${purse.issueType.label}推定可透支额度'),
      errorMessage: purse == null ? message : null,
    );

    return FelicaScanResult(
      cardType: profile.cardType,
      displayName: profile.displayName,
      cardProductType: profile.type,
      octopusPhysicalProfile: physicalProfile,
      idm: context.idm,
      systemCodes: context.systemCodes,
      wallets: wallets,
      crossBorder: profile.type == FelicaCardType.octopusTUnion
          ? const CrossBorderPaymentInfo.octopusTUnion()
          : null,
      transitCapability: _transitCapabilityText(profile.type),
      statuses: statuses,
      rawBlocks: blocks,
      scannedAt: DateTime.now(),
    );
  }
}

const _serviceUnavailable = '该钱包的读取服务尚未确认';

String? _transitCapabilityText(FelicaCardType type) => switch (type) {
  FelicaCardType.octopusTUnion => '八达通及交通联合（内地/澳门按发卡方汇率折算）',
  FelicaCardType.octopusLingnanDual => '八达通及岭南通',
  FelicaCardType.octopusShenzhenTongDual => '八达通及深圳通',
  _ => null,
};
