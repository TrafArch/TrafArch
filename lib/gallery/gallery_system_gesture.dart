import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Pointer positions are global logical pixels. The nearest MediaQuery may
/// describe only a fold pane or the content beside an expanded rail.
bool galleryAllowsDrag(BuildContext context, PointerEvent event) {
  if (event.kind != PointerDeviceKind.touch) return true;
  final view = View.of(context);
  final bounds = Offset.zero & (view.physicalSize / view.devicePixelRatio);
  final reserved = EdgeInsets.fromViewPadding(
    view.systemGestureInsets,
    view.devicePixelRatio,
  );
  return reserved.deflateRect(bounds).contains(event.position);
}

class _ContentDrag extends HorizontalDragGestureRecognizer {
  _ContentDrag(this.context);
  final BuildContext context;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      galleryAllowsDrag(context, event) && super.isPointerAllowed(event);
}

/// Decline edge touches before entering the drag arena. Taps and vertical
/// scrolling still work, and an interior drag can finish across an edge.
class GalleryHorizontalDrag extends StatelessWidget {
  const GalleryHorizontalDrag({
    super.key,
    required this.child,
    this.behavior,
    this.excludeFromSemantics = false,
    this.dragStartBehavior = DragStartBehavior.start,
    this.onHorizontalDragDown,
    this.onHorizontalDragStart,
    this.onHorizontalDragUpdate,
    this.onHorizontalDragEnd,
    this.onHorizontalDragCancel,
  });

  final Widget child;
  final HitTestBehavior? behavior;
  final bool excludeFromSemantics;
  final DragStartBehavior dragStartBehavior;
  final GestureDragDownCallback? onHorizontalDragDown;
  final GestureDragStartCallback? onHorizontalDragStart;
  final GestureDragUpdateCallback? onHorizontalDragUpdate;
  final GestureDragEndCallback? onHorizontalDragEnd;
  final GestureDragCancelCallback? onHorizontalDragCancel;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: behavior,
    excludeFromSemantics: excludeFromSemantics,
    semantics: excludeFromSemantics ? null : _DragSemantics(this),
    gestures: {
      if (onHorizontalDragUpdate != null)
        _ContentDrag: GestureRecognizerFactoryWithHandlers<_ContentDrag>(
          () => _ContentDrag(context),
          (drag) => drag
            ..onDown = onHorizontalDragDown
            ..onStart = onHorizontalDragStart
            ..onUpdate = onHorizontalDragUpdate
            ..onEnd = onHorizontalDragEnd
            ..onCancel = onHorizontalDragCancel
            ..dragStartBehavior = dragStartBehavior
            ..multitouchDragStrategy = ScrollConfiguration.of(context)
                .getMultitouchDragStrategy(context)
            ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context),
        ),
    },
    child: child,
  );
}

// RawGestureDetector's default semantics only recognize the exact Flutter
// recognizer type. Accessibility actions have no physical touch origin.
class _DragSemantics extends SemanticsGestureDelegate {
  const _DragSemantics(this.widget);
  final GalleryHorizontalDrag widget;

  @override
  void assignSemantics(RenderSemanticsGestureHandler renderObject) {
    renderObject.onHorizontalDragUpdate = widget.onHorizontalDragUpdate == null
        ? null
        : (details) {
            widget.onHorizontalDragStart?.call(DragStartDetails());
            widget.onHorizontalDragUpdate!(details);
            widget.onHorizontalDragEnd?.call(
              DragEndDetails(primaryVelocity: 0),
            );
          };
  }
}
