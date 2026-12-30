import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../shared/presentation/system_bars.dart';
import 'gallery_motion.dart';
import 'gallery_popup_drag.dart';

/// A route whose surface is painted by [buildGalleryPopupTransition].
///
/// Both the Gallery overlay route and [GalleryDialogRoute] share the centered
/// reveal; the flag lets that single transition skip clipping and scaling when
/// the platform asks for reduced motion.
abstract interface class GalleryPopupMotionRoute {
  bool get reducePopupMotion;
}

Future<T?> showGalleryDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useSurfaceTransition = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push(
    GalleryDialogRoute<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
      useSurfaceTransition: useSurfaceTransition,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
    ),
  );
}

class GalleryDialogRoute<T> extends DialogRoute<T>
    implements GalleryPopupMotionRoute {
  GalleryDialogRoute({
    required super.context,
    required super.builder,
    super.barrierDismissible,
    super.themes,
    this.useSurfaceTransition = false,
  }) : _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false,
       super(
         barrierColor: DialogTheme.of(context).barrierColor ?? Colors.black54,
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
       );

  final bool _reduceMotion;
  final bool useSurfaceTransition;

  @override
  bool get reducePopupMotion => _reduceMotion;
  final _dragProgress = ValueNotifier(0.0);
  AnimationStatusListener? _settleListener;
  AnimationStatusListener? _cancelListener;
  bool _predictiveBack = false;

  @override
  bool get popGestureInProgress =>
      _predictiveBack || super.popGestureInProgress;

  @override
  Duration get transitionDuration =>
      _reduceMotion ? Duration.zero : GalleryMotion.popupEnter;

  @override
  Duration get reverseTransitionDuration =>
      _reduceMotion ? Duration.zero : GalleryMotion.popupExit;

  @override
  bool get popGestureEnabled =>
      _dragProgress.value == 0 && !_predictiveBack && super.popGestureEnabled;

  @override
  void handleStartBackGesture({double progress = 0.0}) {
    // Drive this dialog only. Starting a navigator user gesture would rebuild
    // the Gallery host and drop the page scroll position underneath.
    _predictiveBack = true;
    controller?.value = progress;
  }

  @override
  void handleUpdateBackGestureProgress({required double progress}) {
    if (!isCurrent || !_predictiveBack) return;
    controller?.value = progress;
  }

  void _stopPredictiveBack() {
    _predictiveBack = false;
  }

  @override
  void handleCancelBackGesture() {
    if (!_predictiveBack) return;
    final motion = controller;
    if (motion == null || !isActive) {
      _stopPredictiveBack();
      return;
    }
    if (motion.isCompleted) {
      _stopPredictiveBack();
      return;
    }
    motion.animateTo(
      1,
      duration: transitionDuration * (1 - motion.value),
      curve: GalleryMotion.popupEnterCurve,
    );
    void settle(AnimationStatus status) {
      if (status != AnimationStatus.completed &&
          status != AnimationStatus.dismissed) {
        return;
      }
      motion.removeStatusListener(settle);
      _cancelListener = null;
      _stopPredictiveBack();
    }

    if (_cancelListener case final previous?) {
      motion.removeStatusListener(previous);
    }
    _cancelListener = settle;
    motion.addStatusListener(settle);
  }

  @override
  void handleCommitBackGesture() {
    final owner = navigator;
    final motion = controller;
    if (owner == null ||
        motion == null ||
        !popGestureInProgress ||
        _settleListener != null) {
      return;
    }
    if (!isCurrent) {
      _stopPredictiveBack();
      if (owner.userGestureInProgress) owner.didStopUserGesture();
      return;
    }
    final progress = motion.value;
    owner.pop();
    if (progress > 0 && reverseTransitionDuration > Duration.zero) {
      motion.animateBack(0, duration: reverseTransitionDuration * progress);
    }
    if (motion.isAnimating) {
      void settle(AnimationStatus status) {
        if (status != AnimationStatus.dismissed) return;
        motion.removeStatusListener(settle);
        _settleListener = null;
        _stopPredictiveBack();
        if (owner.mounted && owner.userGestureInProgress) {
          owner.didStopUserGesture();
        }
      }

      _settleListener = settle;
      motion.addStatusListener(settle);
    } else {
      _stopPredictiveBack();
      if (owner.userGestureInProgress) owner.didStopUserGesture();
    }
  }

  @override
  Widget buildModalBarrier() => AnimatedBuilder(
    animation: Listenable.merge([animation!, _dragProgress]),
    builder: (context, _) {
      final scrim = Color.lerp(
        Colors.transparent,
        barrierColor,
        (1 - _dragProgress.value) * galleryPopupScrimProgress(animation!, this),
      );
      final barrier = ModalBarrier(
        color: scrim,
        dismissible: barrierDismissible,
        semanticsLabel: barrierLabel,
        barrierSemanticsDismissible: semanticsDismissible,
      );
      if (scrim == null || scrim.a == 0) return barrier;
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: gallerySystemBars(
          Color.alphaBlend(scrim, Theme.of(context).scaffoldBackgroundColor),
        ),
        child: barrier,
      );
    },
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => AnimatedBuilder(
    animation: animation,
    child: RepaintBoundary(child: child),
    builder: (context, child) {
      final exiting = animation.status == AnimationStatus.reverse;
      return IgnorePointer(
        ignoring: exiting,
        child: ExcludeFocus(
          excluding: exiting,
          child: ExcludeSemantics(
            excluding: exiting && !popGestureInProgress,
            child: useSurfaceTransition || _reduceMotion
                ? child!
                : buildGalleryPopupTransition(this, animation, child!),
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    if (_settleListener case final listener?) {
      controller?.removeStatusListener(listener);
    }
    if (_cancelListener case final listener?) {
      controller?.removeStatusListener(listener);
    }
    _predictiveBack = false;
    _dragProgress.dispose();
    super.dispose();
  }
}

/// Reuse the Material dialog's safe-area and keyboard layout while moving the
/// painted surface and its content together during a drag.
class GalleryPanelDialog extends StatelessWidget {
  const GalleryPanelDialog({
    super.key,
    required this.child,
    this.backgroundColor,
    this.alignment,
    this.insetPadding,
    this.shape,
    this.clipBehavior,
  });

  final Widget child;
  final Color? backgroundColor;
  final AlignmentGeometry? alignment;
  final EdgeInsets? insetPadding;
  final ShapeBorder? shape;
  final Clip? clipBehavior;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dialog = DialogTheme.of(context);
    final surface = Material(
      type: MaterialType.card,
      color:
          backgroundColor ??
          dialog.backgroundColor ??
          theme.colorScheme.surfaceContainerHigh,
      elevation: dialog.elevation ?? 6,
      shadowColor: dialog.shadowColor,
      surfaceTintColor: dialog.surfaceTintColor,
      shape:
          shape ??
          dialog.shape ??
          const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(24)),
          ),
      clipBehavior: clipBehavior ?? dialog.clipBehavior ?? Clip.antiAlias,
      child: child,
    );
    final route = ModalRoute.of(context);
    Widget panel = surface;
    if (route is GalleryDialogRoute<dynamic>) {
      if (route.barrierDismissible) {
        panel = GalleryRoutePopupDrag(
          route: route,
          onProgressChanged: (progress) => route._dragProgress.value = progress,
          child: panel,
        );
      }
      if (route.useSurfaceTransition && !route._reduceMotion) {
        panel = AnimatedBuilder(
          animation: route.animation!,
          child: panel,
          builder: (_, child) =>
              buildGalleryPopupTransition(route, route.animation!, child!),
        );
      }
    }
    return Dialog(
      alignment: alignment,
      insetPadding: insetPadding,
      // The keyboard owns its own animation. Keep each layout inside the
      // latest reported safe area, independently of popup mode transitions.
      insetAnimationDuration: Duration.zero,
      elevation: 0,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.none,
      child: panel,
    );
  }
}

class GalleryRoutePopupDrag extends StatelessWidget {
  const GalleryRoutePopupDrag({
    super.key,
    required this.route,
    required this.onProgressChanged,
    required this.child,
  });

  final ModalRoute<dynamic> route;
  final ValueChanged<double> onProgressChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animation = route.animation!;
    final navigator = route.navigator!;
    return AnimatedBuilder(
      animation: Listenable.merge([
        animation,
        navigator.userGestureInProgressNotifier,
      ]),
      child: child,
      builder: (_, child) => GalleryPopupDrag(
        enabled:
            route.isCurrent &&
            animation.isCompleted &&
            !route.popGestureInProgress &&
            route.popDisposition != RoutePopDisposition.doNotPop,
        onDismiss: () {
          if (route.isCurrent && !route.popGestureInProgress) {
            navigator.maybePop();
          }
        },
        onProgressChanged: onProgressChanged,
        child: child!,
      ),
    );
  }
}

