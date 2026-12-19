import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'cnb_release.dart';
import 'cnb_transport.dart';

abstract interface class ApkDownload {
  Future<void> start(ApkTarget target, String path, void Function(int) onBytes);
  void cancel();
}

/// Keep both the file stream and SHA-256 computation off Flutter's UI isolate.
/// A cooperative cancel closes the socket and awaits cleanup before a retry.
class BackgroundApkDownload implements ApkDownload {
  SendPort? _commands;
  bool _cancelled = false;

  @override
  void cancel() {
    _cancelled = true;
    _commands?.send(null);
  }

  @override
  Future<void> start(
    ApkTarget target,
    String path,
    void Function(int) onBytes,
  ) async {
    final messages = ReceivePort();
    try {
      await Isolate.spawn(
        _run,
        (messages.sendPort, target, path),
        onError: messages.sendPort,
        onExit: messages.sendPort,
        debugName: 'TrafArch APK download',
      );
      await for (final message in messages) {
        if (message is SendPort) {
          _commands = message;
          if (_cancelled) cancel();
        } else if (message is int) {
          if (!_cancelled) onBytes(message);
        } else if (message == true) {
          return;
        } else if (message is String) {
          throw UpdateFailure(message);
        } else {
          throw const UpdateFailure('下载中断，请重新下载');
        }
      }
    } finally {
      _commands = null;
      messages.close();
    }
  }

  static Future<void> _run((SendPort, ApkTarget, String) work) async {
    final (send, target, path) = work;
    final network = CnbTransport();
    final commands = ReceivePort()..listen((_) => network.cancel());
    send.send(commands.sendPort);
    final clock = Stopwatch()..start();
    try {
      await network.download(target, File(path), (count) {
        if (clock.elapsedMilliseconds >= 250 || count == target.bytes) {
          clock.reset();
          send.send(count);
        }
      });
      send.send(true);
    } on UpdateFailure catch (e) {
      send.send(e.message);
    } on TimeoutException {
      send.send('下载超时，请检查网络后重试');
    } on FileSystemException {
      send.send('无法写入安装包，请检查剩余空间');
    } catch (_) {
      send.send('下载失败，请检查网络后重试');
    } finally {
      commands.close();
    }
  }
}
