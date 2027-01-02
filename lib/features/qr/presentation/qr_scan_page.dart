import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../domain/qr_barcode_payload.dart';
import '../../../shared/presentation/adaptive_layout.dart';
import '../../../shared/presentation/system_bars.dart';

/// 保留二进制载荷，通过 Navigator.pop 返回原始字节而非解码文本。
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key, this.onDetected, this.onReleased});
  final VoidCallback? onDetected;
  final ValueChanged<bool>? onReleased;

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> with WidgetsBindingObserver {
  static MobileScannerController _newController() => MobileScannerController(
    autoStart: false,
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
    autoZoom: true,
  );
  MobileScannerController _controller = _newController();
  final _cameraMessages = GlobalKey<ScaffoldMessengerState>();
  bool _torchFailureVisible = false;

  /// 防止 onDetect 连续多帧回调重复触发返回。
  bool _handled = false;
  ModalRoute<dynamic>? _route;
  bool _cameraWanted = false;
  int _cameraRequest = 0;
  int? _startedRequest;
  bool _finishing = false;
  bool _returnPending = false;
  bool _stopFailed = false;
  bool _permissionDenied = false;
  bool _frameFailed = false;
  List<int>? _pendingPayload;
  String? _cameraError;
  Future<void> _cameraWork = Future<void>.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _updateVisibility(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _updateVisibility(state);

  void _updateVisibility(AppLifecycleState? state) {
    final wanted =
        _route?.isCurrent != false &&
        (state == null || state == AppLifecycleState.resumed);
    if (wanted == _cameraWanted) return;
    _cameraWanted = wanted;
    if (!wanted) _cameraMessages.currentState?.removeCurrentSnackBar();
    if (!_handled) _syncCamera();
  }

  void _retryCamera() {
    _permissionDenied = false;
    _syncCamera();
  }

  void _syncCamera() {
    // Invalidate old frames synchronously. Keep a queued stop even if the
    // window regains focus before the next microtask runs.
    final request = ++_cameraRequest;
    if (_frameFailed) setState(() => _frameFailed = false);
    final start = _cameraWanted;
    _cameraWork = _cameraWork.then((_) async {
      // Dismissing the permission dialog can queue a resume before the
      // denial arrives. Only an explicit retry may request access again.
      if (!mounted || _handled || _permissionDenied) return;
      try {
        if (_stopFailed || !start) await _stopCamera();
        if (!mounted || _handled || request != _cameraRequest) return;
        if (start) {
          await _startCamera();
          if (_controller.value.isRunning) _startedRequest = request;
        }
        if (mounted && _cameraError != null) {
          setState(() => _cameraError = null);
        }
      } on Object catch (error) {
        // A lost camera may fail stop as well as start. Keep the operation queue
        // usable and provide a retry instead of leaving an unhandled Future.
        if (mounted) {
          setState(() {
            _permissionDenied =
                !_stopFailed &&
                error is MobileScannerException &&
                error.errorCode == MobileScannerErrorCode.permissionDenied;
            _cameraError = _stopFailed
                ? '相机尚未确认关闭，请重试。'
                : _cameraFailureMessage(error);
          });
        }
      }
    });
  }

  Future<void> _startCamera() async {
    try {
      await _controller.start();
      if (_controller.value.error case final error?) throw error;
    } catch (error) {
      if (!mounted) rethrow;
      // The plugin subscribes before requesting permission. A failed start
      // can leave those subscriptions or the starting flag on the controller.
      // stop() is a no-op on it, so retire it before allowing another start.
      final failed = _controller;
      setState(() => _controller = _newController());
      try {
        await failed.dispose();
        // CameraX can fail to bind after allocating the analysis surface.
        // No texture id was returned, so plugin disposal skips native stop.
        if (error is MobileScannerException &&
            error.errorCode == MobileScannerErrorCode.unsupported) {
          await _stopCamera(force: true);
        }
      } catch (_) {
        _stopFailed = true;
        rethrow;
      }
      rethrow;
    }
  }

  Future<void> _stopCamera({bool force = false}) async {
    try {
      if (force || _stopFailed) {
        if (Platform.isAndroid) {
          await const MethodChannel(
            'dev.steenbakker.mobile_scanner/scanner/method',
          ).invokeMethod<void>('stop', {'force': true});
        } else {
          await MobileScannerPlatform.instance.stop();
        }
      } else {
        await _controller.stop();
      }
      _stopFailed = false;
    } catch (_) {
      _stopFailed = true;
      rethrow;
    }
  }

  Future<void> _releaseAfterUnmount(ValueChanged<bool>? callback) async {
    var closed = false;
    try {
      await _cameraWork;
      await _stopCamera();
      closed = true;
    } catch (_) {
      closed = false;
    } finally {
      try {
        await _controller.dispose();
      } catch (_) {
        closed = false;
      }
      callback?.call(closed);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_releaseAfterUnmount(widget.onReleased));
    super.dispose();
  }

  Future<void> _toggleTorch() async {
    if (!_acceptingFrames || !_controller.value.isRunning) return;
    final request = _cameraRequest;
    try {
      await _controller.toggleTorch();
    } on Exception {
      if (request != _cameraRequest ||
          !_acceptingFrames ||
          _torchFailureVisible) {
        return;
      }
      final messenger = _cameraMessages.currentState;
      if (messenger == null) return;
      final message = messenger.showSnackBar(
        const SnackBar(content: Text('无法切换闪光灯，请重试')),
      );
      _torchFailureVisible = true;
      await message.closed;
      _torchFailureVisible = false;
    }
  }

  Widget _torchButton(MobileScannerState state) {
    // A toggle requests a change. Only the camera reports the resulting state.
    final torch = !_handled && _cameraWanted && state.isRunning
        ? state.torchState
        : TorchState.unavailable;
    final (icon, on, value) = switch (torch) {
      TorchState.off => (Icons.flashlight_off_outlined, false, null),
      TorchState.on => (Icons.flashlight_on_outlined, true, null),
      TorchState.auto => (Icons.flash_auto_outlined, null, '自动'),
      TorchState.unavailable => (Icons.no_flash_outlined, null, '不可用'),
    };
    return IconButton(
      tooltip: '闪光灯',
      onPressed: torch == TorchState.unavailable ? null : _toggleTorch,
      disabledColor: Colors.white54,
      icon: Semantics(toggled: on, value: value, child: Icon(icon)),
    );
  }

  // Native detections and failures can both arrive after losing focus.
  bool get _acceptingFrames =>
      mounted &&
      !_handled &&
      _cameraWanted &&
      _route?.isCurrent != false &&
      _startedRequest == _cameraRequest;

  void _onDetectError(Object error, StackTrace stackTrace) {
    // A decoder error affects one frame. Keep the preview running and do
    // not repeat the same warning or publish the native exception details.
    if (!_acceptingFrames || _frameFailed) return;
    setState(() => _frameFailed = true);
  }

  void _onDetect(BarcodeCapture capture) {
    if (!_acceptingFrames) return;
    final payload = qrPayloadOfBarcodes(capture.barcodes);
    if (payload != null && payload.isNotEmpty) {
      widget.onDetected?.call();
      unawaited(_finish(payload));
    }
  }

  Future<void> _finish(List<int>? payload) async {
    if (_finishing || !mounted) return;
    _cameraMessages.currentState?.removeCurrentSnackBar();
    setState(() {
      _finishing = true;
      _handled = true;
      _pendingPayload = payload;
      _cameraError = null;
    });
    try {
      await _cameraWork;
      await _stopCamera();
      _returnResult();
    } catch (_) {
      if (mounted) {
        setState(() {
          _finishing = false;
          _cameraError = '相机尚未确认关闭，请重试。';
        });
      }
    }
  }

  // A window-level action can push a dialog while native stop is in flight.
  // Only the scanner may receive the payload, after that dialog has closed.
  void _returnResult() {
    if (!mounted) return;
    if (_route?.isCurrent == false) {
      setState(() => _returnPending = true);
      return;
    }
    _returnPending = false;
    Navigator.of(context).pop<List<int>>(_pendingPayload);
  }

  @override
  Widget build(BuildContext context) {
    if (_returnPending && _route?.isCurrent == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_returnPending) _returnResult();
      });
    }
    final bars = gallerySystemBars(Colors.black);
    final page = AnnotatedRegion<SystemUiOverlayStyle>(
      value: bars,
      child: PopScope<List<int>>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_finish(null));
        },
        child: FoldSafePage(
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              systemOverlayStyle: bars,
              leading: BackButton(
                onPressed: _finishing ? null : () => _finish(null),
              ),
              title: const Text('扫描乘车码（JT/T 1179）'),
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              actions: [
                ValueListenableBuilder<MobileScannerState>(
                  valueListenable: _controller,
                  builder: (context, state, _) => _torchButton(state),
                ),
              ],
            ),
            body: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  key: ObjectKey(_controller),
                  controller: _controller,
                  onDetect: _onDetect,
                  onDetectError: _onDetectError,
                  errorBuilder: (context, error) => _ScanErrorView(
                    message: _cameraFailureMessage(error),
                    onRetry: _retryCamera,
                  ),
                  overlayBuilder: (context, constraints) => SafeArea(
                    top: false,
                    child: CustomMultiChildLayout(
                      delegate: _ScanOverlayLayout(),
                      children: [
                        LayoutId(
                          id: _ScanPart.frame,
                          child: DecoratedBox(
                            key: const ValueKey('qr-scan-frame'),
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: Colors.white70,
                                width: 2,
                              ),
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        if (!_handled)
                          LayoutId(
                            id: _ScanPart.hint,
                            child: Semantics(
                              liveRegion: _frameFailed,
                              child: SingleChildScrollView(
                                primary: false,
                                child: Text(
                                  _frameFailed
                                      ? '画面识别失败，请继续对准二维码，或返回后从相册导入。'
                                      : '将乘车码二维码对准取景框',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    backgroundColor: Colors.black54,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const _CameraBarProtection(),
                if (_cameraError case final error?)
                  ColoredBox(
                    color: Colors.black,
                    child: _ScanErrorView(
                      message: error,
                      onRetry: _handled
                          ? () => _finish(_pendingPayload)
                          : _retryCamera,
                    ),
                  ),
                if (_finishing && !_returnPending)
                  const Center(
                    child: CircularProgressIndicator(semanticsLabel: '正在关闭相机'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    // Camera feedback must not join the previous route's snack bar queue.
    return ScaffoldMessenger(key: _cameraMessages, child: page);
  }
}

/// Fade into the preview instead of drawing a hard line at the safe inset.
/// The extra 24dp fits inside the hint's margins, including in landscape.
class _CameraBarProtection extends StatelessWidget {
  const _CameraBarProtection();

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context);
    Widget fade(Alignment edge, double size) => Align(
      alignment: edge,
      child: Container(
        width: edge.x == 0 ? double.infinity : size + 24,
        height: edge.y == 0 ? double.infinity : size + 24,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: edge,
            end: -edge,
            colors: const [
              Colors.black54,
              Colors.black45,
              Colors.black12,
              Colors.transparent,
            ],
          ),
        ),
      ),
    );
    return IgnorePointer(
      child: Stack(
        children: [
          if (inset.left > 0) fade(Alignment.centerLeft, inset.left),
          if (inset.right > 0) fade(Alignment.centerRight, inset.right),
          if (inset.bottom > 0) fade(Alignment.bottomCenter, inset.bottom),
        ],
      ),
    );
  }
}

enum _ScanPart { frame, hint }

/// Measure the actual hint first. Preserve the centered square when it fits,
/// then move it up and only shrink it if the hint needs more space.
class _ScanOverlayLayout extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    var available = size.height;
    if (hasChild(_ScanPart.hint)) {
      final side = math.min(24.0, size.width / 4);
      final hint = layoutChild(
        _ScanPart.hint,
        BoxConstraints.tightFor(width: size.width - 2 * side)
            .copyWith(maxHeight: size.height / 2),
      );
      final top = size.height - math.min(48.0, size.height / 4) - hint.height;
      positionChild(_ScanPart.hint, Offset(side, top));
      available = math.max(0.0, top - 8);
    }
    final edge = math.min(size.shortestSide * .7, available);
    layoutChild(_ScanPart.frame, BoxConstraints.tight(Size.square(edge)));
    positionChild(
      _ScanPart.frame,
      Offset(
        (size.width - edge) / 2,
        math.min((size.height - edge) / 2, available - edge),
      ),
    );
  }

  @override
  bool shouldRelayout(_ScanOverlayLayout oldDelegate) => false;
}

// Plugin messages can include operating system details and private paths.
String _cameraFailureMessage(Object error) => switch (error) {
  MobileScannerException(errorCode: MobileScannerErrorCode.permissionDenied) =>
    '未获得相机权限，请在系统设置中允许访问相机后重试。',
  MobileScannerException(errorCode: MobileScannerErrorCode.unsupported) =>
    '当前设备没有可用的扫码相机。',
  _ => '相机暂时不可用，请稍后重试。',
};

/// 相机 / 权限错误占位：提示从相册导入兜底。
class _ScanErrorView extends StatelessWidget {
  const _ScanErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.no_photography_outlined,
                  color: Colors.white70,
                  size: 48,
                ),
                const SizedBox(height: 12),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 8),
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                  onPressed: onRetry,
                  child: const Text('重试相机'),
                ),
                const Text(
                  '也可返回扫码页，点击「从相册导入」选择二维码图片。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
