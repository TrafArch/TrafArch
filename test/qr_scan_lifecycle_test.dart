import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/qr/presentation/qr_acquire.dart';
import 'package:transit_card_analyzer/features/qr/presentation/qr_scan_page.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_space.dart';
import 'package:transit_card_analyzer/gallery/gallery_layout.dart';
import 'package:transit_card_analyzer/gallery/gallery_popup.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/qr/jt_t1179_qr_parser.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_view.dart';
import 'support/jt_t1179_sample.dart';
import 'support/platform_channels.dart';
import 'support/test_database.dart';

void main() {
  testWidgets('扫码页首帧前返回仍会释放获取入口，可以重新扫码', (tester) async {
    final camera = _installCamera();
    final app = _scanApp();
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
    final (frames, camera) = _streamingCamera();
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
    _expectTorch(tester, Icons.no_flash_outlined, enabled: false, value: '不可用');
    expect(frames.hasListener, isFalse);
    expect(camera.stops, 0);
    await tester.tapAndSettle(find.text('重试相机'));
    expect(camera.starts, 2);
    expect(find.text('重试相机'), findsNothing);
    _expectTorch(tester, Icons.flashlight_off_outlined, on: false);
    expect(frames.hasListener, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(frames.hasListener, isFalse);
  });

  for (final dark in [false, true]) {
    for (final highContrast in [false, true]) {
      testWidgets('相机授权和关闭失败时重试按钮在黑底可读 暗色=$dark 高对比=$highContrast', (
        tester,
      ) async {
        final camera = _installCamera(ready: false);
        final theme = GalleryTokens.forPalette(
          'indigo',
          dark: dark,
          highContrast: highContrast,
        ).theme();
        await tester.pumpWidget(
          MaterialApp(theme: theme, home: const SizedBox()),
        );
        final result = _pushScanner(tester);
        await tester.pumpAndSettle();
        camera.starting.completeError(
          const MobileScannerException(
            errorCode: MobileScannerErrorCode.permissionDenied,
          ),
        );
        await tester.pumpAndSettle();

        Future<void> checkAndRetry() async {
          final retry = find.text('重试相机');
          void check(Color background) {
            final color = DefaultTextStyle.of(tester.element(retry))
                .style
                .color!;
            expect(
              GalleryColorSpace.contrast(
                Color.alphaBlend(color, background),
                background,
              ),
              greaterThanOrEqualTo(highContrast ? 7 : 4.5),
            );
          }

          check(Colors.black);
          final press = await tester.startGesture(tester.getCenter(retry));
          await tester.pumpAndSettle();
          final ink = tester.widget<InkWell>(
            find.ancestor(of: retry, matching: find.byType(InkWell)),
          );
          final overlay = ink.overlayColor!.resolve({WidgetState.pressed})!;
          expect(overlay.a, greaterThan(0));
          check(Color.alphaBlend(overlay, Colors.black));
          await press.up();
          await tester.pumpAndSettle();
        }

        await checkAndRetry();
        expect(camera.starts, 2);
        final stop = camera.stopping = Completer<void>();
        await tester.binding.handlePopRoute();
        await tester.pump();
        stop.completeError(StateError('close failed'));
        await tester.pumpAndSettle();
        expect(find.textContaining('相机尚未确认关闭'), findsOneWidget);
        camera.stopping = null;
        await checkAndRetry();
        expect(camera.stops, 2);
        expect(find.byType(QrScanPage), findsNothing);
        expect(await result, isNull);
      });
    }
  }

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
    await tester.tapAndSettle(find.text('重试相机'));
    expect(find.text('重试相机'), findsNothing);
    expect(camera.stops, 1);
    expect(camera.starts, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(camera.stops, 2);
  });

  testWidgets('相机启动抛出平台异常时仍可重试并识别新画面', (tester) async {
    final (frames, camera) = _streamingCamera();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final result = _pushScanner(tester);
    await tester.pumpAndSettle();
    camera.starting.completeError(
      PlatformException(code: 'START', message: 'content://private'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('content://private'), findsNothing);
    expect(find.textContaining('相机暂时不可用'), findsOneWidget);
    await tester.tapAndSettle(find.text('重试相机'));
    expect(camera.starts, 2);
    expect(find.text('重试相机'), findsNothing);
    frames.add(const BarcodeCapture(barcodes: [Barcode(rawValue: 'fresh')]));
    await tester.pumpAndSettle();
    expect(await result, 'fresh'.codeUnits);
    expect(camera.stops, 1);
    expect(frames.hasListener, isFalse);
  });

  testWidgets('相机暂停异常不显示原始错误，重新回到前台仍可扫码', (tester) async {
    final camera = _installCamera();
    await tester.mountAndSettle(const MaterialApp(home: QrScanPage()));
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
    final camera = _installCamera(ready: false);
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

  testWidgets('闪光灯图标和读屏状态跟随相机回报，切回前台以新相机为准', (tester) async {
    final camera = _installCamera();
    final torch = StreamController<TorchState>.broadcast();
    addTearDown(torch.close);
    camera.torchStateStream = torch.stream;
    await tester.mountAndSettle(const MaterialApp(home: QrScanPage()));
    final button = find.byTooltip('闪光灯');
    _expectTorch(tester, Icons.flashlight_off_outlined, on: false);
    await tester.tapAndSettle(button);
    expect(camera.toggles, 1);
    // A completed method call does not confirm that the LED switched on.
    _expectTorch(tester, Icons.flashlight_off_outlined, on: false);
    torch.add(TorchState.on);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.flashlight_on_outlined, on: true);
    await tester.tapAndSettle(button);
    torch.add(TorchState.off);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.flashlight_off_outlined, on: false);
    torch.add(TorchState.on);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.flashlight_on_outlined, on: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.no_flash_outlined, enabled: false, value: '不可用');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.flashlight_off_outlined, on: false);
    torch.add(TorchState.auto);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.flash_auto_outlined, value: '自动');
    torch.add(TorchState.unavailable);
    await tester.pumpAndSettle();
    _expectTorch(tester, Icons.no_flash_outlined, enabled: false, value: '不可用');
    await tester.tapAndSettle(button);
    expect(camera.toggles, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  for (final resume in [false, true]) {
    testWidgets('闪光灯切换失败保留相机回报，只提示当前会话 恢复前台=$resume', (tester) async {
      final camera = _installCamera();
      final toggle = camera.toggling = Completer<void>();
      await tester.mountAndSettle(const MaterialApp(home: QrScanPage()));
      await tester.tapAndPump(find.byTooltip('闪光灯'));
      expect(camera.toggles, 1);
      if (resume) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }
      toggle.completeError(
        PlatformException(code: 'TORCH', message: 'private'),
      );
      await tester.pumpAndSettle();
      expect(find.text('无法切换闪光灯，请重试'), resume ? findsNothing : findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      _expectTorch(tester, Icons.flashlight_off_outlined, on: false);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  for (final action in ['手动返回', '识别成功', '回到前台']) {
    testWidgets('闪光灯失败提示显示后$action，离开原相机会话不再显示', (tester) async {
      final camera = _installCamera();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final result = _pushScanner(tester);
      await tester.pumpAndSettle();
      await _failTorch(tester, camera);
      if (action == '回到前台') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(camera.starts, 2);
        expect(find.text('无法切换闪光灯，请重试'), findsNothing);
        await _failTorch(tester, camera);
      }
      if (action == '识别成功') {
        _detect(tester, 'fresh');
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(find.byType(QrScanPage), findsNothing);
      expect(await result, action == '识别成功' ? 'fresh'.codeUnits : isNull);
      expect(find.text('无法切换闪光灯，请重试'), findsNothing);
    });
  }

  testWidgets('闪光灯连续失败只提示一次，消失后可再次提示', (tester) async {
    final camera = _installCamera();
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final result = _pushScanner(tester);
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await _failTorch(tester, camera);
    }
    expect(camera.toggles, 3);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('无法切换闪光灯，请重试'), findsNothing);
    await _failTorch(tester, camera);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });

  testWidgets('闪光灯失败独立提示，退出扫码后保留原页面消息', (tester) async {
    final camera = _installCamera();
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(Scaffold)),
    );
    messenger.showSnackBar(
      const SnackBar(content: Text('原页面消息'), duration: Duration(seconds: 20)),
    );
    await tester.pumpAndSettle();
    final result = _pushScanner(tester);
    await tester.pumpAndSettle();
    await _failTorch(tester, camera);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(find.text('原页面消息'), findsOneWidget);
    messenger.removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text('无法切换闪光灯，请重试'), findsNothing);
  });

  testWidgets('扫码画面延伸至左右与底边，仅取景提示避让安全区', (tester) async {
    _installCamera();
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 412);
    const inset = FakeViewPadding(left: 40, right: 48, bottom: 24);
    tester.view.viewPadding = inset;
    tester.view.padding = inset;
    await tester.mountAndSettle(const MaterialApp(home: QrScanPage()));
    final preview = tester.getRect(find.byType(MobileScanner));
    expect(preview.left, 0);
    expect(preview.right, 800);
    expect(preview.bottom, 412);
    final hint = tester.getRect(find.text('将乘车码二维码对准取景框'));
    expect(hint.left, greaterThanOrEqualTo(inset.left));
    expect(hint.right, lessThanOrEqualTo(800 - inset.right));
    expect(hint.bottom, 412 - inset.bottom - 48);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('旋转到横屏后取景框避开扫码提示和多行识别失败提示', (tester) async {
    final (frames, _) = _streamingCamera(ready: true);
    tester.useGallerySize(const Size(360, 800));
    await tester.mountAndSettle(const MaterialApp(home: QrScanPage()));
    final frame = find.byKey(const ValueKey('qr-scan-frame'));
    void checkFrame(Finder message) {
      final box = tester.getRect(frame);
      final hint = tester.getRect(message);
      expect(box.width, greaterThan(100));
      expect(box.height, box.width);
      expect(
        box.top,
        greaterThanOrEqualTo(tester.getTopLeft(find.byType(MobileScanner)).dy),
      );
      expect(box.bottom, lessThanOrEqualTo(hint.top - 8));
    }

    checkFrame(find.text('将乘车码二维码对准取景框'));
    expect(
      tester.getCenter(frame),
      tester.getCenter(find.byType(MobileScanner)),
    );
    tester.view.physicalSize = const Size(800, 360);
    const inset = FakeViewPadding(top: 24, left: 40, right: 48);
    tester.view.viewPadding = inset;
    tester.view.padding = inset;
    await tester.pumpAndSettle();
    checkFrame(find.text('将乘车码二维码对准取景框'));

    tester.view.physicalSize = const Size(680, 360);
    tester.useGalleryTextScale(2);
    frames.addError(const MobileScannerBarcodeException('frame'));
    await tester.pumpAndSettle();
    final warning = find.textContaining('画面识别失败');
    expect(tester.getSize(warning).height, greaterThan(40));
    checkFrame(warning);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('亮色扫码预览在手势条和横屏导航键下平滑变暗，旋转后不留底边', (tester) async {
    _installCamera();
    tester.useGallerySize(const Size(360, 784));
    tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: 16);
    tester.view.systemGestureInsets = const FakeViewPadding(bottom: 32);
    final frame = GlobalKey();
    await tester.mountAndSettle(
      MaterialApp(
        builder: (_, child) => GalleryWindow(child: child!),
        home: RepaintBoundary(key: frame, child: const QrScanPage()),
      ),
    );

    Future<int Function(int, int)> capture() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(frame),
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final width = image.width;
          final rgba = (await image.toByteData())!;
          return (int x, int y) => rgba.getUint8((y * width + x) * 4);
        } finally {
          image.dispose();
        }
      }))!;
    }

    // A white camera frame exposes both a missing scrim and a hard black band.
    void checkEdge(int Function(int) brightness, int inset) {
      expect(brightness(inset ~/ 2), inInclusiveRange(90, 150));
      final clear = inset + 32;
      expect(brightness(clear), 255);
      for (var i = 1; i <= clear; i++) {
        expect(
          (brightness(i) - brightness(i - 1)).abs(),
          lessThan(12),
          reason: '距屏幕边缘 ${i}dp 处不应有突变',
        );
      }
    }

    final portrait = await capture();
    final hint = tester.getRect(find.text('将乘车码二维码对准取景框'));
    expect(hint.bottom, 784 - 32 - 48);
    checkEdge((d) => portrait(180, 783 - d), 32);

    tester.view.physicalSize = const Size(800, 412);
    tester.view.systemGestureInsets = FakeViewPadding.zero;
    const sides = FakeViewPadding(left: 40, right: 48);
    tester.view.viewPadding = sides;
    tester.view.padding = sides;
    await tester.pumpAndSettle();
    final landscape = await capture();
    expect(landscape(400, 411), 255);
    checkEdge((d) => landscape(d, 206), 40);
    checkEdge((d) => landscape(799 - d, 206), 48);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('浅色主题进入黑色扫码页后导航图标变白，返回后恢复', (tester) async {
    _installCamera();
    final style = interceptSystemStyle(tester);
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
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
    await tester.tapAndSettle(find.text('扫码'));
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.light');
    expect(style()['statusBarIconBrightness'], 'Brightness.light');
    expect(style()['systemNavigationBarColor'], Colors.transparent.toARGB32());
    expect(style()['systemNavigationBarContrastEnforced'], isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('扫码页在失去焦点时挂载，回到前台后才启动相机', (tester) async {
    final camera = _installCamera();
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
    final (frames, camera) = _streamingCamera(ready: true);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final result = _pushScanner(tester);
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
    final camera = _installCamera();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final result = _pushScanner(tester);
    await tester.pumpAndSettle();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    _detect(tester, 'late');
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
    _detect(tester, 'fresh');
    await tester.pumpAndSettle();
    expect(await result, 'fresh'.codeUnits);
    expect(camera.stops, 2);
  });

  testWidgets('重命名弹窗遮挡相机后忽略识别帧，保留草稿并在前台恢复扫码', (tester) async {
    final camera = _installCamera();
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final result = _pushScanner(tester);
    await tester.pumpAndSettle();
    await _failTorch(tester, camera);
    _openRenameDialog(tester);
    // The route is already covered before its dependencies rebuild.
    _detect(tester, 'before dialog frame');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField), '通勤卡');
    _detect(tester, 'covered');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('通勤卡'), findsOneWidget);
    expect(find.text('无法切换闪光灯，请重试'), findsNothing);
    expect(camera.stops, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.starts, 1);
    _detect(tester, 'still covered');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(camera.starts, 2);
    _detect(tester, 'fresh');
    await tester.pumpAndSettle();
    expect(find.byType(QrScanPage), findsNothing);
    expect(await result, 'fresh'.codeUnits);
    expect(camera.stops, 2);
  });

  for (final failStop in [false, true]) {
    testWidgets('相机关闭期间弹出重命名，保留草稿和首次识别结果 关闭失败=$failStop', (tester) async {
      final camera = _installCamera();
      final app = _scanApp();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));
      final result = scanQrAndParse(context, app, onNotice: (_, _) {});
      await tester.pumpAndSettle();
      final stop = camera.stopping = Completer<void>();
      final bytes = sampleQr();
      _detect(tester, String.fromCharCodes(bytes));
      await tester.pump();
      expect(camera.stops, 1);
      _openRenameDialog(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextField), '通勤卡');
      if (failStop) {
        stop.completeError(StateError('close failed'));
      } else {
        stop.complete();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('通勤卡'), findsOneWidget);
      expect(app.qrRaw, isNull);
      camera.stopping = null;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      if (failStop) {
        expect(find.textContaining('相机尚未确认关闭'), findsOneWidget);
        expect(app.qrAcquiring, isTrue);
        await tester.tapAndSettle(find.text('重试相机'));
      }
      expect(find.byType(QrScanPage), findsNothing);
      expect(app.qrAcquiring, isFalse);
      await result;
      expect(app.qrRaw, bytes);
      expect(camera.starts, 1);
      expect(camera.stops, failStop ? 2 : 1);
    });
  }

  for (final sameFrame in [false, true]) {
    testWidgets('快速回前台只接收新一轮扫码结果，同帧切换=$sameFrame', (tester) async {
      final camera = _installCamera();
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

      final stop = camera.stopping = Completer<void>();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      if (!sameFrame) await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      _detect(tester, 'late');
      await tester.pump();
      final beforeRelease = detections;
      stop.complete();
      await tester.pumpAndSettle();
      expect(beforeRelease, 0);
      expect(camera.starts, 2);
      expect(find.byType(QrScanPage), findsOneWidget);
      _detect(tester, 'fresh');
      await tester.pumpAndSettle();
      expect(await result, 'fresh'.codeUnits);
      expect(detections, 1);
      expect(camera.stops, 2);
    });
  }

  testWidgets('扫码前后台快速切换和权限启动中暂停均恢复相机', (tester) async {
    final camera = _installCamera(ready: false);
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
    final camera = _installCamera();
    final app = _scanApp();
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
    await tester.tapAndSettle(find.text('重试相机'));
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
    final camera = _installCamera();
    final app = _scanApp();
    await tester.runAsync(app.init);
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    await tester.tapAndSettle(find.byTooltip('扫码'));
    final cards = find.byKey(const ValueKey('nav-cards')).hitTestable();
    expect(cards, findsOneWidget);
    await tester.tapAndSettle(find.text('扫描二维码'));
    expect(camera.starts, 1);
    final stop = camera.stopping = Completer<void>();
    if (cards.evaluate().isNotEmpty) {
      await tester.tapAndSettle(cards);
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
    await tester.tapAndSettle(find.text('重试相机'));
    expect(app.qrAcquiring, isFalse);
    expect(find.text('乘车码解析'), findsOneWidget);
    expect(cards, findsOneWidget);
    await tester.tapAndSettle(cards);
    expect(find.text('乘车码解析'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('扫码返回等待相机关闭，失败留在原页并可重试', (tester) async {
    final camera = _installCamera();
    bool? released;
    await tester.pumpWidget(
      _scanLauncher((_) => QrScanPage(onReleased: (value) => released = value)),
    );
    await tester.tapAndSettle(find.text('扫码'));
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
    await tester.tapAndSettle(find.text('重试相机'));
    expect(camera.stops, 2);
    expect(released, isTrue);
    expect(find.byType(QrScanPage), findsNothing);
  });

  testWidgets('相机权限启动尚未完成时返回，等待启动与关闭后才离开', (tester) async {
    final camera = _installCamera(ready: false);
    await tester.pumpWidget(_scanLauncher((_) => const QrScanPage()));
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

Future<void> _failTorch(WidgetTester tester, _Camera camera) async {
  final toggle = camera.toggling = Completer<void>();
  await tester.tapAndPump(find.byTooltip('闪光灯'));
  toggle.completeError(PlatformException(code: 'TORCH'));
  await tester.pumpAndSettle();
  expect(find.text('无法切换闪光灯，请重试'), findsOneWidget);
}

void _expectTorch(
  WidgetTester tester,
  IconData icon, {
  bool enabled = true,
  bool? on,
  String value = '',
}) {
  final button = find.byTooltip('闪光灯');
  expect(
    find.descendant(of: button, matching: find.byIcon(icon)),
    findsOneWidget,
  );
  final node = tester.getSemantics(button);
  expect(node.tooltip, '闪光灯');
  expect(node.flagsCollection.isEnabled.toBoolOrNull(), enabled);
  expect(node.flagsCollection.isToggled.toBoolOrNull(), on);
  expect(node.value, value);
}

_Camera _installCamera({bool ready = true}) {
  final previous = MobileScannerPlatform.instance;
  final camera = _Camera();
  if (ready) camera.starting.complete(_Camera.attributes);
  MobileScannerPlatform.instance = camera;
  addTearDown(() => MobileScannerPlatform.instance = previous);
  return camera;
}

(StreamController<BarcodeCapture?>, _Camera) _streamingCamera({
  bool ready = false,
}) {
  final previous = MobileScannerPlatform.instance;
  final frames = StreamController<BarcodeCapture?>.broadcast();
  addTearDown(frames.close);
  final camera = _Camera();
  if (ready) camera.starting.complete(_Camera.attributes);
  camera.barcodesStream = frames.stream;
  MobileScannerPlatform.instance = camera;
  addTearDown(() => MobileScannerPlatform.instance = previous);
  return (frames, camera);
}

AppDependencies _scanApp() {
  final app = AppDependencies(
    database: testDatabase(),
    memoryPlatform: NoopMemoryPlatform(),
    bundle: MissingTestAssets(),
    logger: AppLogger(store: MemoryLogStore()),
    settingsStore: MemorySettingsStore(),
  );
  addTearDown(app.dispose);
  return app;
}

Future<List<int>?> _pushScanner(WidgetTester tester) {
  final navigator = tester.state<NavigatorState>(find.byType(Navigator));
  return navigator.push<List<int>>(
    MaterialPageRoute(builder: (_) => const QrScanPage()),
  );
}

void _detect(WidgetTester tester, String value) {
  final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
  scanner.onDetect!(BarcodeCapture(barcodes: [Barcode(rawValue: value)]));
}

void _openRenameDialog(WidgetTester tester) {
  unawaited(
    showGalleryDialog<void>(
      context: tester.element(find.byType(QrScanPage)),
      builder: (_) =>
          const AlertDialog(title: Text('重命名'), content: TextField()),
    ),
  );
}

Widget _scanLauncher(WidgetBuilder buildPage) => MaterialApp(
  home: Builder(
    builder: (context) => Scaffold(
      body: TextButton(
        onPressed: () =>
            Navigator.of(context)
                .push<List<int>>(MaterialPageRoute(builder: buildPage)),
        child: const Text('扫码'),
      ),
    ),
  ),
);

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
  int toggles = 0;
  Completer<void>? toggling;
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
  Stream<TorchState> torchStateStream = const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const ColoredBox(color: Colors.white);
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
  Future<void> toggleTorch() async {
    toggles++;
    await toggling?.future;
  }

  @override
  Future<void> dispose() async {
    await disposing?.future;
  }
}
