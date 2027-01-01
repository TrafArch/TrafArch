import '../../platform/updates/android_update_platform.dart';
import '../../shared/application/owned_notifier.dart';

/// Shared by the settings row and both the default and custom update paths.
/// null means a failed/pending read, never permission to contact an APK source.
class UpdateChannelResolver extends OwnedNotifier {
  UpdateChannelResolver(this._platform);

  final AndroidUpdatePlatform _platform;
  Future<UpdateDevice?>? _pending;
  UpdateDevice? _device;
  UpdateDevice? get device => _device;
  bool _failed = false;
  bool get failed => _failed;

  Future<UpdateDevice?> resolve() =>
      _pending ?? (_device == null ? refresh() : Future.value(_device));

  Future<UpdateDevice?> refresh() => _pending ??= _read();

  Future<UpdateDevice?> _read() async {
    UpdateDevice? result;
    try {
      result = await _platform.device().timeout(const Duration(seconds: 5));
    } catch (_) {
      // A platform or decoding error can be retried from settings.
    }
    _pending = null;
    if (disposed) return null;
    _device = result;
    _failed = result == null;
    notifyListeners();
    return result;
  }

  bool _opening = false;
  final _sinceLaunch = Stopwatch();

  Future<bool> openPlayStore() async {
    if (disposed || _device?.isGooglePlay != true) return false;
    // startActivity can return before Android sends the first pause event.
    if (_opening ||
        (_sinceLaunch.isRunning && _sinceLaunch.elapsedMilliseconds < 800)) {
      return true;
    }
    _opening = true;
    try {
      final result = await _platform.openPlayStoreDetails();
      if (result == PlayStoreOpenResult.unavailable) return false;
      _sinceLaunch
        ..reset()
        ..start();
      return true;
    } catch (_) {
      return false;
    } finally {
      _opening = false;
    }
  }
}
