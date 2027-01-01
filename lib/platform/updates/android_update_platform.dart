import 'package:flutter/services.dart';

enum DistributionChannel { direct, googlePlay, unknown }

enum PlayStoreOpenResult { store, web, unavailable }

class UpdateDevice {
  UpdateDevice.fromMap(Map<Object?, Object?> data)
    : build = data['build'] as int,
      version = data['version'] as String,
      sdk = data['sdk'] as int,
      abis = List<String>.from(data['abis'] as List),
      trusted = data['trusted'] == true,
      channel = switch (data['distributionChannel']) {
        'direct' => DistributionChannel.direct,
        'googlePlay' => DistributionChannel.googlePlay,
        _ => DistributionChannel.unknown,
      };
  final int build, sdk;
  final String version;
  final List<String> abis;
  final bool trusted;
  final DistributionChannel channel;
  bool get canUpdateApk => channel == DistributionChannel.direct && trusted;
  bool get isGooglePlay => channel == DistributionChannel.googlePlay;
}

class InstallStatus {
  InstallStatus.fromMap(Map<Object?, Object?> data)
    : state = data['state'] as String,
      id = data['sessionId'] as int?,
      build = data['build'] as int?,
      canAbandon = data['canAbandon'] == true;
  final String state;
  final int? id, build;
  final bool canAbandon;
}

/// The application owns one handler. APK bytes and confirmation intents never
/// cross this channel. Only the native cache owner can choose the file path.
class AndroidUpdatePlatform {
  static const _channel = MethodChannel('transit_card_analyzer/updates');

  void listen(VoidCallback? changed) {
    _channel.setMethodCallHandler(
      changed == null
          ? null
          : (call) async {
              if (call.method == 'installChanged') changed();
            },
    );
  }

  Future<bool> claimColdStart() async =>
      await _channel.invokeMethod<bool>('claimColdStart') == true;

  Future<UpdateDevice> device() async => UpdateDevice.fromMap(
    (await _channel.invokeMapMethod<Object?, Object?>('device'))!,
  );

  Future<PlayStoreOpenResult> openPlayStoreDetails() async =>
      switch (await _channel.invokeMethod<String>('openPlayStoreDetails')) {
        'store' => PlayStoreOpenResult.store,
        'web' => PlayStoreOpenResult.web,
        _ => PlayStoreOpenResult.unavailable,
      };

  Future<String> prepare(Map<String, Object> target) async =>
      (await _channel.invokeMethod<String>('prepare', target))!;

  Future<bool> cached(Map<String, Object> target) async =>
      await _channel.invokeMethod<bool>('cached', target) == true;

  Future<void> inspect(Map<String, Object> target) async {
    if (await _channel.invokeMethod<bool>('inspect', target) != true) {
      throw PlatformException(code: 'invalid');
    }
  }

  Future<void> cancelDownload() =>
      _channel.invokeMethod<void>('cancelDownload');

  Future<void> discard(Map<String, Object> target) =>
      _channel.invokeMethod<void>('discard', target);

  Future<String> prepareInstaller(Map<String, Object> target) async =>
      (await _channel.invokeMethod<String>('prepareInstaller', target))!;

  Future<String> openInstaller(String token) async =>
      await _channel.invokeMethod<String>('openInstaller', token) ?? 'returned';

  Future<void> cancelInstaller(String token) =>
      _channel.invokeMethod<void>('cancelInstaller', token);

  // Only the explicit fallback owns a PackageInstaller session.
  Future<bool> canInstall() async =>
      await _channel.invokeMethod<bool>('canInstall') == true;

  Future<void> openSettings() => _channel.invokeMethod<void>('openSettings');

  Future<int> stageInstall(Map<String, Object> target) async =>
      (await _channel.invokeMethod<int>('stageInstall', target))!;

  Future<void> cancelInstall(int id) =>
      _channel.invokeMethod<void>('cancelInstall', id);

  Future<int> submit(int id) async =>
      (await _channel.invokeMethod<int>('submit', id))!;

  Future<InstallStatus> status() async => InstallStatus.fromMap(
    (await _channel.invokeMapMethod<Object?, Object?>('status'))!,
  );

  Future<void> confirm(int sessionId) =>
      _channel.invokeMethod<void>('confirm', sessionId);
  Future<void> abandon(int sessionId) =>
      _channel.invokeMethod<void>('abandon', sessionId);
}
