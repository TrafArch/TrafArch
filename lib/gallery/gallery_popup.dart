import 'package:flutter/material.dart';

import 'gallery_motion.dart';
import 'gallery_popup_drag.dart';

Future<T?> showGalleryDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  bool useSurfaceTransition = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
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

class GalleryDialogRoute<T> extends DialogRoute<T> {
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
  final _dragProgress = ValueNotifier(0.0);
  AnimationStatusListener? _settleListener;

  @override
  Duration get transitionDuration =>
      _reduceMotion ? Duration.zero : GalleryMotion.popupEnter;

  @override
  Duration get reverseTransitionDuration =>
      _reduceMotion ? Duration.zero : GalleryMotion.popupExit;

  @override
  bool get popGestureEnabled =>
      _dragProgress.value == 0 && super.popGestureEnabled;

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
      owner.didStopUserGesture();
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
        if (owner.mounted) owner.didStopUserGesture();
      }

      _settleListener = settle;
      motion.addStatusListener(settle);
    } else {
      owner.didStopUserGesture();
    }
  }

  @override
  Widget buildModalBarrier() => AnimatedBuilder(
    animation: Listenable.merge([animation!, _dragProgress]),
    builder: (context, _) => ModalBarrier(
      color: Color.lerp(
        Colors.transparent,
        barrierColor,
        (1 - _dragProgress.value) * galleryPopupScrimProgress(animation!, this),
      ),
      dismissible: barrierDismissible,
      semanticsLabel: barrierLabel,
      barrierSemanticsDismissible: semanticsDismissible,
    ),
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
  return Opacity(
    opacity: progress,
    child: Transform.translate(
      offset: Offset(0, offset * (1 - progress)),
      child: Transform.scale(
        scale:
            GalleryMotion.popupScale +
            (1 - GalleryMotion.popupScale) * progress,
        child: child,
      ),
    ),
  );
}
