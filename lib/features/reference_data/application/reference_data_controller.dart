import 'package:flutter/services.dart';

import '../../updates/update_service.dart';
import '../data/reference_cache.dart';
import '../data/reference_package.dart';
import '../data/reference_updates.dart';
import '../data/tunion_knowledge_base.dart';
import '../data/tunion_bus_location.dart';
import '../domain/station_codes.dart';
import '../domain/tu_cycle_station_resolver.dart';
import '../../../shared/application/owned_notifier.dart';

class ReferenceDataController extends OwnedNotifier {
  ReferenceDataController(this.bundle) : _updates = ReferenceUpdates(bundle);
  final AssetBundle bundle;
  final ReferenceUpdates _updates;
  final List<KnowledgeBase> _retired = [];
  bool _installing = false;
  KnowledgeBase? _kb;
  KnowledgeBase? get knowledge => _kb;
  String? error;
  Future<void>? _loading;
  bool _retryStorage = false;

  bool _wouldLoseUserStations(KnowledgeBase next) {
    final current = _kb;
    return next.userStationStoreUnavailable &&
        current != null &&
        current.tuStations != null &&
        !current.userStationStoreUnavailable;
  }

  Future<void> initialize() {
    if (disposed) return Future.value();
    if (_retryStorage && !_installing) {
      _retryStorage = false;
      _loading = null;
    }
    return _loading ??= _load();
  }

  Future<void> _load() async {
    var storageUnavailable = false;
    // On a cold start the restored handles are the entire active set.
    // A retry may also need a previously loaded peer whose download is gone.
    final initialPackages = _kb == null && _updates.active.isEmpty
        ? RestoredStationBundle(bundle)
        : null;
    try {
      var restored = false;
      try {
        final result = await _updates.restore(forLoad: initialPackages);
        restored = result.complete;
        storageUnavailable = result.retryStorage;
      } catch (_) {
        // Don't pin a transient path-provider failure for the whole session.
        // Reuse the fallback while offline storage itself is still unavailable.
        storageUnavailable = true;
        if (_kb != null) return;
      }
      if (disposed) return;
      // Repeated failure of one storage lookup must not replace the other
      // protocol's live handles with another copy of the same partial result.
      if (storageUnavailable &&
          _kb != null &&
          _updates.active.entries.every(
            (entry) => _kb!.packageHashes[entry.key] == entry.value['sha256'],
          )) {
        return;
      }
      final interrupted = <String>{};
      Future<KnowledgeBase> loadActive([
        RestoredStationBundle? verified,
      ]) async => KnowledgeBase.load(
        _updates.active.isEmpty
            ? bundle
            : verified ??
                  await _updates.bundleFor(
                    _updates.active,
                    loadedHashes: _kb?.packageHashes ?? const {},
                  ),
        onStationLoadError: (protocol, error) {
          if (ReferenceUpdates.isTemporaryStorageError(error)) {
            interrupted.add(protocol);
            storageUnavailable = true;
          }
        },
      );
      var loaded = await loadActive(initialPackages);
      final failed = _updates.active.keys
          .where(
            (key) =>
                loaded.loadIssues.containsKey(key) &&
                !interrupted.contains(key),
          )
          .toList();
      if (failed.isNotEmpty) {
        loaded.close();
        for (final protocol in failed) {
          _updates.active.remove(protocol);
        }
        loaded = await loadActive();
      }
      // Opening a verified package needs storage again. A temporary failure
      // at this stage must not retire a working package from the last attempt.
      final previous = _kb;
      if (loaded.userStationStoreUnavailable) storageUnavailable = true;
      final keepPrevious =
          (interrupted.isNotEmpty || loaded.userStationStoreUnavailable) &&
          previous != null &&
          (_wouldLoseUserStations(loaded) ||
              interrupted.any(previous.packagePaths.containsKey) ||
              loaded.packagePaths.keys.every(
                (key) =>
                    loaded.packageHashes[key] == previous.packageHashes[key],
              ));
      if (disposed || keepPrevious) {
        loaded.close();
        return;
      }
      if (previous != null) _retired.add(previous);
      _kb = loaded;
      error = null;
      if (restored && failed.isEmpty && loaded.loadIssues.isEmpty) {
        try {
          await ReferenceCache.prune(loaded.packageHashes);
        } catch (_) {
          // Cache maintenance must not turn a usable knowledge base into a
          // startup error. A later cold start will retry.
        }
      }
    } catch (e) {
      if (ReferenceUpdates.isTemporaryStorageError(e)) {
        storageUnavailable = true;
      }
      if (!disposed) error = '$e';
    } finally {
      initialPackages?.closeUnclaimed();
      _retryStorage = storageUnavailable;
    }
    notifyListeners();
  }

