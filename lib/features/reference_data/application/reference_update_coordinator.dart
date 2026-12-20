import '../../../services/downloaded_visual_pack.dart';
import '../../../shared/application/owned_notifier.dart';
import '../visual_update_service.dart';
import 'reference_data_controller.dart';

typedef ReferenceStreamUpdate = Future<VisualUpdateResult> Function(
  ReferenceUpdateStream stream,
);

class ReferenceUpdateCoordinator extends OwnedNotifier {
  ReferenceUpdateCoordinator(this._update, {this.prepare});

  factory ReferenceUpdateCoordinator.production(ReferenceDataController data) =>
      ReferenceUpdateCoordinator((stream) {
        final protocol = switch (stream) {
          ReferenceUpdateStream.tu => 'TU',
          ReferenceUpdateStream.cu => 'CU',
          ReferenceUpdateStream.visuals => null,
        };
        return VisualUpdateService.production(
          stream: stream,
          readActiveRevision: protocol == null
              ? activeDownloadedVisualIdentity
              : () => data.activeVisualReference(protocol),
          activate:
              ({required revision, required sha256, required sqliteBytes}) {
                if (data.disposed) throw StateError('Reference data disposed');
                return protocol == null
                    ? installDownloadedVisualPack(
                        revision: revision,
                        sha256: sha256,
                        sqliteBytes: sqliteBytes,
                      )
                    : data.activateVisualReference(
                        protocol,
                        revision: revision,
                        sha256: sha256,
                        sqliteBytes: sqliteBytes,
                      );
              },
        ).update();
      }, prepare: data.initialize);

  final ReferenceStreamUpdate _update;
  final Future<void> Function()? prepare;
  Future<List<String>>? _pending;
  bool _startupRequested = false;
  String? _current;
  String? get current => _current;

  Future<void> checkAtStartup() async {
    if (disposed || _startupRequested) return;
    _startupRequested = true;
    await check();
  }

  Future<List<String>> check() {
    if (disposed) return Future.value(const []);
    return _pending ??= Future.microtask(_run).whenComplete(() {
      _pending = null;
      _current = null;
      notifyListeners();
    });
  }

  Future<List<String>> _run() async {
    final results = <String>[];
    if (disposed) return const [];
    await prepare?.call();
    for (final (stream, title) in const [
      (ReferenceUpdateStream.tu, 'TU'),
      (ReferenceUpdateStream.cu, 'CU'),
      (ReferenceUpdateStream.visuals, '视觉库'),
    ]) {
      if (disposed) break;
      _current = title;
      notifyListeners();
      try {
        final result = await _update(stream);
        results.add(
          '$title：${result == VisualUpdateResult.updated ? '已更新' : '已是最新'}',
        );
      } on VisualUpdateException catch (error) {
        final message = switch (error.failure) {
          VisualUpdateFailure.unconfigured => '此版本未配置更新公钥',
          VisualUpdateFailure.gateway => '更新服务暂不可用',
          VisualUpdateFailure.invalidManifest ||
          VisualUpdateFailure.rollback ||
          VisualUpdateFailure.invalidDownload => '校验未通过，保留现有资料',
          VisualUpdateFailure.activation => '未能启用，保留现有资料',
        };
        results.add('$title：$message');
      } catch (_) {
        results.add('$title：更新失败，保留现有资料');
      }
    }
    return List.unmodifiable(results);
  }
}
