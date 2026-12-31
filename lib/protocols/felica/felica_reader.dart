library;

import 'cards/card_adapter_registry.dart';
import 'cards/felica_card_adapter.dart';
import 'cards/felica_card_profiles.dart';
import '../octopus/octopus_balance_reader.dart';
import 'models/felica_models.dart';
import 'felica_failure_mapping.dart';
import 'protocol/felica_frame_evidence.dart';
import 'protocol/felica_command.dart';
import 'protocol/felica_protocol.dart';
import 'transport.dart';

/// FeliCa 识读编排：协议探测 → 适配器选择 → 读取 → 统一结果。
///
/// 传输经 [FelicaTransceive] 注入；连接关闭由上层（AppDependencies 的
/// stopScan 流程）统一负责，本模块不持有连接生命周期。
class FelicaReader {
  FelicaReader(
    this._transceive, {
    CardAdapterRegistry? registry,
    this.onStage,
    this.onProgress,
  }) : _registry = registry ?? CardAdapterRegistry.defaults();

  final FelicaTransceive _transceive;
  final CardAdapterRegistry _registry;

  /// 阶段回调（供上层写「== 尝试解析：xx ==」日志）。
  final void Function(String stage)? onStage;

  /// 进度回调（0–100）。
  final void Function(int percent)? onProgress;

  Future<FelicaScanResult> read({int? preferredSystemCode}) async {
    final protocol = FelicaProtocol(_transceive);
    final statuses = <FelicaReadStatus>[];
    FelicaPollingResult? polling;
    var systemCodes = <int>[];

    try {
      onStage?.call('FeliCa 协议探测');
      onProgress?.call(5);
      final octopusSelected =
          preferredSystemCode == FelicaKnownSystemCodes.octopus;
      polling = await _poll(protocol, preferredSystemCode);
      onProgress?.call(20);

      // Lite/Lite-S only support Polling and block access. Request System Code
      // would time out before an adapter can read these cards. Sony assigns IC
      // types F0/F1 and system 88B4; neither alone confirms an AIC product.
      var liteSelected = preferredSystemCode == FelicaKnownSystemCodes.lite;
      if (!octopusSelected &&
          !liteSelected &&
          (polling.pmm[1] == 0xF0 || polling.pmm[1] == 0xF1)) {
        polling = await protocol.polling(
          systemCode: FelicaKnownSystemCodes.lite,
        );
        liteSelected = true;
      }
      if (liteSelected) {
        systemCodes = [FelicaKnownSystemCodes.lite];
        statuses.add(
          const FelicaReadStatus(
            stage: 'FeliCa 系统码',
            state: FelicaReadState.success,
            message: '已通过 Polling 选择 FeliCa Lite 系统 88B4',
          ),
        );
      } else {
        try {
          systemCodes = await protocol.requestSystemCode(polling.idm);
          statuses.add(
            FelicaReadStatus(
              stage: 'FeliCa 系统码',
              state: FelicaReadState.success,
              message: '卡片返回 ${systemCodes.length} 个系统码',
            ),
          );
        } on FelicaProtocolException catch (e) {
          if (preferredSystemCode == null || e.stopsSession) rethrow;
          systemCodes = [preferredSystemCode];
          statuses.add(
            statusWithEvidence(
              'FeliCa 系统码',
              FelicaReadState.partial,
              'Request System Code 失败（${e.message}），回退 Android 探测到的系统码',
              e,
            ),
          );
        }
      }
      if (octopusSelected &&
          !systemCodes.contains(FelicaKnownSystemCodes.octopus)) {
        throw const FelicaProtocolException(
          'Request System Code',
          '卡片未列出八达通系统 8008。',
          reason: FelicaFailureReason.mismatchedRequest,
        );
      }
      if (systemCodes.isEmpty) {
        systemCodes = [preferredSystemCode ?? FelicaCommand.systemCodeWildcard];
      }
      onProgress?.call(35);

      final knownSystems = [
        for (final code in const [
          FelicaKnownSystemCodes.suica,
          FelicaKnownSystemCodes.octopus,
          FelicaKnownSystemCodes.lite,
        ])
          if (systemCodes.contains(code)) code,
      ];
      if (systemCodes.toSet().length > 1 && knownSystems.isNotEmpty) {
        return await _readSystems(
          protocol,
          knownSystems,
          systemCodes,
          statuses,
          selectedCode: preferredSystemCode,
          selected: polling,
        );
      }

      // A one-entry system list does not bind the wildcard IDm or PMm to
      // 8008. Confirm the system before accessing its public purse.
      if (!octopusSelected &&
          systemCodes.contains(FelicaKnownSystemCodes.octopus)) {
        polling = await OctopusBalanceReader.poll(protocol);
      }
      var context = _context(protocol, polling, systemCodes);
      final adapter = await _registry.select(context);
      if (adapter.cardType == 'amusement_ic' && !liteSelected) {
        // Discovery can list other systems than the one currently selected.
        // Read 88B4 only with the IDm returned by its own Polling response.
        polling = await protocol.polling(
          systemCode: FelicaKnownSystemCodes.lite,
        );
        context = _context(protocol, polling, systemCodes);
      }
      onStage?.call('FeliCa 卡型匹配：${adapter.cardType}');
      onProgress?.call(45);

      final result = await adapter.read(context);
      onProgress?.call(95);
      return result.copyWith(
        statuses: [...statuses, ...result.statuses],
        frames: protocol.frames,
      );
    } catch (error) {
      return _failure(
        error,
        polling?.idmHex,
        systemCodes,
        statuses: statuses,
        frames: protocol.frames,
      );
    }
  }

