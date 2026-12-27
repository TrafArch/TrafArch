import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/qr/presentation/qr_acquire.dart';
import 'package:transit_card_analyzer/features/qr/presentation/qr_scan_page.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/qr/jt_t1179_qr_parser.dart';

import 'support/jt_t1179_sample.dart';
import 'support/test_database.dart';

void main() {
  testWidgets('扫码页首帧前返回仍会释放获取入口，可以重新扫码', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    final app = AppDependencies(
      database: testDatabase(),
      memoryPlatform: NoopMemoryPlatform(),
      bundle: MissingTestAssets(),
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final navigator = Navigator.of(context);
    final first = scanQrAndParse(context, app);
    await tester.idle();
    expect(navigator.canPop(), isTrue);
    expect(find.byType(QrScanPage), findsNothing);
    // No PopScope exists yet. Drive the pop directly because Flutter's
    // debug-only willPop assertion requires a mounted ModalScope.
    navigator.pop();
    await tester.pumpAndSettle();
    expect(camera.starts, 0);
    expect(find.byType(QrScanPage), findsNothing);
    expect(app.qrAcquiring, isFalse);
    await first;
    final second = scanQrAndParse(context, app);
    await tester.pumpAndSettle();
    expect(camera.starts, 1);
    final disposing = camera.disposing = Completer<void>();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(camera.stops, 1);
    expect(find.byType(QrScanPage), findsNothing);
    expect(app.qrAcquiring, isTrue);
    disposing.complete();
    await tester.pumpAndSettle();
    expect(app.qrAcquiring, isFalse);
    await second;
  });

  testWidgets('拒绝相机权限后回到前台只显示授权提示，点重试才再次申请', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final frames = StreamController<BarcodeCapture?>.broadcast();
    addTearDown(frames.close);
    final camera = _Camera()..barcodesStream = frames.stream;
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(const MaterialApp(home: QrScanPage()));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    camera.starting.completeError(
      const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
        errorDetails: MobileScannerErrorDetails(
          message: 'Camera access denied in /data/user/0/private',
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(camera.starts, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(camera.starts, 1);
    expect(find.textContaining('/data/user'), findsNothing);
    expect(find.textContaining('MobileScannerException'), findsNothing);
    expect(find.textContaining('相机权限'), findsOneWidget);
    expect(frames.hasListener, isFalse);
    expect(camera.stops, 0);
    await tester.tap(find.text('重试相机'));
    await tester.pumpAndSettle();
    expect(camera.starts, 2);
    expect(find.text('重试相机'), findsNothing);
    expect(frames.hasListener, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(frames.hasListener, isFalse);
  });

  testWidgets('相机绑定失败未返回预览纹理时，先释放原生资源再重试', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _FailedBindingCamera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(const MaterialApp(home: QrScanPage()));
    await tester.pump();
    camera.starting.completeError(
      const MobileScannerException(
        errorCode: MobileScannerErrorCode.unsupported,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('没有可用的扫码相机'), findsOneWidget);
    await tester.tap(find.text('重试相机'));
    await tester.pumpAndSettle();
    expect(find.text('重试相机'), findsNothing);
    expect(camera.stops, 1);
    expect(camera.starts, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(camera.stops, 2);
  });

  testWidgets('相机启动抛出平台异常时仍可重试并识别新画面', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final frames = StreamController<BarcodeCapture?>.broadcast();
    addTearDown(frames.close);
    final camera = _Camera()..barcodesStream = frames.stream;
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final result = navigator.push<List<int>>(
      MaterialPageRoute(builder: (_) => const QrScanPage()),
    );
    await tester.pumpAndSettle();
    camera.starting.completeError(
      PlatformException(code: 'START', message: 'content://private'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('content://private'), findsNothing);
    expect(find.textContaining('相机暂时不可用'), findsOneWidget);
    await tester.tap(find.text('重试相机'));
    await tester.pumpAndSettle();
    expect(camera.starts, 2);
    expect(find.text('重试相机'), findsNothing);
    frames.add(const BarcodeCapture(barcodes: [Barcode(rawValue: 'fresh')]));
    await tester.pumpAndSettle();
    expect(await result, 'fresh'.codeUnits);
    expect(camera.stops, 1);
    expect(frames.hasListener, isFalse);
  });

  testWidgets('相机暂停异常不显示原始错误，重新回到前台仍可扫码', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(const MaterialApp(home: QrScanPage()));
    await tester.pumpAndSettle();
    final stop = camera.stopping = Completer<void>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    stop.completeError(
      PlatformException(code: 'STOP', message: 'content://private'),
    );
    await tester.pumpAndSettle();
    final exposesError = find
        .textContaining('content://private')
        .evaluate()
        .isNotEmpty;
    final canRetry = find.text('重试相机').evaluate().isNotEmpty;
    camera.stopping = null;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(exposesError, isFalse);
    expect(canRetry, isTrue);
    expect(camera.starts, 2);
    expect(find.text('重试相机'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('相机初始化前禁用闪光灯，就绪后才允许操作', (t) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await t.pumpWidget(const MaterialApp(home: QrScanPage()));
    await t.pump();
    final button = find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == '闪光灯',
    );
    expect(t.widget<IconButton>(button).onPressed, isNull);
    camera.starting.complete(_Camera.attributes);
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(button).onPressed, isNotNull);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });
  testWidgets('浅色主题进入黑色扫码页后导航图标变白，返回后恢复', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.dark.copyWith(
            systemNavigationBarIconBrightness: Brightness.dark,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const QrScanPage()),
                ),
                child: const Text('扫码'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Map<dynamic, dynamic> style() =>
        calls
                .lastWhere(
                  (call) =>
                      call.method == 'SystemChrome.setSystemUIOverlayStyle',
                )
                .arguments
            as Map<dynamic, dynamic>;
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
    await tester.tap(find.text('扫码'));
    await tester.pumpAndSettle();
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.light');
    expect(style()['statusBarIconBrightness'], 'Brightness.light');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('扫码页在失去焦点时挂载，回到前台后才启动相机', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpWidget(const MaterialApp(home: QrScanPage()));
    await tester.pump();
    final startsBeforeResume = camera.starts;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(startsBeforeResume, 0);
    expect(camera.starts, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('相机画面识别异常时提示相册导入，后续正常帧仍可识别', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final frames = StreamController<BarcodeCapture?>.broadcast();
    addTearDown(frames.close);
    final camera = _Camera()
      ..starting.complete(_Camera.attributes)
      ..barcodesStream = frames.stream;
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final result = navigator.push<List<int>>(
      MaterialPageRoute(builder: (_) => const QrScanPage()),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      frames.addError(const MobileScannerBarcodeException('content://private'));
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('从相册导入'), findsOneWidget);
    expect(find.textContaining('content://private'), findsNothing);
    expect(find.byType(QrScanPage), findsOneWidget);
    expect(camera.stops, 0);
    final bytes = sampleQr();
    frames.add(
      BarcodeCapture(
        barcodes: [Barcode(rawValue: String.fromCharCodes(bytes))],
      ),
    );
    await tester.pumpAndSettle();
    expect(await result, bytes);
    expect(camera.stops, 1);
  });

  testWidgets('扫码失去焦点后忽略迟到的识别结果，恢复后可读取新码', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final result = navigator.push<List<int>>(
      MaterialPageRoute(builder: (_) => const QrScanPage()),
    );
    await tester.pumpAndSettle();
    void detect(String value) {
      final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
      scanner.onDetect!(BarcodeCapture(barcodes: [Barcode(rawValue: value)]));
    }

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    detect('late');
    tester
        .widget<MobileScanner>(find.byType(MobileScanner))
        .onDetectError(
          const MobileScannerBarcodeException('late'),
          StackTrace.current,
        );
    await tester.pumpAndSettle();
    expect(find.textContaining('从相册导入'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(QrScanPage), findsOneWidget);
    expect(camera.starts, 2);
    detect('fresh');
    await tester.pumpAndSettle();
    expect(await result, 'fresh'.codeUnits);
    expect(camera.stops, 2);
  });

  for (final sameFrame in [false, true]) {
    testWidgets('快速回前台只接收新一轮扫码结果，同帧切换=$sameFrame', (tester) async {
      final previous = MobileScannerPlatform.instance;
      final camera = _Camera()..starting.complete(_Camera.attributes);
      MobileScannerPlatform.instance = camera;
      addTearDown(() => MobileScannerPlatform.instance = previous);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      var detections = 0;
      final result = navigator.push<List<int>>(
        MaterialPageRoute(
          builder: (_) => QrScanPage(onDetected: () => detections++),
        ),
      );
      await tester.pumpAndSettle();
      void detect(String value) {
        final scanner = tester.widget<MobileScanner>(
          find.byType(MobileScanner),
        );
        scanner.onDetect!(BarcodeCapture(barcodes: [Barcode(rawValue: value)]));
      }

      final stop = camera.stopping = Completer<void>();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      if (!sameFrame) await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      detect('late');
      await tester.pump();
      final beforeRelease = detections;
      stop.complete();
      await tester.pumpAndSettle();
      expect(beforeRelease, 0);
      expect(camera.starts, 2);
      expect(find.byType(QrScanPage), findsOneWidget);
      detect('fresh');
      await tester.pumpAndSettle();
      expect(await result, 'fresh'.codeUnits);
      expect(detections, 1);
      expect(camera.stops, 2);
    });
  }

  testWidgets('扫码前后台快速切换和权限启动中暂停均恢复相机', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(const MaterialApp(home: QrScanPage()));
    await tester.pump();
    expect(camera.starts, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    camera.starting.complete(_Camera.attributes);
    await tester.pump();
    await tester.pump();
    expect(camera.stops, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.starts, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(MobileScanner), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pump();
  });

  testWidgets('相机关闭失败后重试，获取时间保留首次成功识别时刻', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    final app = AppDependencies(
      database: testDatabase(),
      memoryPlatform: NoopMemoryPlatform(),
      bundle: MissingTestAssets(),
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    bool? parseFailed;
    final clock = tester.binding.clock;
    final result = scanQrAndParse(
      tester.element(find.byType(Scaffold)),
      app,
      onNotice: (_, failed) => parseFailed = failed,
      now: clock.now,
    );
    await tester.pumpAndSettle();
    final stop = camera.stopping = Completer<void>();
    final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
    final start = clock.now().toUtc();
    final bytes = sampleQr(generated: start, validitySeconds: 3);
    scanner.onDetect!(
      BarcodeCapture(
        barcodes: [Barcode(rawValue: String.fromCharCodes(bytes))],
      ),
    );
    await tester.pump();
    expect(app.qr.qrRaw, isNull);
    stop.completeError(StateError('close failed'));
    await tester.pumpAndSettle();
    expect(app.qr.qrRaw, isNull);
    camera.stopping = null;
    await tester.pump(const Duration(seconds: 6));
    await tester.tap(find.text('重试相机'));
    await tester.pumpAndSettle();
    expect(find.byType(QrScanPage), findsNothing);
    expect(app.qrAcquiring, isFalse);
    await result;
    expect(parseFailed, isFalse);
    expect(app.qr.qrRaw, bytes);
    final captured = app.qr.capturedAt!;
    expect(captured, start);
    expect(app.qr.qrData!.validityAt(captured), QrValidity.valid);
    expect(app.qr.qrData!.validityAt(clock.now()), QrValidity.expired);
  });

  testWidgets('宽屏扫码期间侧栏不能绕过相机关闭确认和失败重试', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 800);
    addTearDown(tester.view.reset);
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    final app = AppDependencies(
      database: testDatabase(),
      memoryPlatform: NoopMemoryPlatform(),
      bundle: MissingTestAssets(),
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.pumpWidget(GalleryApp(liveApp: app));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('扫码'));
    await tester.pumpAndSettle();
    final cards = find.byKey(const ValueKey('nav-cards')).hitTestable();
    expect(cards, findsOneWidget);
    await tester.tap(find.text('扫描二维码'));
    await tester.pumpAndSettle();
    expect(camera.starts, 1);
    final stop = camera.stopping = Completer<void>();
    if (cards.evaluate().isNotEmpty) {
      await tester.tap(cards);
      await tester.pumpAndSettle();
    }
    expect(find.byType(QrScanPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(camera.stops, 1);
    expect(app.qrAcquiring, isTrue);
    stop.completeError(StateError('close failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('相机尚未确认关闭'), findsOneWidget);
    expect(cards, findsNothing);
    camera.stopping = null;
    await tester.tap(find.text('重试相机'));
    await tester.pumpAndSettle();
    expect(app.qrAcquiring, isFalse);
    expect(find.text('乘车码解析'), findsOneWidget);
    expect(cards, findsOneWidget);
    await tester.tap(cards);
    await tester.pumpAndSettle();
    expect(find.text('乘车码解析'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('扫码返回等待相机关闭，失败留在原页并可重试', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera()..starting.complete(_Camera.attributes);
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    bool? released;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<List<int>>(
                MaterialPageRoute(
                  builder: (_) =>
                      QrScanPage(onReleased: (value) => released = value),
                ),
              ),
              child: const Text('扫码'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('扫码'));
    await tester.pumpAndSettle();
    expect(camera.starts, 1);
    final stop = camera.stopping = Completer<void>();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(camera.stops, 1);
    expect(released, isNull);
    expect(find.byType(QrScanPage), findsOneWidget);

    stop.completeError(StateError('close failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('相机尚未确认关闭'), findsOneWidget);
    expect(find.byType(QrScanPage), findsOneWidget);
    expect(released, isNull);
    camera.stopping = null;
    await tester.tap(find.text('重试相机'));
    await tester.pumpAndSettle();
    expect(camera.stops, 2);
    expect(released, isTrue);
    expect(find.byType(QrScanPage), findsNothing);
  });

  testWidgets('相机权限启动尚未完成时返回，等待启动与关闭后才离开', (tester) async {
    final previous = MobileScannerPlatform.instance;
    final camera = _Camera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<List<int>>(
                MaterialPageRoute(builder: (_) => const QrScanPage()),
              ),
              child: const Text('扫码'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('扫码'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(camera.starts, 1);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(QrScanPage), findsOneWidget);
    expect(camera.stops, 0);
    camera.starting.complete(_Camera.attributes);
    await tester.pumpAndSettle();
    expect(camera.stops, 1);
    expect(find.byType(QrScanPage), findsNothing);
  });
}

// Android can allocate a surface before CameraX binding fails. With no
// texture id the plugin's dispose() skips the native stop call.
class _FailedBindingCamera extends _Camera {
  bool _allocated = false;

  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    if (_allocated) {
      throw const MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerAlreadyInitialized,
      );
    }
    _allocated = true;
    return super.start(options);
  }

  @override
  Future<void> stop() async {
    await super.stop();
    _allocated = false;
  }
}

class _Camera extends MobileScannerPlatform {
  final starting = Completer<MobileScannerViewAttributes>();
  int starts = 0;
  int stops = 0;
  Completer<void>? stopping;
  Completer<void>? disposing;
  static const attributes = MobileScannerViewAttributes(
    cameraDirection: CameraFacing.back,
    currentTorchMode: TorchState.off,
    size: Size(640, 480),
  );
  @override
  Stream<BarcodeCapture?> barcodesStream = const Stream.empty();
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const ColoredBox(color: Colors.black);
  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    starts++;
    return starts == 1 ? starting.future : attributes;
  }

  @override
  Future<void> stop() async {
    stops++;
    await stopping?.future;
  }

  @override
  Future<void> dispose() async {
    await disposing?.future;
  }
}
