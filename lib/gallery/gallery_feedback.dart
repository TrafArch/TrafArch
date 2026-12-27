import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'gallery_design.dart';
import 'gallery_layout.dart';
import 'gallery_motion.dart';
import 'gallery_theme.dart';

enum GalleryFeedbackType { success, updateSuccess, error, info, warning }

/// One window-level queue keeps feedback visible when a dialog or page closes.
class GalleryFeedbackHost extends StatefulWidget {
  const GalleryFeedbackHost({
    super.key,
    required this.mainPage,
    required this.docked,
    required this.child,
  });

  final bool mainPage, docked;
  final Widget child;

  /// Widget tests call [WidgetTester.pumpAndSettle] while a message is still
  /// on screen. A running countdown ticker never lets that settle, so tests
  /// turn the fill animation off and keep the same expiry timer.
  @visibleForTesting
  static bool debugAnimateCountdown = true;

  /// Capture the window host before an async action that may close its route.
  static GalleryFeedbackMessenger messengerOf(BuildContext context) {
    final host = context.findAncestorStateOfType<_GalleryFeedbackHostState>()!;
    return (
      message, {
      type = GalleryFeedbackType.info,
      title,
      actionLabel,
      onAction,
      prioritizeAction = false,
    }) {
      assert((actionLabel == null) == (onAction == null));
      if (!host.mounted) return;
      host._show((
        type: type,
        title: title,
        message: message,
        actionLabel: actionLabel,
        onAction: onAction,
        prioritizeAction: prioritizeAction,
        read: null,
        loading: false,
        lifetime: null,
        onClosed: null,
      ));
    };
  }