  /// Explicit opt-in only. Concurrent installs are rejected, never interleaved.
  Future<void> installUpdate(
    String protocol,
    ReferenceUpdate update, {
    UpdateFetch fetch = fetchUpdate,
  }) => _install(protocol, () async {
    final bytes = await fetch(update.url, update.spec['bytes'] as int);
    return (
      overlay: await _updates.stage(protocol, update, bytes),
      commit: () => _updates.activate(protocol, update),
    );
  });

  Future<({int revision, String? sha256})> activeVisualReference(
    String protocol,
  ) async {
    ReferenceUpdates.checkProtocol(protocol);
    await initialize();
    return _updates.protectedState(protocol, _kb?.packageHashes[protocol]);
  }

  Future<({int revision, String? sha256, bool available})>
  cachedStationReference(String protocol, {bool verifyFile = true}) async {
    ReferenceUpdates.checkProtocol(protocol);
    await initialize();
    return _updates.cachedStationState(
      protocol,
      _kb?.packageHashes[protocol],
      verifyFile: verifyFile,
    );
  }

  int? loadedStationRevision(String protocol) => disposed
      ? null
      : _updates.loadedStationRevision(protocol, _kb?.packageHashes[protocol]);

  Future<void> activateVisualReference(
    String protocol, {
    required int revision,
    required String sha256,
    required Uint8List sqliteBytes,
  }) {
    final prepared = RestoredStationBundle(bundle);
    return _install(protocol, () async {
      final current = await cachedStationReference(protocol);
      final repair =
          revision > 0 &&
          revision == current.revision &&
          !current.available &&
          sha256 == current.sha256;
      if (revision <= current.revision && !repair) {
        throw const FormatException(
          'Protected reference revision is not newer',
        );
      }
      final staged = await _updates.stageProtected(
        protocol,
        sha256,
        sqliteBytes,
        forLoad: prepared,
      );
      return (
        overlay: staged.bundle,
        commit: () => _updates.activateProtected(
          protocol,
          staged.spec,
          revision,
          repair: repair,
        ),
      );
    }).whenComplete(prepared.closeUnclaimed);
  }

  Future<void> _install(
    String protocol,
    Future<({AssetBundle overlay, Future<void> Function() commit})> Function()
    stage,
  ) async {
    ReferenceUpdates.checkProtocol(protocol);
    if (disposed || _installing) {
      throw StateError('Reference controller unavailable');
    }
    final ready = initialize();
    _installing = true;
    KnowledgeBase? candidate;
    try {
      await ready;
      if (disposed) throw StateError('Reference controller disposed');
      final staged = await stage();
      if (disposed) throw StateError('Reference controller disposed');
      candidate = await KnowledgeBase.load(staged.overlay);
      if (_wouldLoseUserStations(candidate)) {
        throw const FormatException('本机站点修正暂不可用，已保留当前交通资料。');
      }
      if (!candidate.packageHashes.containsKey(protocol) ||
          (_kb?.packageHashes.keys.any(candidate.loadIssues.containsKey) ??
              false)) {
        throw FormatException(
          'Reference candidate failed: ${candidate.loadIssues}',
        );
      }
      if (disposed) throw StateError('Reference controller disposed');
      await staged.commit();
      if (disposed) throw StateError('Reference controller disposed');
      if (_kb != null) _retired.add(_kb!);
      if (candidate.userStationStoreUnavailable) _retryStorage = true;
      _kb = candidate;
      candidate = null;
      error = null;
      notifyListeners();
    } finally {
      candidate?.close();
      _installing = false;
    }
  }

  String? cuCityNameOf(String? code) =>
      code == null ? null : _kb?.cuCities?.lookup(code)?.name;

  void releaseMemory() {
    _kb?.tuStations?.releaseMemory();
    // Old presentations may still borrow these packages; evict caches without
    // closing their SQLite handles or changing any package/manifest bytes.
    for (final old in _retired) {
      old.tuStations?.releaseMemory();
    }
  }

  @override
  void dispose() {
    _kb?.close();
    for (final old in _retired) {
      old.close();
    }
    _retired.clear();
    super.dispose();
  }

  String? cityNameOf(String? code) {
    if (code == null || code.isEmpty) return null;
    final kb = _kb;
    if (kb == null) return null;
    return kb.cities.lookup(code.toUpperCase())?.name ??
        kb.cities.lookup(code)?.name;
  }