double galleryPopupScrimProgress(
  Animation<double> animation,
  ModalRoute<dynamic> route,
) {
  if (route.popGestureInProgress) return animation.value;
  if (animation.status == AnimationStatus.reverse) {
    return GalleryMotion.popupExitCurve.flipped.transform(animation.value);
  }
  final enterFraction =
      GalleryMotion.popupScrimEnter.inMilliseconds /
      GalleryMotion.popupEnter.inMilliseconds;
  return GalleryMotion.popupEnterCurve.transform(
    (animation.value / enterFraction).clamp(0.0, 1.0),
  );
}

Widget buildGalleryPopupTransition(
  ModalRoute<dynamic> route,
  Animation<double> animation,
  Widget child,
) {
  // Reduced motion keeps the final surface: no clip, scale, offset or fade.
  final reduceMotion = switch (route) {
    GalleryPopupMotionRoute(:final reducePopupMotion) => reducePopupMotion,
    _ => false,
  };
  if (reduceMotion) return child;
  final tracking = route.popGestureInProgress;
  final closing = animation.status == AnimationStatus.reverse || tracking;
  final curve = closing
      ? GalleryMotion.popupExitCurve.flipped
      : GalleryMotion.popupEnterCurve;
  final progress = tracking
      ? animation.value
      : curve.transform(animation.value);
  final offset = closing
      ? GalleryMotion.popupExitOffset
      : GalleryMotion.popupEnterOffset;
  return _GalleryPopupTransition(
    key: const ValueKey('gallery-popup-reveal'),
    progress: progress,
    offset: offset * (1 - progress),
    child: child,
  );
}

