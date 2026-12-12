import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'gallery_motion.dart';

/// Adds downward touch dismissal to a centered or near-full popup panel.
///
/// Wrap the panel itself so the threshold uses its laid-out height. Keep
/// [enabled] false while the route enters, exits, or handles predictive back.
/// Use the route's existing close handler for [onDismiss]. A committed drag
/// keeps its final position and progress for the route's exit transition.
///
/// Descendant vertical scrollables using the inherited [ScrollConfiguration]
/// keep their gesture recognizers. A downward drag may move the panel when
/// the active scrollable and its enclosing vertical scrollables start at the
/// leading edge. A drag used to scroll back to the leading edge belongs to the
/// scrollable for its full lifetime.
class GalleryPopupDrag extends StatefulWidget {
  const GalleryPopupDrag({
    super.key,
    required this.child,
    required this.onDismiss,
    this.onProgressChanged,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback onDismiss;

  /// Reports normalized drag progress. Multiply the route scrim by
  /// `1 - progress` to fade it in sync with the panel.
  final ValueChanged<double>? onProgressChanged;

  final bool enabled;

  @override
  State<GalleryPopupDrag> createState() => _GalleryPopupDragState();
}

class _GalleryPopupDragState extends State<GalleryPopupDrag>
    with SingleTickerProviderStateMixin {
  late final _offset = AnimationController.unbounded(vsync: this)
    ..addListener(_reportProgress);
  late ScrollBehavior _scrollBehavior;
  final _touches = <int>{};
  _PopupTouch? _touch;
  bool _committed = false;
  bool _reduceMotion = false;
  bool _progressScheduled = false;
  double _threshold = GalleryMotion.popupDismissMin;
  double _reportedProgress = 0;

  double get _progress => (_offset.value / _threshold).clamp(0.0, 1.0);

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_observeTouch);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final behavior = ScrollConfiguration.of(context);
    _scrollBehavior = behavior.copyWith(
      physics: _PopupScrollPhysics(
        _consumeScrollDelta,
        parent: behavior.getScrollPhysics(context),
      ),
    );
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduceMotion && _offset.isAnimating) _offset.value = 0;
  }

  @override
  void didUpdateWidget(GalleryPopupDrag oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled && !_committed) {
      _touch = null;
      _offset.value = 0;
    }
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_observeTouch);
    _offset.dispose();
    super.dispose();
  }

  bool _canStart(PointerDownEvent event) {
    if (!widget.enabled ||
        _committed ||
        _touches.isNotEmpty ||
        event.kind != PointerDeviceKind.touch ||
        event.buttons != kPrimaryButton) {
      return false;
    }
    final media = MediaQuery.maybeOf(context);
    final insets = media?.systemGestureInsets ?? EdgeInsets.zero;
    final size = media?.size;
    final point = event.position;
    return size == null ||
        (point.dx >= insets.left &&
            point.dx < size.width - insets.right &&
            point.dy >= insets.top &&
            point.dy < size.height - insets.bottom);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_canStart(event)) return;
    _touch = _PopupTouch(event);
  }

  void _onPointerMove(PointerMoveEvent event) {
    final touch = _touch;
    if (touch == null || touch.pointer != event.pointer) return;
    final slop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop;
    touch.move(event, slop ?? kTouchSlop);
    if (touch.downward == false) _touch = null;
  }

  void _observeTouch(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    if (event is PointerDownEvent) {
      _touches.add(event.pointer);
      if (_touches.length > 1) _finish();
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _touches.remove(event.pointer);
      if (_touch?.pointer == event.pointer) {
        _finish(release: event is PointerUpEvent ? event : null);
      }
    }
  }

  void _takeDrag(_PopupTouch touch) {
    if (touch.ownsDrag) return;
    final height = context.size!.height;
    _threshold = (height * GalleryMotion.popupDismissRatio).clamp(
      GalleryMotion.popupDismissMin,
      GalleryMotion.popupDismissMax,
    );
    _offset.stop();
    touch.ownsDrag = true;
  }

  void _onPanelDelta(DragUpdateDetails details) {
    final touch = _touch;
    if (touch == null || touch.downward != true) return;
    _takeDrag(touch);
    _offset.value = math.max(0, _offset.value + details.delta.dy);
  }

  bool _onScrollStart(ScrollStartNotification notification) {
    final touch = _touch;
    final metrics = notification.metrics;
    if (touch == null ||
        touch.ownsDrag ||
        notification.dragDetails == null ||
        metrics.axisDirection != AxisDirection.down) {
      return false;
    }
    if (metrics.pixels != metrics.minScrollExtent ||
        _hasScrolledAncestor(notification.context)) {
      _touch = null;
    }
    return false;
  }

  bool _hasScrolledAncestor(BuildContext? scrollContext) {
    if (scrollContext == null) return false;
    var scrollable = Scrollable.maybeOf(scrollContext, axis: Axis.vertical);
    while (scrollable != null &&
        identical(
          ScrollConfiguration.of(scrollable.context),
          _scrollBehavior,
        )) {
      final position = scrollable.position;
      if (position.axisDirection == AxisDirection.down &&
          position.hasContentDimensions &&
          position.pixels != position.minScrollExtent) {
        return true;
      }
      scrollable = Scrollable.maybeOf(scrollable.context, axis: Axis.vertical);
    }
    return false;
  }

  double _consumeScrollDelta(ScrollMetrics position, double delta) {
    final touch = _touch;
    if (touch == null ||
        touch.downward != true ||
        position.axisDirection != AxisDirection.down ||
        delta == 0) {
      return delta;
    }
    if (!touch.ownsDrag) {
      if (delta < 0 || position.pixels != position.minScrollExtent) {
        _touch = null;
        return delta;
      }
      _takeDrag(touch);
      touch.scrollOwner = position;
    }
    if (!identical(touch.scrollOwner, position)) return delta;

    // Scroll decorations can transform the native scroll delta. Use the
    // finger's global movement for the panel, then convert any remainder.
    final fingerDelta = touch.lastDelta.dy;
    if (fingerDelta.sign != delta.sign) return delta;
    final distance = _offset.value + fingerDelta;
    _offset.value = math.max(0, distance);
    if (distance >= 0) return 0;
    _touch = null;
    return delta * (distance / fingerDelta);
  }

  void _finish({PointerUpEvent? release}) {
    final touch = _touch;
    _touch = null;
    if (touch == null || !touch.ownsDrag || _offset.value == 0) return;

    final velocity = release != null
        ? touch.releaseVelocity(release.timeStamp)
        : Offset.zero;
    final flungDown =
        _offset.value >= kTouchSlop &&
        touch.lastDelta.dy > 0 &&
        velocity.dy >= GalleryMotion.popupDismissVelocity &&
        velocity.dy > velocity.dx.abs();
    if (release != null &&
        widget.enabled &&
        !_committed &&
        (_offset.value >= _threshold || flungDown)) {
      setState(() => _committed = true);
      widget.onDismiss();
      return;
    }

    if (_reduceMotion) {
      _offset.value = 0;
    } else {
      _offset.animateWith(_PopupRestoreSpring(_offset.value, velocity.dy));
    }
  }

  void _reportProgress() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (!_progressScheduled) {
        _progressScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _progressScheduled = false;
          if (mounted) _reportProgress();
        });
      }
      return;
    }
    final progress = _progress;
    if (progress == _reportedProgress) return;
    _reportedProgress = progress;
    widget.onProgressChanged?.call(progress);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _onPointerDown,
    onPointerMove: _onPointerMove,
    child: AnimatedBuilder(
      animation: _offset,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, _reduceMotion ? 0 : _offset.value),
        child: Opacity(
          opacity: 1 - GalleryMotion.popupDragFade * _progress,
          child: child,
        ),
      ),
      child: AbsorbPointer(
        absorbing: _committed,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          gestures: <Type, GestureRecognizerFactory>{
            _PopupVerticalDrag:
                GestureRecognizerFactoryWithHandlers<_PopupVerticalDrag>(
                  () => _PopupVerticalDrag(),
                  (recognizer) {
                    recognizer
                      ..canStart = _canStart
                      ..isDownward = (() => _touch?.downward == true)
                      ..onUpdate = _onPanelDelta;
                  },
                ),
          },
          child: NotificationListener<ScrollStartNotification>(
            onNotification: _onScrollStart,
            child: ScrollConfiguration(
              behavior: _scrollBehavior,
              child: widget.child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _PopupTouch {
  _PopupTouch(PointerDownEvent event)
    : pointer = event.pointer,
      origin = event.position,
      _tracker = VelocityTracker.withKind(event.kind),
      _lastMove = event.timeStamp {
    _tracker.addPosition(event.timeStamp, event.position);
  }

  final int pointer;
  final Offset origin;
  final VelocityTracker _tracker;
  Duration _lastMove;
  Offset lastDelta = Offset.zero;
  bool? downward;
  bool ownsDrag = false;
  ScrollMetrics? scrollOwner;

  void move(PointerMoveEvent event, double slop) {
    lastDelta = event.delta;
    _lastMove = event.timeStamp;
    _tracker.addPosition(event.timeStamp, event.position);
    final displacement = event.position - origin;
    if (downward == null &&
        math.max(displacement.dx.abs(), displacement.dy.abs()) > slop) {
      downward = displacement.dy > displacement.dx.abs();
    }
  }

  Offset releaseVelocity(Duration releaseTime) =>
      releaseTime - _lastMove > GalleryMotion.popupFlingSampleMaxAge
      ? Offset.zero
      : _tracker.getVelocity().pixelsPerSecond;
}

class _PopupVerticalDrag extends VerticalDragGestureRecognizer {
  _PopupVerticalDrag()
    : super(supportedDevices: const {PointerDeviceKind.touch}) {
    dragStartBehavior = DragStartBehavior.down;
    onlyAcceptDragOnThreshold = true;
  }

  late bool Function(PointerDownEvent) canStart;
  late bool Function() isDownward;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event is PointerDownEvent &&
      canStart(event) &&
      super.isPointerAllowed(event);

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) =>
      isDownward() &&
      super.hasSufficientGlobalDistanceToAccept(
        pointerDeviceKind,
        deviceTouchSlop,
      );
}

// The winning scroll recognizer supplies deltas here. Consume only motion at
// its leading edge, then let the same scrollable use any remainder on reversal.
class _PopupScrollPhysics extends ScrollPhysics {
  const _PopupScrollPhysics(this.consume, {super.parent});

  final double Function(ScrollMetrics, double) consume;

  @override
  _PopupScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _PopupScrollPhysics(consume, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    final remaining = consume(position, offset);
    return remaining == 0
        ? 0
        : super.applyPhysicsToUserOffset(position, remaining);
  }
}

class _PopupRestoreSpring extends SpringSimulation {
  _PopupRestoreSpring(double distance, double velocity)
    : super(
        SpringDescription(
          mass: 1,
          stiffness: _rate * _rate,
          damping: 2 * _rate,
        ),
        distance,
        0,
        velocity.clamp(-_rate * distance, _rate * distance),
        snapToEnd: true,
      );

  static final _seconds =
      GalleryMotion.popupRestore.inMicroseconds /
      Duration.microsecondsPerSecond;
  // Critical damping brings the panel close to rest by the deadline.
  static final _rate = 8 / _seconds;

  @override
  bool isDone(double time) => time >= _seconds;
}
