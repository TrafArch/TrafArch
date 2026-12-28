import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? reply;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls.clear();
    reply = null;
    messenger.setMockMethodCallHandler(DynamicColorPlugin.channel, (
      call,
    ) async {
      calls.add(call);
      if (reply case final PlatformException error) throw error;
      return reply;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(DynamicColorPlugin.channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('一次系统请求按原顺序选择三个独立的不透明强调色', () async {
    // Android IntArray 由 StandardMessageCodec 解码为有符号的 Int32List。
    final colors = Int32List(65)
      ..[4] = 0xff398151
      ..[8] = 0xffad3012
      ..[13 + 4] = 0xfe770088
      ..[13 + 8] = 0xff245999
      ..[26 + 7] = 0xffcc7799
      ..[39 + 4] = 0xff123456
      ..[52 + 4] = 0xff456789;
    expect(colors[4], isNegative);
    reply = colors;
    expect(await readGallerySystemMonet(), (
      primary: const Color(0xff398151),
      secondary: const Color(0xff245999),
      tertiary: const Color(0xffcc7799),
    ));
    expect(calls.single.method, DynamicColorPlugin.methodName);
    expect(calls.single.arguments, isNull);
  });

  test('逐阶缺色与现有插件色板选择结果一致，缺少主色不借用其他色组', () async {
    final tones = TonalPalette.commonTones;
    const order = [40, 80, 60, 30, 50, 70];
    for (var i = 0; i <= order.length; i++) {
      final colors = Int32List(65);
      for (var band = 0; band < 5; band++) {
        for (final (index, tone) in tones.indexed) {
          final rank = order.indexOf(tone);
          final skip = (i + band) % (order.length + 1);
          final opaque = rank < 0 || rank >= skip;
          colors[band * tones.length + index] =
              (opaque ? 0xff000000 : 0x7f000000) |
              0x010203 |
              (band << 16) |
              (tone << 8);
        }
      }
      reply = colors;
      final reference = (await DynamicColorPlugin.getCorePalette())!;
      final expected = galleryMonetColors(
        reference.primary,
        reference.secondary,
        reference.tertiary,
      );
      expect(await readGallerySystemMonet(), expected, reason: 'skip=$i');
      if (i == order.length) expect(expected, isNull);
    }
    expect(calls, hasLength((order.length + 1) * 2));
  });

  test('异常、缺失、非法长度及无效主色均回退，下一次读取仍可恢复', () async {
    for (final input in [
      null,
      PlatformException(code: 'unsupported'),
      'invalid',
      Int32List(64)..[4] = 0xff112233,
      Int32List(66)..[4] = 0xff112233,
      Int32List(65)..[13 + 4] = 0xff778899,
    ]) {
      reply = input;
      expect(await readGallerySystemMonet(), isNull);
    }
    reply = Int32List(65)..[4] = 0xff112233;
    expect(await readGallerySystemMonet(), (
      primary: const Color(0xff112233),
      secondary: null,
      tertiary: null,
    ));
  });

  test('非 Android 平台不发起系统取色请求', () async {
    for (final platform in TargetPlatform.values) {
      if (platform == TargetPlatform.android) continue;
      debugDefaultTargetPlatformOverride = platform;
      expect(await readGallerySystemMonet(), isNull);
    }
    expect(calls, isEmpty);
  });
}
