import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 设置键名。
abstract final class SettingsKeys {
  static const legalConsent = 'accepted_eula_and_privacy';

  /// 2.x 预览界面的预测性返回偏好，缺省开启；与样例重置无关。
  static const galleryPredictiveBackEnabled = 'gallery_predictive_back_enabled';

  /// Sidebar glance order and amount privacy.
  static const gallerySidebarGlance = 'gallery_sidebar_glance';

  /// 组件材质、背景透明度和本机背景图开关，不包含图片及来源路径。
  static const galleryAppearance = 'gallery_appearance';

  /// 列表手动排序，按档案 ID 保存。
  static const galleryWalletOrder = 'gallery_wallet_order';

  /// 「启用运行日志」开关（'true' / 'false'；缺省视为关闭）。
  static const loggingEnabled = 'logging_enabled';

  /// Android 前台非首页贴卡读取，仅在用户明确开启时生效。
  @Deprecated('随时读取已在正式版移除，仅保留旧安装迁移键。')
  static const readAnytimeEnabled = 'read_anytime_enabled';

  /// 沿用原「读取后自动保存」偏好，适用于所有 NFC 读卡入口，缺省关闭。
  static const autoSaveEnabled = 'auto_save_enabled';

  /// 已存在卡片的保存策略（skip / overwrite / ask；缺省覆盖）。
  static const archiveConflictPolicy = 'archive_conflict_policy';

  /// 「上海交通卡可透支余额」开关（'true' / 'false'；缺省视为关闭）。
  /// 开启显示包含固定 8 元可透支额度的余额，关闭时从余额中扣除该额度。
  static const includeShanghaiOverdraft = 'include_shanghai_overdraft';

  /// 八达通余额是否包含可透支额度。缺省显示扣除额度后的余额。
  static const includeOctopusOverdraft = 'include_octopus_overdraft';

  static const tftTunionBalance = 'tft_tunion_balance';
  static const tftStandaloneBalance = 'tft_standalone_balance';

  /// 「莫奈取色（动态取色）」开关（'true' / 'false'；缺省视为开启）。
  /// 开启后主题色跟随系统壁纸取色（Android 12+ Dynamic Color）；
  /// 关闭时使用应用内置固定主题色。
  static const monetEnabled = 'monet_enabled';

  /// Last palette resolved from the Android wallpaper. Cached so a cold
  /// start can paint the correct theme before the platform read returns.
  static const galleryMonetPalette = 'gallery_monet_palette';
  static const themeMode = 'theme_mode';
  static const manualPalette = 'manual_palette';
  static const dockedNavigation = 'docked_navigation';

  /// 「震动（触感反馈）」开关（'true' / 'false'；缺省视为开启）。
  /// 关闭后设置开关、底栏切换等交互不再触发系统触感反馈；
  /// 缺省为开启，因此未保存过该键时不能把它读成 false。
  static const hapticEnabled = 'haptic_enabled';
}

/// 应用设置持久化抽象：文本键值对（每行 key=value），不使用 JSON。
abstract class SettingsStore {
  /// 读取指定键；键或文件不存在时返回 null，读取失败时抛出异常。
  Future<String?> read(String key);

  /// 写入指定键（保留其余键）。
  Future<void> write(String key, String value);
}

typedef _SettingsSnapshot = ({
  String path,
  Map<String, String> values,
  List<int> damaged,
});
typedef _SettingsRead = ({int revision, Future<_SettingsSnapshot?> snapshot});

/// 文件实现：应用私有文档目录下的 app_settings.txt。
class FileSettingsStore implements SettingsStore {
  static const fileName = 'app_settings.txt';
  // Keep a future only while a write is outstanding. A completed future
  // would retain its originating zone and add a hop to every cold read.
  static Future<void>? _writes;
  static int _writeRevision = 0;
  static int _consentRevision = 0;
  int? _checkedConsentRevision;
  _SettingsRead? _pendingRead;
  _SettingsRead? _startupRead;
  _SettingsSnapshot? _startupSnapshot;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  Future<_SettingsSnapshot?> _readSnapshot(int revision) async {
    try {
      final pending = _writes;
      if (pending != null) await pending;
      final file = await _file();
      try {
        final (values, damaged) = await _readValues(file);
        return (path: file.path, values: values, damaged: damaged);
      } on PathNotFoundException {
        return null;
      }
    } finally {
      // A newer read may already be waiting for a subsequent write.
      if (_pendingRead?.revision == revision) _pendingRead = null;
    }
  }

  _SettingsRead _batch() {
    var batch = _pendingRead;
    if (batch == null || batch.revision != _writeRevision) {
      batch = (
        revision: _writeRevision,
        snapshot: _readSnapshot(_writeRevision),
      );
      _pendingRead = batch;
    }
    return batch;
  }

  /// Keep the consent read for the first group of settings requests only.
  /// A queued write, even in another instance, invalidates the handoff.
  Future<String?> readStartupConsent() async {
    _startupSnapshot = null;
    while (true) {
      final batch = _startupRead = _batch();
      try {
        final snapshot = await batch.snapshot;
        if (!identical(_startupRead?.snapshot, batch.snapshot)) return null;
        if (batch.revision != _writeRevision) continue;
        final receipt = _value(snapshot, SettingsKeys.legalConsent);
        _checkedConsentRevision = _consentRevision;
        _startupSnapshot = snapshot;
        return receipt;
      } catch (_) {
        if (identical(_startupRead?.snapshot, batch.snapshot)) {
          finishStartupRead();
        }
        rethrow;
      }
    }
  }

  void finishStartupRead() {
    _startupRead = null;
    _startupSnapshot = null;
  }

