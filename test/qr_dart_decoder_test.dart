import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:qr/qr.dart';
import 'package:transit_card_analyzer/features/qr/data/qr_dart_decoder.dart';
import 'package:transit_card_analyzer/protocols/transit/qr/jt_t1179_qr_parser.dart';
import 'package:zxing2/qrcode.dart' as zxing;

import 'support/jt_t1179_sample.dart';

void main() {
  group('decodeQrFromRgba', () {
    test('可识别二维码并还原原始字节', () {
      const text = 'TrafArch-qr-dart-fallback-2026';
      final image = _renderQr(text);
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded, isNotNull);
      expect(decoded!.payload, utf8.encode(text));
    });

    test('二进制载荷保留零字节和高位字节，不包含 QR 模式和填充码字', () {
      final payload = Uint8List.fromList([0, 0x80, 0xFF, 0x54, 0, 0x7F]);
      final image = _renderPayload(QrPayload.fromTypedData(payload));
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, [0, 0x80, 0xFF, 0x54, 0, 0x7F]);
    });

    for (final whiteInk in [false, true]) {
      test('透明底${whiteInk ? '白' : '黑'}色乘车码保留完整二进制载荷', () {
        final raw = Uint8List.fromList(sampleQr());
        final image = _renderPayload(QrPayload.fromTypedData(raw));
        final rgba = image.rgba;
        for (var i = 0; i < rgba.length; i += 4) {
          final ink = rgba[i] == 0;
          // Flutter rawRgba premultiplies RGB by alpha, so the transparent
          // background is black even when the image is shown on white.
          rgba[i] = rgba[i + 1] = rgba[i + 2] = ink && whiteInk ? 255 : 0;
          rgba[i + 3] = ink ? 255 : 0;
        }
        final decoded = decodeQrFromRgba(rgba, image.side, image.side);
        expect(decoded?.payload, raw);
      });
    }

    test('FNC1 标识后的完整二进制乘车码保留全部字节', () {
      final raw = sampleQr();
      final qr = zxing.Encoder.encode(
        latin1.decode(raw),
        zxing.ErrorCorrectionLevel.l,
        hints: zxing.EncodeHints()..put(zxing.EncodeHintType.gs1Format, true),
      );
      final matrix = qr.matrix!;
      final image = _renderModules(
        matrix.width,
        (row, col) => matrix.get(col, row) == 1,
      );
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, raw);
      expect(
        JtT1179QrParser.parse(decoded!.payload).singleConsumptionLimitFen,
        2000,
      );
    });

    test('多个 byte 段按原顺序拼接', () {
      final payload = QrPayload()
        ..addTypedData(Uint8List.fromList([0x80, 0, 0xFF]))
        ..addTypedData(Uint8List.fromList([1, 2, 3]));
      final image = _renderPayload(payload);
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, [0x80, 0, 0xFF, 1, 2, 3]);
    });

    test('相册解码混合模式乘车码保留二进制段之间的账号和机构码', () {
      final raw = sampleQr();
      final payload = QrPayload()
        ..addTypedData(Uint8List.fromList(raw.sublist(0, 136)))
        ..addNumeric('1380013800')
        ..addAlphaNumeric('SHMLUNIO')
        ..addTypedData(Uint8List.fromList(raw.sublist(154)));
      final image = _renderPayload(payload);
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, raw);
      final code = JtT1179QrParser.parse(decoded!.payload);
      expect(code.userAccountNumberText, '1380013800');
      expect(code.issuerCodeText, 'SHML');
      expect(code.platformCodeText, 'UNIO');
    });

    test('相册解码保留前后数字段、奇数字母段和高位字节', () {
      final payload = QrPayload()
        ..addNumeric('00123')
        ..addECI(QrEciValue.iso8859_1)
        ..addTypedData(Uint8List.fromList([0x80, 0, 0xff]))
        ..addAlphaNumeric('Q:R')
        ..addNumeric('0007');
      final image = _renderPayload(payload);
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, [
        ...'00123'.codeUnits,
        0x80,
        0,
        0xff,
        ...'Q:R0007'.codeUnits,
      ]);
    });

    test('大版本二维码的数字段和字母数字段按对应长度读取', () {
      final raw = Uint8List(1510)..fillRange(0, 1510, 0x90);
      final payload = QrPayload()
        ..addTypedData(raw)
        ..addNumeric('001')
        ..addAlphaNumeric('QR');
      final image = _renderPayload(payload, scale: 5);
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, [...raw, ...'001QR'.codeUnits]);
    });

    test('纯数字模式使用解码文本恢复载荷', () {
      final image = _renderPayload(QrPayload()..addNumeric('001234567890'));
      final decoded = decodeQrFromRgba(image.rgba, image.side, image.side);
      expect(decoded?.payload, utf8.encode('001234567890'));
    });

    test('纯色图片返回 null', () {
      const side = 200;
      final rgba = Uint8List(side * side * 4)
        ..fillRange(0, side * side * 4, 0xFF);
      expect(decodeQrFromRgba(rgba, side, side), isNull);
    });

    test('入参无效返回 null', () {
      expect(decodeQrFromRgba(Uint8List(0), 0, 0), isNull);
      expect(decodeQrFromRgba(Uint8List(4), 10, 10), isNull);
    });
  });
}

/// 将二维码渲染为 RGBA 像素：每模块 [scale] 像素，四周 [quietZone] 模块静区。
({Uint8List rgba, int side}) _renderQr(
  String text, {
  int scale = 8,
  int quietZone = 4,
}) => _renderPayload(
  QrPayload.fromString(text),
  scale: scale,
  quietZone: quietZone,
);

({Uint8List rgba, int side}) _renderPayload(
  QrPayload payload, {
  int scale = 8,
  int quietZone = 4,
}) {
  final qrImage = QrImage(
    QrCode(payload: payload, errorCorrectLevel: QrErrorCorrectLevel.low),
  );
  return _renderModules(
    qrImage.moduleCount,
    qrImage.isDark,
    scale: scale,
    quietZone: quietZone,
  );
}

({Uint8List rgba, int side}) _renderModules(
  int modules,
  bool Function(int row, int col) isDark, {
  int scale = 8,
  int quietZone = 4,
}) {
  final side = (modules + quietZone * 2) * scale;
  final rgba = Uint8List(side * side * 4);
  for (var i = 0; i < rgba.length; i += 4) {
    rgba[i] = 0xFF;
    rgba[i + 1] = 0xFF;
    rgba[i + 2] = 0xFF;
    rgba[i + 3] = 0xFF;
  }
  for (var row = 0; row < modules; row++) {
    for (var col = 0; col < modules; col++) {
      if (!isDark(row, col)) continue;
      final startX = (col + quietZone) * scale;
      final startY = (row + quietZone) * scale;
      for (var dy = 0; dy < scale; dy++) {
        var offset = ((startY + dy) * side + startX) * 4;
        for (var dx = 0; dx < scale; dx++) {
          rgba[offset] = 0;
          rgba[offset + 1] = 0;
          rgba[offset + 2] = 0;
          offset += 4;
        }
      }
    }
  }
  return (rgba: rgba, side: side);
}
