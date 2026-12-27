import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app/app_dependencies.dart';
import '../application/qr_acquisition.dart';
import 'qr_scan_page.dart';

/// Presentation coordinator: routes, parse-boundary handoff and notices.
/// Acquisition and image decoder cleanup belong to QrAcquisition.
Future<void> scanQrAndParse(
  BuildContext context,
  AppDependencies app, {
  void Function(String message, bool failed)? onNotice,
  bool Function()? canPublish,
  DateTime Function()? now,
}) async {
  try {
    final acquired = await app.runQrAcquisition((isCurrent) async {
      bool active() => isCurrent() && canPublish?.call() != false;
      DateTime? detectedAt;
      final result = await const QrAcquisition().scan(
        openCamera: () async {
          if (!context.mounted || !active()) return null;
          Completer<bool>? releaseSignal;
          // Cover the adaptive rail too. A tab switch must not tear down
          // the scanner's parent route before the camera acknowledges stop.
          final route = MaterialPageRoute<List<int>>(
            builder: (_) {
              final released = releaseSignal ??= Completer<bool>();
              return QrScanPage(
                onDetected: () => detectedAt = (now ?? DateTime.now)().toUtc(),
                onReleased: released.complete,
              );
            },
          );
          unawaited(Navigator.of(context, rootNavigator: true).push(route));
          // A route popped before its first frame never creates the camera
          // page. Wait through the transition before deciding it never ran.
          final payload = await route.completed;
          final released = releaseSignal;
          if (released == null) return null;
          if (!await released.future) throw StateError('相机未确认关闭');
          return payload;
        },
      );
      if (context.mounted && active()) {
        await _present(
          context,
          app,
          result,
          onNotice,
          active,
          detectedAt: detectedAt,
        );
      }
    });
    if (!acquired &&
        context.mounted &&
        canPublish?.call() != false &&
        app.nfcReleaseFailed) {
      _showNotice(context, 'NFC 尚未关闭，无法启动相机。请重试。', true, onNotice);
    }
  } catch (_) {
    if (context.mounted && canPublish?.call() != false) {
      _showNotice(context, '相机操作未完成，请重试。', true, onNotice);
    }
  }
}

Future<void> importQrFromGalleryAndParse(
  BuildContext context,
  AppDependencies app, {
  void Function(String message, bool failed)? onNotice,
  bool Function()? canPublish,
}) async {
  final acquired = await app.runQrAcquisition((isCurrent) async {
    bool active() => isCurrent() && canPublish?.call() != false;
    if (!context.mounted || !active()) return;
    final result = await const QrAcquisition().gallery();
    if (context.mounted && active()) {
      await _present(context, app, result, onNotice, active);
    }
  });
  if (!acquired &&
      context.mounted &&
      canPublish?.call() != false &&
      app.nfcReleaseFailed) {
    _showNotice(context, 'NFC 尚未关闭，无法打开相册。请重试。', true, onNotice);
  }
}

Future<void> _present(
  BuildContext context,
  AppDependencies app,
  QrAcquisitionResult result,
  void Function(String, bool)? onNotice,
  bool Function() active, {
  DateTime? detectedAt,
}) async {
  final String message;
  final bool failed;
  switch (result) {
    case QrAcquisitionCancelled():
      return;
    case QrAcquisitionFailed():
      message = result.message;
      failed = true;
    case AcquiredQrPayload():
      failed = !app.parseQrBytes(
        result.bytes,
        capturedAt: detectedAt ?? result.receivedAt,
      );
      final saved = await app.qrCheckpointSaved;
      if (!context.mounted || !active()) return;
      if (!saved) {
        _showNotice(context, '已读取新码，但恢复现场更新失败，请重试。', true, onNotice);
        return;
      }
      message = !failed ? '二维码解析成功' : '二维码解析失败，请查看本页读取信息';
  }
  _showNotice(context, message, failed, onNotice);
}

void _showNotice(
  BuildContext context,
  String message,
  bool failed,
  void Function(String, bool)? callback,
) {
  if (callback != null) {
    callback(message, failed);
  } else {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }
}
