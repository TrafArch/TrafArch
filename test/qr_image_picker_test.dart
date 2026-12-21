import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:transit_card_analyzer/features/qr/application/qr_acquisition.dart';
import 'package:transit_card_analyzer/platform/qr/qr_image_picker.dart';

import 'support/picked_image_fixture.dart';

class _ImageDecoder extends MobileScannerPlatform {
  _ImageDecoder(this.result);
  final String? result;
  bool hadFile = false;
  DateTime? disposedAt;

  @override
  Future<BarcodeCapture?> analyzeImage(
    String path, {
    List<BarcodeFormat> formats = const <BarcodeFormat>[],
  }) async {
    hadFile = File(path).existsSync();
    if (result == null) return null;
    return BarcodeCapture(barcodes: [Barcode(rawValue: result)]);
  }

  @override
  Future<void> dispose() async => disposedAt = DateTime.now().toUtc();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(qrImagePickerChannel, null);
  });

  for (final success in [true, false]) {
    test('相册识别结束只清理本次私有缓存副本（识别成功 $success）', () async {
      final cache = pickedImageCache();
      final current = File.fromUri(cache.uri.resolve('picked_123.img'))
        ..writeAsBytesSync([1, 2, 3]);
      final other = File.fromUri(cache.uri.resolve('picked_124.img'))
        ..writeAsBytesSync([4, 5, 6]);
      final original = File.fromUri(cache.parent.uri.resolve('picked_123.img'))
        ..writeAsBytesSync([7, 8, 9]);
      final previous = MobileScannerPlatform.instance;
      final scanner = _ImageDecoder(success ? 'abc' : null);
      MobileScannerPlatform.instance = scanner;
      addTearDown(() => MobileScannerPlatform.instance = previous);
      messenger.setMockMethodCallHandler(
        qrImagePickerChannel,
        (_) async => current.path,
      );

      final result = await const QrAcquisition().gallery();
      expect(scanner.hadFile, isTrue);
      if (success) {
        expect((result as AcquiredQrPayload).bytes, [97, 98, 99]);
        expect(result.receivedAt.isAfter(scanner.disposedAt!), isFalse);
      } else {
        expect(result, isA<QrAcquisitionFailed>());
      }
      expect(current.existsSync(), isFalse);
      expect(other.readAsBytesSync(), [4, 5, 6]);

      messenger.setMockMethodCallHandler(
        qrImagePickerChannel,
        (_) async => original.path,
      );
      await const QrAcquisition().gallery();
      expect(original.readAsBytesSync(), [7, 8, 9]);
    });
  }

  Future<String?> timedOutPick() => runZoned(
    () => pickQrImageFromGallery(),
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, duration, callback) => parent.createTimer(
        zone,
        duration == const Duration(minutes: 5) ? Duration.zero : duration,
        callback,
      ),
    ),
  );

  test('相册已超时，迟到的图片只清除本次私有副本', () async {
    final cache = pickedImageCache();
    final lateImage = File.fromUri(cache.uri.resolve('picked_7.img'));
    final other = File.fromUri(cache.uri.resolve('picked_8.img'))
      ..writeAsBytesSync([4, 5, 6]);
    final original = File.fromUri(cache.parent.uri.resolve('picked_7.img'))
      ..writeAsBytesSync([7, 8, 9]);
    final result = Completer<String?>();
    messenger.setMockMethodCallHandler(
      qrImagePickerChannel,
      (_) => result.future,
    );
    await expectLater(timedOutPick(), throwsA(isA<TimeoutException>()));

    await lateImage.writeAsBytes([1, 2, 3]);
    result.complete(lateImage.path);
    for (var i = 0; i < 100 && await lateImage.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(await lateImage.exists(), isFalse);
    expect(await other.readAsBytes(), [4, 5, 6]);
    expect(await original.readAsBytes(), [7, 8, 9]);
  });

  test('相册超时后迟到的原生失败不会中断下一次选图', () async {
    final result = Completer<String?>();
    messenger.setMockMethodCallHandler(
      qrImagePickerChannel,
      (_) => result.future,
    );
    await expectLater(timedOutPick(), throwsA(isA<TimeoutException>()));
    result.completeError(PlatformException(code: 'PICK_CANCELLED'));
    messenger.setMockMethodCallHandler(qrImagePickerChannel, (_) async => null);
    expect(await pickQrImageFromGallery(), isNull);
  });

  test('成功选择：返回原生回传的图片绝对路径', () async {
    messenger.setMockMethodCallHandler(qrImagePickerChannel, (call) async {
      expect(call.method, 'pickImage');
      return '/data/user/0/com.kajolno.TrafArch/cache/qr_picked/picked_1.img';
    });

    final path = await pickQrImageFromGallery();

    expect(
      path,
      '/data/user/0/com.kajolno.TrafArch/cache/qr_picked/picked_1.img',
    );
  });

  test('用户取消：返回 null', () async {
    messenger.setMockMethodCallHandler(qrImagePickerChannel, (call) async {
      return null;
    });

    expect(await pickQrImageFromGallery(), isNull);
  });

  for (final entry in const {
    'PICK_TIMEOUT': '相册选择超时，请重试',
    'PICKER_UNAVAILABLE': '未找到可用的相册或文件选择器',
    'PICK_IN_PROGRESS': '上一次选图尚未结束，请先完成或取消选择',
    'PICK_CANCELLED': '相册选择已中断，请重试',
    'IMAGE_READ_BUSY': '图片读取繁忙，请稍后重试',
    'IMAGE_TOO_LARGE': '图片过大，请选择较小的图片',
    'IMAGE_READ_FAILED': '无法读取所选图片，请选择其他图片重试',
    'other': '无法读取所选图片，请选择其他图片重试',
  }.entries) {
    test('相册导入错误给出操作提示且不展示原始路径 ${entry.key}', () async {
      messenger.setMockMethodCallHandler(qrImagePickerChannel, (call) async {
        throw PlatformException(
          code: entry.key,
          message: 'content://photos/private/test.jpg',
          details: '/private/local.jpg',
        );
      });
      final result = await const QrAcquisition().gallery();
      expect((result as QrAcquisitionFailed).message, entry.value);
    });
  }

  test('相册通道不可用时说明平台限制', () async {
    final result = await const QrAcquisition().gallery();
    expect(
      (result as QrAcquisitionFailed).message,
      '当前平台不支持系统相册，请在 Android 上选择图片',
    );
  });

  test('原生读取失败：PlatformException 向上传播', () async {
    messenger.setMockMethodCallHandler(qrImagePickerChannel, (call) async {
      throw PlatformException(code: 'IMAGE_READ_FAILED', message: '无法打开所选图片');
    });

    await expectLater(
      pickQrImageFromGallery(),
      throwsA(isA<PlatformException>()),
    );
  });
}