  static Future<FelicaPollingResult> _poll(
    FelicaProtocol protocol,
    int? code,
  ) => code == FelicaKnownSystemCodes.octopus
      ? OctopusBalanceReader.poll(protocol)
      : protocol.polling(systemCode: code ?? FelicaCommand.systemCodeWildcard);

  // Service discovery belongs to the selected IDm, not just the advertised list.
  static FelicaCardContext _context(
    FelicaProtocol protocol,
    FelicaPollingResult polling,
    List<int> systemCodes,
  ) => FelicaCardContext(
    idm: polling.idmHex,
    idmBytes: polling.idm,
    pmm: polling.pmm,
    systemCodes: systemCodes,
    protocol: protocol,
    serviceProbes: {},
  );

  Future<FelicaScanResult> _readSystems(
    FelicaProtocol protocol,
    List<int> knownSystems,
    List<int> advertised,
    List<FelicaReadStatus> discovery, {
    required int? selectedCode,
    required FelicaPollingResult selected,
  }) async {
    final results = <int, FelicaScanResult>{};
    // Request System Code leaves a directed Polling selection active. Read it
    // before switching systems. Wildcard discovery cannot supply this IDm.
    final order = <int>{
      if (selectedCode != null && knownSystems.contains(selectedCode))
        selectedCode,
      ...knownSystems,
    };
    for (final code in order) {
      final reuse = code == selectedCode;
      final start = reuse ? 0 : protocol.frames.length;
      FelicaPollingResult? polling;
      FelicaScanResult result;
      var stopAfterSystem = false;
      try {
        onStage?.call(
          'FeliCa 系统 ${code.toRadixString(16).padLeft(4, '0').toUpperCase()}',
        );
        polling = reuse ? selected : await _poll(protocol, code);
        final context = _context(protocol, polling, [code]);
        final adapter = await _registry.select(context);
        result = await adapter.read(context);
      } on FelicaProtocolException catch (error) {
        // A system can reject a mismatched Polling response after the wire
        // exchange has completed, outside protocol.terminalFailure.
        stopAfterSystem = error.stopsSession;
        result = _failure(error, polling?.idmHex, [code]);
      }
      result = result.copyWith(
        frames: List.unmodifiable(protocol.frames.skip(start)),
      );
      results[code] = result;
      if (stopAfterSystem || protocol.terminalFailure != null) break;
    }
    // Keep the existing Suica / Octopus / Lite summary preference independent
    // of the physical order, including when a later system could not be read.
    final ranked = [for (final code in knownSystems) ?results[code]];
    final primary = ranked.firstWhere(
      (result) => result.cardType != FelicaCardProfiles.generic.cardType,
      orElse: () => ranked.first,
    );
    onProgress?.call(95);
    return primary.copyWith(
      systemCodes: advertised,
      systemResults: Map.unmodifiable(results),
      frames: protocol.frames,
      statuses: [
        ...discovery,
        ...primary.statuses,
        for (final entry in results.entries)
          if (!identical(entry.value, primary))
            for (final status in entry.value.statuses)
              FelicaReadStatus(
                stage:
                    '${entry.key.toRadixString(16).toUpperCase().padLeft(4, '0')} / ${status.stage}',
                state: status.state,
                message: status.message,
                rawResponse: status.rawResponse,
                transportFailure: status.transportFailure,
              ),
      ],
    );
  }

  static FelicaScanResult _failure(
    Object error,
    String? idmHex,
    List<int> systemCodes, {
    List<FelicaReadStatus> statuses = const [],
    List<FelicaFrameEvidence> frames = const [],
  }) {
    final failure = error is FelicaProtocolException ? error : null;
    return FelicaScanResult(
      cardType: FelicaCardProfiles.generic.cardType,
      displayName: 'FeliCa 卡',
      idm: idmHex,
      systemCodes: systemCodes,
      frames: frames,
      statuses: [
        ...statuses,
        statusWithEvidence(
          failure?.stage ?? 'FeliCa 识读',
          failure?.readState ?? FelicaReadState.failed,
          failure?.message ?? '$error',
          failure,
        ),
      ],
      scannedAt: DateTime.now(),
    );
  }
}
