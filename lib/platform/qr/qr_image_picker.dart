import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 原生相册选图通道（Android 侧见 MainActivity：transit_card_analyzer/qr_image）。
///
/// 使用系统照片选择器 / 文件选择器选择图片，无需申请存储权限；
/// 所选图片由原生侧复制到应用私有缓存目录后回传绝对路径。
const MethodChannel qrImagePickerChannel = MethodChannel(
  'transit_card_analyzer/qr_image',
);

/// 打开系统相册选择一张二维码图片。
///
/// 返回原生侧缓存后的图片绝对路径；用户取消时返回 null。
/// 调用方读取结束后在 finally 中调用 [releasePickedImage] 释放私有副本。
/// 等待 5 分钟未收到结果（如 Activity 被系统回收导致回调丢失）时抛出
/// TimeoutException，调用方可据此恢复界面状态。
Future<String?> pickQrImageFromGallery({int? maxBytes}) {
  const limit = Duration(minutes: 5);
  final pending = qrImagePickerChannel.invokeMethod<String>(
    'pickImage',
    maxBytes == null ? null : {'maxBytes': maxBytes},
  );
  return pending.timeout(
    limit,
    onTimeout: () {
      // Neither caller will receive a path after the timeout. A late native
      // success still owns one private copy, and a late error owns nothing.
      unawaited(pending.then<void>(releasePickedImage, onError: (Object _) {}));
      throw TimeoutException('相册选择超时', limit);
    },
  );
}

/// Provider exceptions can contain local paths or content URIs. Only expose
/// the action the user can take, for both the QR and card face pickers.
String imagePickerFailureMessage(Object error, {int? maxMiB}) =>
    switch (error) {
      TimeoutException() ||
      PlatformException(code: 'PICK_TIMEOUT') => '相册选择超时，请重试',
      MissingPluginException() => '当前平台不支持系统相册，请在 Android 上选择图片',
      PlatformException(code: 'PICKER_UNAVAILABLE') => '未找到可用的相册或文件选择器',
      PlatformException(code: 'PICK_IN_PROGRESS') => '上一次选图尚未结束，请先完成或取消选择',
      PlatformException(code: 'PICK_CANCELLED') => '相册选择已中断，请重试',
      PlatformException(code: 'IMAGE_READ_BUSY') => '图片读取繁忙，请稍后重试',
      PlatformException(code: 'IMAGE_TOO_LARGE') =>
        maxMiB == null ? '图片过大，请选择较小的图片' : '图片过大，请选择不超过 $maxMiB MiB 的图片',
      _ => '无法读取所选图片，请选择其他图片重试',
    };

/// Only the single private copy created by Android's QrImageHandler is ours.
Future<void> releasePickedImage(String? path) async {
  if (path == null) return;
  try {
    final name = path.split(Platform.pathSeparator).last;
    if (!RegExp(r'^picked_\d+\.img$').hasMatch(name)) return;
    final root = await getTemporaryDirectory();
    final copy = File.fromUri(root.uri.resolve('qr_picked/$name'));
    if (copy.path != path) return;
    if (await FileSystemEntity.type(copy.parent.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return;
    }
    await copy.delete();
  } catch (_) {
    // The OS or the next selection can also evict the cache. Keep the result.
  }
}