  bool get hasStartupRead => _startupRead?.revision == _writeRevision;

  /// A later gate or settings instance may have revoked consent while the
  /// platform was answering. Unrelated writes (e.g. the palette) do not count.
  bool get startupConsentChanged => _checkedConsentRevision != _consentRevision;

  Future<String?> readLatestConsent() async {
    final revision = _consentRevision;
    final current = await read(SettingsKeys.legalConsent);
    return revision == _consentRevision ? current : null;
  }

  /// Only a completed, still-current launch read can satisfy these keys
  /// synchronously. Use the regular per-key checks, never the raw map.
  Map<String, String>? startupValues(List<String> keys) {
    final snapshot = _startupSnapshot;
    if (snapshot == null || !hasStartupRead) return null;
    return {for (final key in keys) key: ?_value(snapshot, key)};
  }

  @override
  Future<String?> read(String key) async {
    final startup = _startupRead;
    final batch =
        key != SettingsKeys.legalConsent &&
            startup != null &&
            startup.revision == _writeRevision
        ? startup
        : _batch();
    return _value(await batch.snapshot, key);
  }

  String? _value(_SettingsSnapshot? snapshot, String key) {
    if (snapshot == null) return null;
    final (:path, :values, :damaged) = snapshot;
    if (key == SettingsKeys.legalConsent &&
        values[key] == null &&
        damaged.isNotEmpty) {
      throw FileSystemException('无法确认已有的同意记录', path);
    }
    if (key == SettingsKeys.archiveConflictPolicy &&
        values[key] == null &&
        _hasDamagedPolicy(damaged)) {
      throw FileSystemException('无法读取已有卡片的保存策略', path);
    }
    return values[key];
  }

  // A missing policy uses the default. A damaged choice must follow the
  // existing read-error path instead. Never apply a lossy decoded value.
  bool _hasDamagedPolicy(List<int> damaged) {
    if (damaged.isEmpty) return false;
    const key = SettingsKeys.archiveConflictPolicy;
    final text = utf8.decode(damaged, allowMalformed: true);
    for (final rawLine in const LineSplitter().convert(text)) {
      final line = rawLine.trimLeft();
      if (!line.startsWith(key)) continue;
      // The malformed byte may have replaced the '=' itself. Do not
      // mistake a longer, unrelated key with the same prefix for this one.
      final suffix = line.substring(key.length).trimLeft();
      if (suffix.startsWith('=') || suffix.startsWith('\uFFFD')) return true;
    }
    return false;
  }

  // Decode each setting independently so an interrupted multibyte line cannot
  // hide healthy preferences or prevent their next atomic write.
  Future<(Map<String, String>, List<int>)> _readValues(
    File file, {
    String? repairingKey,
  }) async {
    final bytes = await file.readAsBytes();
    final values = <String, String>{};
    final damaged = <int>[];
    var start = 0;
    while (start < bytes.length) {
      final newline = bytes.indexOf(10, start);
      final end = newline < 0 ? bytes.length : newline;
      try {
        values.addAll(
          parseSettingsText(utf8.decode(bytes.sublist(start, end))),
        );
      } on FormatException {
        damaged.addAll(bytes.getRange(start, end));
        damaged.add(10);
      }
      start = end + 1;
    }
    if (values.isEmpty &&
        damaged.isNotEmpty &&
        repairingKey != SettingsKeys.legalConsent &&
        !(repairingKey == SettingsKeys.archiveConflictPolicy &&
            _hasDamagedPolicy(damaged))) {
      throw FileSystemException('无法解码设置文件', file.path);
    }
    return (values, damaged);
  }

  @override
  Future<void> write(String key, String value) {
    if (key == SettingsKeys.legalConsent) _consentRevision++;
    _writeRevision++;
    final pending = (_writes ?? Future<void>.value()).then(
      (_) => _write(key, value),
    );
    // Keep later writes usable while returning this failure to the controller.
    late final Future<void> tail;
    void release() {
      if (identical(_writes, tail)) _writes = null;
    }

    tail = pending.then<void>(
      (_) => release(),
      onError: (Object _, StackTrace _) => release(),
    );
    _writes = tail;
    return pending;
  }

  Future<void> _write(String key, String value) async {
    final file = await _file();
    final (values, damaged) = await file.exists()
        ? await _readValues(file, repairingKey: key)
        : (<String, String>{}, <int>[]);
    values[key] = value;
    final buffer = StringBuffer();
    values.forEach((k, v) => buffer.writeln('$k=$v'));
    final staging = await file.parent.createTemp('settings-');
    final temporary = File('${staging.path}${Platform.pathSeparator}$fileName');
    try {
      await temporary.writeAsBytes([
        ...damaged,
        ...utf8.encode(buffer.toString()),
      ], flush: true);
      // Same-filesystem rename publishes the complete file. On failure the
      // existing target is retained and the error remains visible to the user.
      await temporary.rename(file.path);
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
        await staging.delete();
      } on FileSystemException {
        // Cleanup cannot undo a committed preference (including an analytics
        // opt-out), and must not replace the original write error either.
      }
    }
  }
}

/// 内存实现：测试与无文件系统环境使用。
class MemorySettingsStore implements SettingsStore {
  final Map<String, String> values;

  MemorySettingsStore([Map<String, String>? values]) : values = {...?values};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// 解析设置文本：每行 key=value，忽略空行与 # 开头的注释。
Map<String, String> parseSettingsText(String text) {
  final result = <String, String>{};
  for (final rawLine in text.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final index = line.indexOf('=');
    if (index <= 0) continue;
    result[line.substring(0, index).trim()] = line.substring(index + 1).trim();
  }
  return result;
}