  /// Unlike undo, an editor confirmation must expire with its owner, even
  /// when another message is still ahead of it in the window queue.
  static void showScopedAction(
    BuildContext context,
    String message, {
    required Listenable owner,
    required bool Function() isActive,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    final host = context.findAncestorStateOfType<_GalleryFeedbackHostState>()!;
    late final _Message item;
    void check() {
      if (host.mounted && isActive()) return;
      if (host.mounted && host._current == item) {
        host._dismiss();
      } else {
        host._pending.remove(item);
        owner.removeListener(check);
      }
    }

    item = (
      type: GalleryFeedbackType.info,
      title: null,
      message: message,
      actionLabel: actionLabel,
      onAction: () {
        owner.removeListener(check);
        if (isActive()) onAction();
      },
      prioritizeAction: false,
      read: null,
      loading: false,
      lifetime: null,
      onClosed: () => owner.removeListener(check),
    );
    owner.addListener(check);
    host._show(item);
  }

  /// Replace the loading indicator in place. The token prevents a late
  /// completion from clearing feedback belonging to a later tap.
  static void readStatus(
    BuildContext context,
    Object read,
    String? message, {
    bool loading = false,
    GalleryFeedbackType type = GalleryFeedbackType.info,
    Duration? lifetime,
    String? actionLabel,
    VoidCallback? onAction,
    VoidCallback? onClosed,
  }) {
    final host = context.findAncestorStateOfType<_GalleryFeedbackHostState>()!;
    if (message == null) {
      if (host._current?.read == read) host._dismiss();
      return;
    }
    host._readStatus((
      read: read,
      message: message,
      title: null,
      type: type,
      loading: loading,
      lifetime: lifetime,
      actionLabel: actionLabel,
      onAction: onAction,
      onClosed: onClosed,
      prioritizeAction: false,
    ));
  }

  static void show(
    BuildContext context,
    String message, {
    GalleryFeedbackType type = GalleryFeedbackType.info,
    String? title,
    String? actionLabel,
    VoidCallback? onAction,
  }) => messengerOf(context)(
    message,
    type: type,
    title: title,
    actionLabel: actionLabel,
    onAction: onAction,
  );

  @override
  State<GalleryFeedbackHost> createState() => _GalleryFeedbackHostState();
}

typedef GalleryFeedbackMessenger = void Function(
  String message, {
  GalleryFeedbackType type,
  String? title,
  String? actionLabel,
  VoidCallback? onAction,
  bool prioritizeAction,
});

typedef _Message = ({
  GalleryFeedbackType type,
  String? title,
  String message,
  String? actionLabel,
  VoidCallback? onAction,
  bool prioritizeAction,
  Object? read,
  bool loading,
  Duration? lifetime,
  VoidCallback? onClosed,
});

class _GalleryFeedbackHostState extends State<GalleryFeedbackHost>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: GalleryMotion.feedbackIn,
    reverseDuration: GalleryMotion.feedbackOut,
  );
  late final _curve = CurvedAnimation(
    parent: _animation,
    curve: GalleryMotion.decelerate,
    reverseCurve: GalleryMotion.accelerate.flipped,
  );
  // The countdown is also the expiry clock. Only its background repaints.
  late final _remaining = AnimationController(
    vsync: this,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );
  final _pending = <_Message>[];
  _Message? _current;
  Timer? _timer;
  Duration? _actionTimeout;
  bool _accessibleNavigation = false;
  bool _dismissing = false;
  double _swipe = 0;
  bool _swipeDragging = false;
  AnimationController? _swipeAway;

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final accessible = MediaQuery.accessibleNavigationOf(context);
    if (_accessibleNavigation == accessible) return;
    _accessibleNavigation = accessible;
    // Starting a screen reader can take most of a short message's lifetime.
    // Only extend an active countdown. A cancelled drag restarts its own.
    if (accessible && !_swipeDragging && !_dismissing) {
      _restartCountdown();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final timeout = _actionTimeout;
    final message = _current;
    if (timeout == null || message == null) return;
    // Give the user a full opportunity to act after unlocking or switching
    // back. An ordinary status message keeps its original expiry time.
    _timer?.cancel();
    _remaining.stop();
    if (state == AppLifecycleState.resumed) {
      _startCountdown(message, entering: false, lifetime: timeout);
    } else {
      _remaining.value = 1;
    }
  }

  void _show(_Message message) {
    if (message.message.trim().isEmpty || _pending.contains(message)) return;
    if (message == _current) {
      if (message.type != GalleryFeedbackType.updateSuccess) return;
      // A new manual result restarts a visible countdown. Once the old
      // banner is sliding out, let the queue show the new result after it.
      if (!_dismissing) {
        if (_animation.isCompleted) _present(message, entering: false);
        return;
      }
    }
    // Undo must not wait behind unrelated confirmations. Keep existing
    // actions and preserve FIFO ordering among multiple pending undos.
    if (message.prioritizeAction) {
      final index = _pending.indexWhere((item) => !item.prioritizeAction);
      _pending.insert(index < 0 ? _pending.length : index, message);
      if (_current case final current?
          when current.onAction == null &&
              !current.loading &&
              current.type != GalleryFeedbackType.error) {
        _dismiss();
      }
    } else if (message.type == GalleryFeedbackType.error) {
      final index = _pending.indexWhere(
        (item) =>
            !item.prioritizeAction && item.type != GalleryFeedbackType.error,
      );
      _pending.insert(index < 0 ? _pending.length : index, message);
    } else {
      _pending.add(message);
    }
    if (_current == null) _showNext();
  }

  void _readStatus(_Message message) {
    final previous = _current;
    if (previous != null && !_dismissing && previous.read != message.read) {
      // A time-sensitive undo or rename remains available after the read.
      if (previous.onAction != null && previous.onClosed == null) {
        _pending.insert(0, previous);
      } else {
        previous.onClosed?.call();
      }
    }
    _present(message, entering: previous == null || _dismissing);
  }

  void _showNext() {
    if (_pending.isNotEmpty) _present(_pending.removeAt(0), entering: true);
  }

  void _present(_Message message, {required bool entering}) {
    _timer?.cancel();
    _actionTimeout = null;
    _remaining.stop();
    _swipeAway?.dispose();
    _swipeAway = null;
    _swipeDragging = false;
    _dismissing = false;
    setState(() {
      _current = message;
      _swipe = 0;
    });
    _curve.reverseCurve = GalleryMotion.decelerate.flipped;
    if (entering) {
      if (_reduceMotion) {
        _animation.value = 1;
      } else {
        _animation.forward(from: 0);
      }
    }
    if (message.loading) {
      _remaining.value = 1;
      return;
    }
    if (message.type == GalleryFeedbackType.updateSuccess) {
      _startUpdateCountdown(message, entering: entering);
    } else {
      _scheduleDismiss(message, entering: entering);
    }
  }

  void _startUpdateCountdown(_Message message, {required bool entering}) {
    _remaining.value = 1;
    final lifetime = MediaQuery.accessibleNavigationOf(context)
        ? const Duration(seconds: 10)
        : GalleryMotion.updateCountdown;
    if (_reduceMotion || !GalleryFeedbackHost.debugAnimateCountdown) {
      _timer = Timer(lifetime, _dismiss);
      return;
    }
    // Start both tickers together. Keep the fill full until the slide ends.
    final delay = entering ? GalleryMotion.feedbackIn : Duration.zero;
    final total = delay + lifetime;
    _remaining
        .animateBack(
          0,
          duration: total,
          curve: Interval(delay.inMicroseconds / total.inMicroseconds, 1),
        )
        .then((_) {
          if (mounted && _current == message && _remaining.isDismissed) {
            _dismiss();
          }
        });
  }

  void _scheduleDismiss(_Message message, {required bool entering}) {
    final textLength =
        message.message.runes.length + (message.title?.runes.length ?? 0);
    final accessible = MediaQuery.accessibleNavigationOf(context);
    final duration = accessible
        ? math.max(10000, textLength * 180)
        : math.max(
            message.onAction != null
                ? 6000
                : message.type == GalleryFeedbackType.error
                ? 3000
                : 2500,
            textLength * 100,
          );
    // 展示时长按文案长度计算，属消息调度；只有进入/退出动效取 Token。
    final readingTime = Duration(milliseconds: duration);
    final requested = message.lifetime ?? readingTime;
    // Short read errors may expire in two seconds, but a screen reader still
    // needs enough time to announce the message. Keep longer custom lifetimes.
    final timeout = accessible && requested < readingTime
        ? readingTime
        : requested;
    if (message.onAction != null) {
      _actionTimeout = timeout;
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) {
        _remaining.value = 1;
        return;
      }
    }
    _startCountdown(message, entering: entering, lifetime: timeout);
  }

  void _startCountdown(
    _Message message, {
    required bool entering,
    required Duration lifetime,
  }) {
    _remaining.value = 1;
    if (_reduceMotion || !GalleryFeedbackHost.debugAnimateCountdown) {
      _timer = Timer(lifetime, _dismiss);
      return;
    }
    final delay = entering ? GalleryMotion.feedbackIn : Duration.zero;
    final total = delay + lifetime;
    _remaining
        .animateBack(
          0,
          duration: total,
          curve: Interval(delay.inMicroseconds / total.inMicroseconds, 1),
        )
        .then((_) {
          if (mounted && _current == message && _remaining.isDismissed) {
            _dismiss();
          }
        });
  }

  void _beginSwipe(_Message message) {
    if (_current != message || _dismissing || message.loading) return;
    _swipeDragging = true;
    _timer?.cancel();
    _remaining.stop();
  }

  void _updateSwipe(double delta) {
    if (!_swipeDragging || _dismissing) return;
    setState(() => _swipe = math.max(0, _swipe + delta));
  }

  void _endSwipe(double? velocity) {
    if (!_swipeDragging || _dismissing) return;
    _swipeDragging = false;
    final width = context.size?.width ?? 360;
    final commit =
        velocity != null &&
        (_swipe >= math.min(96, width * .28) || velocity >= 700);
    if (commit) {
      _dismiss(swipe: true);
      return;
    }
    setState(() => _swipe = 0);
    _restartCountdown();
  }

  void _restartCountdown() {
    final message = _current;
    if (message == null || message.loading) return;
    _timer?.cancel();
    _remaining.stop();
    if (message.type == GalleryFeedbackType.updateSuccess) {
      _startUpdateCountdown(message, entering: false);
    } else {
      _scheduleDismiss(message, entering: false);
    }
  }

  void _dismiss({bool action = false, bool swipe = false}) {
    if (_current == null || _dismissing) return;
    _dismissing = true;
    _swipeDragging = false;
    _actionTimeout = null;
    final outgoing = _current;
    if (!action) outgoing?.onClosed?.call();
    _timer?.cancel();
    _remaining.stop();
    _animation.reverseDuration = GalleryMotion.duration(
      context,
      GalleryMotion.updateBannerOut,
    );
    if (swipe) {
      final width = context.size?.width ?? 360;
      final controller = _swipeAway = AnimationController(
        vsync: this,
        duration: GalleryMotion.duration(context, GalleryMotion.swipe),
      );
      final animation = Tween<double>(begin: _swipe, end: width).animate(
        CurvedAnimation(parent: controller, curve: GalleryMotion.decelerate),
      );
      animation.addListener(() {
        if (mounted && _swipeAway == controller) {
          setState(() => _swipe = animation.value);
        }
      });
      controller.forward().whenCompleteOrCancel(() {
        if (!mounted || _swipeAway != controller) return;
        _swipeAway = null;
        controller.dispose();
        if (!_dismissing || _current != outgoing) return;
        setState(() {
          _current = null;
          _swipe = 0;
        });
        _showNext();
      });
      return;
    }
    setState(() => _swipe = 0);
    _animation.reverse().whenCompleteOrCancel(() {
      if (!mounted || !_dismissing || _current != outgoing) return;
      setState(() => _current = null);
      _showNext();
    });
  }

  void _performAction(_Message message) {
    if (_current != message || _dismissing) return;
    _dismiss(action: true);
    message.onAction?.call();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    if (!_dismissing) _current?.onClosed?.call();
    for (final item in _pending) {
      item.onClosed?.call();
    }
    _curve.dispose();
    _animation.dispose();
    _remaining.dispose();
    _swipeAway?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final navigation = GalleryNavigationLayout(
      media,
      docked: widget.docked,
      sideRail: GalleryNavigationLayout.showsRail(media),
    );
    const inset = 12.0;
    final top = media.padding.top + 12;
    final bottom =
        media.viewInsets.bottom +
        (widget.mainPage ? navigation.toastBottom : 16 + navigation.safeBottom);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_current case final message?)
          Positioned(
            left: media.padding.left + inset,
            right: media.padding.right + inset,
            top: top,
            child: Align(
              alignment: Alignment.topCenter,
              child: AnimatedBuilder(
                animation: _curve,
                builder: (context, child) => IgnorePointer(
                  ignoring: _dismissing || !_reduceMotion && _curve.value == 0,
                  child: Opacity(
                    opacity: _reduceMotion ? 1 : _curve.value,
                    child: ClipRect(
                      clipBehavior: _reduceMotion || _curve.value == 1
                          ? Clip.none
                          : Clip.hardEdge,
                      child: FractionalTranslation(
                        translation: Offset(
                          0,
                          _reduceMotion ? 0 : _curve.value - 1,
                        ),
                        child: child,
                      ),
                    ),
                  ),
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 560,
                    maxHeight: math.max(0, media.size.height - top - bottom),
                  ),
                  child: Transform.translate(
                    offset: Offset(_swipe, 0),
                    child: Opacity(
                      opacity: _swipe == 0
                          ? 1
                          : (1 - (_swipe / 280).clamp(0, .55)).toDouble(),
                      child: GestureDetector(
                        // Replacing a banner must cancel outstanding button
                        // presses as well as the drag recognizer it owns.
                        key: ValueKey(message),
                        onHorizontalDragStart: message.loading
                            ? null
                            : (_) => _beginSwipe(message),
                        onHorizontalDragUpdate: message.loading
                            ? null
                            : (details) => _updateSwipe(details.delta.dx),
                        onHorizontalDragEnd: message.loading
                            ? null
                            : (details) =>
                                  _endSwipe(details.primaryVelocity ?? 0),
                        onHorizontalDragCancel: message.loading
                            ? null
                            : () => _endSwipe(null),
                        child: Listener(
                          // Once the drag wins the arena, a platform cancel
                          // can arrive as a normal drag end. Roll back first.
                          onPointerCancel: (_) {
                            if (_current == message) _endSwipe(null);
                          },
                          child: _FeedbackBanner(
                            remaining: _remaining,
                            message: message,
                            onAction: message.onAction == null
                                ? null
                                : () => _performAction(message),
                            onDismiss: () {
                              // A pointer can lift before the next frame.
                              if (_current == message) _dismiss();
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FeedbackBanner extends StatelessWidget {
  const _FeedbackBanner({
    required this.remaining,
    required this.message,
    required this.onDismiss,
    this.onAction,
  });

  final Animation<double> remaining;
  final _Message message;
  final VoidCallback onDismiss;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final radius = BorderRadius.circular(16);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final (icon, color, status) = switch (message.type) {
      GalleryFeedbackType.success || GalleryFeedbackType.updateSuccess => (
        Icons.check_circle_rounded,
        tokens.ok,
        '操作成功',
      ),
      GalleryFeedbackType.error => (Icons.error_rounded, tokens.danger, '操作失败'),
      GalleryFeedbackType.info => (Icons.info_rounded, tokens.info, '提示'),
      GalleryFeedbackType.warning => (Icons.warning_rounded, tokens.warn, '警告'),
    };
    final title = message.title;
    return Semantics(
      container: true,
      liveRegion: true,
      explicitChildNodes: true,
      onDismiss: message.loading ? null : onDismiss,
      label: message.type == GalleryFeedbackType.updateSuccess
          ? message.message
          : '${title ?? status}，${message.message}',
      child: DecoratedBox(
        key: const ValueKey('gallery-feedback'),
        decoration: BoxDecoration(
          color: tokens.feedbackSurface,
          borderRadius: radius,
          boxShadow: tokens.shadows(GalleryElevation.card),
        ),
        child: Material(
          color: tokens.feedbackSurface,
          animationDuration: Duration.zero,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: tokens.action.withValues(alpha: .28)),
          ),
          child: Stack(
            children: [
              if (!message.loading)
                Positioned.fill(
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: remaining,
                      builder: (context, child) => FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: reduced ? 1 : remaining.value,
                        child: child,
                      ),
                      child: ColoredBox(
                        key: const ValueKey('update-countdown-fill'),
                        color: tokens.updateCountdownFill,
                      ),
                    ),
                  ),
                ),
              SingleChildScrollView(
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(width: 12),
                      ExcludeSemantics(
                        child: message.loading
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 20,
                                ),
                                child: SizedBox.square(
                                  dimension: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: tokens.action,
                                  ),
                                ),
                              )
                            : Icon(icon, color: color, size: 26),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: ExcludeSemantics(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (title != null && title != message.message)
                                  Text(
                                    title,
                                    style: GalleryTypography.feedback.copyWith(
                                      color: tokens.text,
                                    ),
                                  ),
                                Text(
                                  message.message,
                                  style: GalleryTypography.feedback.copyWith(
                                    color: tokens.text,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (message.actionLabel != null)
                        Center(
                          child: TextButton(
                            key: const ValueKey('gallery-feedback-action'),
                            onPressed: onAction,
                            style: TextButton.styleFrom(
                              foregroundColor: tokens.action,
                              minimumSize: const Size(48, 44),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              shape: GalleryGeometry.buttonShape,
                              textStyle: GalleryTypography.feedback,
                            ),
                            child: Text(message.actionLabel!),
                          ),
                        ),
                      if (!message.loading)
                        SizedBox(
                          width: 56,
                          child: Material(
                            type: MaterialType.transparency,
                            child: Semantics(
                              label: '关闭提示',
                              child: IconButton(
                                key: const ValueKey('gallery-feedback-dismiss'),
                                onPressed: onDismiss,
                                icon: Icon(
                                  Icons.close_rounded,
                                  color: tokens.muted,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