class _GalleryPopupTransition extends SingleChildRenderObjectWidget {
  const _GalleryPopupTransition({
    super.key,
    required this.progress,
    required this.offset,
    required super.child,
  });

  final double progress;
  final double offset;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGalleryPopupTransition(progress, offset);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderGalleryPopupTransition renderObject,
  ) => renderObject.update(progress, offset);
}

/// DialogRoute includes a full-window SafeArea/Align around its Material.
/// Find the outer Material's laid-out bounds so the same reveal works for both
/// native Material dialogs and Gallery overlays without animating that layout.
class _RenderGalleryPopupTransition extends RenderProxyBox {
  _RenderGalleryPopupTransition(this._progress, this._offset);

  double _progress;
  double _offset;

  @override
  bool get alwaysNeedsCompositing => child != null;

  void update(double progress, double offset) {
    if (_progress == progress && _offset == offset) return;
    _progress = progress;
    _offset = offset;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  Rect get _surfaceBounds {
    RenderBox? surface;
    void visit(RenderObject node) {
      if (surface != null) return;
      if (node is RenderPhysicalShape || node is RenderPhysicalModel) {
        surface = node as RenderBox;
        return;
      }
      node.visitChildren(visit);
    }

    if (child == null) return Rect.zero;
    visit(child!);
    final target = surface;
    if (target == null) return Offset.zero & child!.size;
    return MatrixUtils.transformRect(
      target.getTransformTo(child),
      Offset.zero & target.size,
    );
  }

  Matrix4 get _transform {
    final center = _surfaceBounds.center;
    final scale =
        GalleryMotion.popupScale + (1 - GalleryMotion.popupScale) * _progress;
    return Matrix4.identity()
      ..translateByDouble(center.dx, center.dy + _offset, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  Rect get _revealBounds {
    final bounds = _surfaceBounds;
    return _PopupRevealClipper(_progress)
        .getClip(bounds.size)
        .shift(bounds.topLeft);
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _progress < 1 ? _revealBounds : null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || _progress <= 0) return;
    if (_progress >= 1) {
      super.paint(context, offset);
      return;
    }
    final clip = _revealBounds;
    context.pushOpacity(offset, (_progress * 255).round(), (context, offset) {
      context.pushTransform(needsCompositing, offset, _transform, (
        context,
        offset,
      ) {
        context.pushClipRect(needsCompositing, offset, clip, super.paint);
      });
    });
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.multiply(_transform);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _transform,
        position: position,
        hitTest: (result, position) =>
            _progress > 0 &&
            (_progress >= 1 || _revealBounds.contains(position)) &&
            super.hitTestChildren(result, position: position),
      );
}

/// Centered cards grow from the middle of their own height, the motion already
/// used by the delete confirmation, so every pop-up enters and leaves alike.
class _PopupRevealClipper extends CustomClipper<Rect> {
  _PopupRevealClipper(this.progress);

  final double progress;

  @override
  Rect getClip(Size size) {
    if (progress >= 1) return Rect.largest;
    return Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width,
      height:
          size.height *
          (GalleryMotion.confirmationClosedHeight +
              (1 - GalleryMotion.confirmationClosedHeight) * progress),
    );
  }

  @override
  bool shouldReclip(_PopupRevealClipper oldClipper) =>
      oldClipper.progress != progress;
}