  /// 发卡机构标识（SFI 0x15，8 字节 HEX）前 8 位 → 卡前缀条目
  /// （先比发卡机构代码，再回退 IIN 前缀），供卡片识别展示卡片名称；
  /// 未收录或知识库未加载时返回 null（展示层回退"未知"）。
  CardPrefixInfo? cardPrefixByIssuerId(String? issuerId) {
    if (issuerId == null || issuerId.isEmpty) return null;
    return _kb?.cardPrefixes.lookupByIssuerId(issuerId);
  }

  /// 站点匹配（含置信级别）：TU 通道按「城市 + 线路 + 站点」三键查表
  /// （无线路号时按站点末 4 位单维查表），未命中再按 TU 完整来源键
  /// 查表；只认查表命中，查不到表一律未匹配，歧义
  /// 不强行显示站名。
  StationMatch resolveStationMatch(
    String? cityCode,
    String? rawCode, {
    int? lineValue,
  }) {
    final kb = _kb;
    if (kb == null || !kb.packageHashes.containsKey('TU')) {
      return StationMatch.unavailable;
    }
    if (rawCode == null || rawCode.isEmpty) {
      return StationMatch.unmatched;
    }
    final city = _lookupCityCode(cityCode);
    if (city == null) return StationMatch.unmatched;
    final code = rawCode.replaceAll(RegExp(r'[^0-9A-Za-z]'), '');
    if (code.isEmpty) return StationMatch.unmatched;
    return kb.stationCodes.resolveTuRailStation(
      rawStationId: code,
      cityCode: city,
      lineValue: lineValue,
    );
  }

  /// 0x1E「线路和站点代码」匹配置信版：先按原 m756j / m762p / m761o
  /// 语义走完整键、城市专用布局与终端别名，未命中时保留片段兜底。
  StationMatch resolveCycleStationMatch(
    String? cityCode,
    String? field, {
    String? terminalId,
    DateTime? time,
    int? appType,
  }) {
    final kb = _kb;
    if (kb == null || !kb.packageHashes.containsKey('TU')) {
      return StationMatch.unavailable;
    }
    if (field == null || field.isEmpty) {
      return StationMatch.unmatched;
    }
    final city = _lookupCityCode(cityCode);
    return resolveTuCycleStation(
      stations: kb.stationCodes,
      lookup: kb.tuLookup,
      cityCode: city,
      field: field,
      terminalId: terminalId,
      time: time,
      appType: appType,
    );
  }

  TunionBusLocation resolveBusLocation(
    String? cityCode,
    String? field, {
    TunionBusDecodeContext context = const TunionBusDecodeContext(),
  }) => resolveTunionBusLocation(
    stations: _kb?.stationCodes ?? StationCodeTable.empty,
    cityCode: _lookupCityCode(cityCode),
    field: field,
    context: context,
  );

  String? resolveLineName(String? cityCode, String? rawLineCode) {
    final kb = _kb;
    if (kb == null || rawLineCode == null || rawLineCode.isEmpty) return null;
    final city = _lookupCityCode(cityCode);
    if (city == null) return null;
    final code = rawLineCode.replaceAll(RegExp(r'[^0-9A-Za-z]'), '');
    if (code.isEmpty) return null;
    return kb.stationCodes.resolveTuRailLineName(
      rawLineCode: code,
      cityCode: city,
    );
  }

  /// 城市一卡通（CU）交易终端编号 → 站点名：经 CU 站点数据库 terminal_index
  /// 的精确 / 前缀规则匹配（严格同地区、键更长者优先、按已解码载体类型过滤）；
  /// 未命中、终端编号缺失或知识库未加载时返回 null（展示层回退，不猜测）。
  String? resolveCuStationName(
    String? terminalNumber, {
    String? cityCode,
    int? decodedCarrierType,
    DateTime? transactionTime,
  }) {
    final kb = _kb;
    if (kb == null || terminalNumber == null || terminalNumber.isEmpty) {
      return null;
    }
    return kb.cuTerminals
        .match(
          terminalNumber,
          cityCode: cityCode,
          decodedCarrierType: decodedCarrierType,
          transactionTime: transactionTime,
        )
        ?.displayLabel;
  }

  /// 城市代码查询键规范化：空 / 全 0（未写入）视为无效（返回 null）；
  /// 与 [_isUnsetCityCode] 同口径，供站点名精确匹配使用。
  String? _lookupCityCode(String? code) {
    if (code == null) return null;
    final t = code.trim();
    if (t.isEmpty || t.replaceAll('0', '').isEmpty) return null;
    return t.toUpperCase();
  }
}
