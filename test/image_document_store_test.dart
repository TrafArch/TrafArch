import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/storage/image_document_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const store = MethodChannelImageDocumentStore();
  const channel = MethodChannel('transit_card_analyzer/archive_documents');

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('另存为 PNG 使用专用方法并保留字节', () async {
    MethodCall? received;
    messenger.setMockMethodCallHandler(channel, (call) async {
      received = call;
      return 'TrafArch-2026-Day.png';
    });
    final bytes = Uint8List.fromList([137, 80, 78, 71]);
    final saved = await store.savePng('TrafArch-2026-Day.png', bytes);
    expect(saved, 'TrafArch-2026-Day.png');
    expect(received?.method, 'savePng');
    expect(received?.arguments['fileName'], 'TrafArch-2026-Day.png');
    expect(received?.arguments['bytes'], bytes);
  });

  test('分享只传递文件名和原始 PNG，拒绝无效输入', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    const name = 'TrafArch-2026-Day.png';
    final bytes = Uint8List.fromList([137, 80, 78, 71]);
    await store.sharePng(name, bytes);
    await expectLater(store.sharePng('x.json', bytes), throwsArgumentError);
    await expectLater(
      store.sharePng(name, Uint8List(0)),
      throwsA(isA<PlatformException>()),
    );
    expect(calls.single.method, 'sharePng');
    expect(calls.single.arguments, {'fileName': name, 'bytes': bytes});
  });

  test('用户取消保存返回 null', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(
      await store.savePng('TrafArch-2026-Night.png', Uint8List.fromList([1])),
      isNull,
    );
  });

  test('非法 PNG 文件名在调用平台前拒绝', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return 'x.png';
    });
    await expectLater(
      store.savePng('archive.json', Uint8List.fromList([1])),
      throwsArgumentError,
    );
    expect(calls, 0);
  });
}
