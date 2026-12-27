import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:zxing2/qrcode.dart';

/// MLKit 无法识别或不可用时，相册导入使用的纯 Dart 本地解码结果。
class QrDartDecode {
  const QrDartDecode(this.payload);

  /// 二维码原始载荷字节（0x00-0xFF）。
  final List<int> payload;
}

/// 从 RGBA 像素数据解码二维码（同步、纯 Dart，可在后台 isolate 中运行）。
///
/// [rgba] 为每像素 4 字节（依次 R、G、B、A）的预乘透明度像素数据；
/// 返回 null 表示未识别到二维码或入参无效。
QrDartDecode? decodeQrFromRgba(Uint8List rgba, int width, int height) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return null;
  }
  try {
    final pixels = Int32List(width * height);
    var hasTransparency = false;
    for (var i = 0; i < pixels.length; i++) {
      final offset = i * 4;
      if (rgba[offset + 3] != 0xff) hasTransparency = true;
      pixels[i] =
          0xFF000000 |
          (rgba[offset] << 16) |
          (rgba[offset + 1] << 8) |
          rgba[offset + 2];
    }
    Result? decodePixels() {
      final source = RGBLuminanceSource(width, height, pixels);
      return _tryDecode(source) ?? _tryDecode(source.invert());
    }

    var result = decodePixels();
    if (result == null && hasTransparency) {
      // rawRgba is premultiplied. The first pass sees a black background.
      // Composite over white in the same buffer to reveal dark modules.
      for (var i = 0; i < pixels.length; i++) {
        final white = 0xff - rgba[i * 4 + 3];
        pixels[i] += white * 0x010101;
      }
      result = decodePixels();
    }
    if (result == null) return null;

    // ZXing's byteSegments omits numeric and alphanumeric runs. Its text can
    // recode binary bytes, so keep the exact bytes and their segment order.
    final byteSegments = result.resultMetadata[ResultMetadataType.byteSegments];
    if (byteSegments is List<Int8List> && byteSegments.isNotEmpty) {
      return _decodeBinaryPayload(result, byteSegments);
    }
    final text = result.text;
    if (text.isEmpty) return null;
    return QrDartDecode(utf8.encode(text));
  } catch (_) {
    return null;
  }
}

/// Read the segment headers in ZXing's corrected data codewords. Character
/// count widths depend on the QR version (1–9, 10–26, 27–40).
QrDartDecode? _decodeBinaryPayload(Result result, List<Int8List> segments) {
  final words = result.rawBytes;
  final version = result.version;
  if (words == null || version == null) return null;
  final group = version <= 9 ? 0 : (version <= 26 ? 1 : 2);
  var offset = 0;
  int read(int width) {
    var value = 0;
    for (var i = 0; i < width; i++, offset++) {
      value = (value << 1) | ((words[offset ~/ 8] >> (7 - offset % 8)) & 1);
    }
    return value;
  }

  const alphabet = r'0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:';
  final bytes = <int>[];
  var segmentIndex = 0;
  while (offset + 4 <= words.length * 8) {
    final mode = read(4);
    if (mode == 0) break;
    switch (mode) {
      case 1: // Numeric
        var count = read(10 + 2 * group);
        while (count > 0) {
          final digits = count >= 3 ? 3 : count;
          final value = read(3 * digits + 1);
          bytes.addAll(value.toString().padLeft(digits, '0').codeUnits);
          count -= digits;
        }
      case 2: // Alphanumeric
        var count = read(9 + 2 * group);
        while (count >= 2) {
          final pair = read(11);
          bytes.add(alphabet.codeUnitAt(pair ~/ 45));
          bytes.add(alphabet.codeUnitAt(pair % 45));
          count -= 2;
        }
        if (count == 1) bytes.add(alphabet.codeUnitAt(read(6)));
      case 4: // Byte, already decoded losslessly by ZXing
        final length = read(group == 0 ? 8 : 16);
        final segment = segments[segmentIndex++];
        if (length != segment.length) return null;
        offset += length * 8;
        bytes.addAll(Uint8List.sublistView(segment));
      case 5: // FNC1 first or second position, as decoded by ZXing.
      case 9:
        // The marker does not contribute any bytes to binary segments.
        continue;
      case 7: // ECI changes text interpretation, never the raw bytes.
        final lead = read(8);
        if (lead >= 0x80) offset += lead < 0xc0 ? 8 : 16;
      default:
        // Do not present a partial code as the original payload.
        return null;
    }
  }
  return segmentIndex == segments.length && bytes.isNotEmpty
      ? QrDartDecode(bytes)
      : null;
}

Result? _tryDecode(LuminanceSource source) {
  try {
    return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)));
  } catch (_) {
    return null;
  }
}

/// 从图片文件解码二维码：主 isolate 将图片解码为 RGBA 像素，随后在后台
/// isolate 执行 ZXing 解码，避免阻塞 UI。
///
/// 返回二维码原始载荷字节；未识别到二维码或图片无法读取时返回 null。
Future<List<int>?> decodeQrFromImageFile(String path) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    final fileBytes = await File(path).readAsBytes();
    buffer = await ui.ImmutableBuffer.fromUint8List(fileBytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);

    var targetWidth = descriptor.width;
    var targetHeight = descriptor.height;
    const maxSide = 1800;
    final longest = targetWidth > targetHeight ? targetWidth : targetHeight;
    if (longest > maxSide) {
      final scale = maxSide / longest;
      targetWidth = (targetWidth * scale).round();
      targetHeight = (targetHeight * scale).round();
    }

    codec = await descriptor.instantiateCodec(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);

    if (byteData == null) return null;
    final rgba = Uint8List.fromList(
      byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      ),
    );
    final decode = await Isolate.run(
      () => decodeQrFromRgba(rgba, targetWidth, targetHeight),
    );
    return decode?.payload;
  } catch (_) {
    return null;
  } finally {
    // 无论成功或中途抛异常，均已创建的原生资源必须全部释放，避免泄漏
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
