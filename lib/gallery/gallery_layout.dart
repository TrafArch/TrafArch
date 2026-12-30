import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../platform/window/window_insets.dart';
import '../shared/presentation/adaptive_layout.dart';

/// Stable bottom inset for content that must stay above the gesture bar.
///
/// [MediaQueryData.padding] drops to 0 when the keyboard covers the bar, and
/// some hosts report it as 0 even while [MediaQueryData.viewPadding] or the
/// system gesture area is non-zero. Keyboard height is subtracted once.
double galleryBottomSafeInset(
  MediaQueryData media, {
  double reportedBottom = 0,
}) {
  final stable = math.max(
    reportedBottom,
    math.max(
      media.viewPadding.bottom,
      math.max(media.padding.bottom, media.systemGestureInsets.bottom),
    ),
  );
  return math.max(0, stable - media.viewInsets.bottom);
}

/// Publish the stable bottom inset through both padding and viewPadding so
/// SafeArea, list padding, and [GalleryNavigationLayout] share one value.
MediaQueryData applyGalleryBottomSafeInset(
  MediaQueryData media, {
  double reportedBottom = 0,
}) {
  final stable = math.max(
    reportedBottom,
    math.max(
      media.viewPadding.bottom,
      math.max(media.padding.bottom, media.systemGestureInsets.bottom),
    ),
  );
  return media.copyWith(
    viewPadding: media.viewPadding.copyWith(bottom: stable),
    padding: media.padding.copyWith(
      bottom: math.max(0, stable - media.viewInsets.bottom),
    ),
  );
}

/// Geometry belongs to the current Flutter window, never the physical display.
@immutable
class GalleryWindowLayout {
  GalleryWindowLayout(MediaQueryData media) : bounds = _largestPane(media);

  static const readingWidth = 720.0;
  final Rect bounds;

  static Rect _largestPane(MediaQueryData media) {
    final panes = DisplayFeatureSubScreen.subScreensInBounds(
      Offset.zero & media.size,
      DisplayFeatureSubScreen.avoidBounds(media),
    ).where((rect) => !rect.isEmpty).toList();
    panes.sort((a, b) {
      final area = (b.width * b.height).compareTo(a.width * a.height);
      if (area != 0) return area;
      final left = a.left.compareTo(b.left);
      return left != 0 ? left : a.top.compareTo(b.top);
    });
    return panes.isEmpty ? Offset.zero & media.size : panes.first;
  }
}

/// Keep Navigator, its barriers, and all route overlays in the same sub-screen.
/// The wrapper and child keep their identity when the window changes shape.
class GalleryWindow extends StatelessWidget {
  const GalleryWindow({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => FoldableDisplayScope(
    child: _GalleryBottomInsetScope(
      child: Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          final rect = GalleryWindowLayout(media).bounds;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              rect.left,
              rect.top,
              media.size.width - rect.right,
              media.size.height - rect.bottom,
            ),
            child: MediaQuery(
              data: media.removeDisplayFeatures(rect).copyWith(size: rect.size),
              child: SizedBox.expand(
                key: const ValueKey('gallery-safe-window'),
                child: child,
              ),
            ),
          );
        },
      ),
    ),
  );
}

// Keep the visual bar separate from the larger protected gesture region.
class _NavigationInset extends InheritedWidget {
  const _NavigationInset(this.bottom, {required super.child});
  final double bottom;

  @override
  bool updateShouldNotify(_NavigationInset oldWidget) =>
      bottom != oldWidget.bottom;
}

class _GalleryBottomInsetScope extends StatefulWidget {
  const _GalleryBottomInsetScope({required this.child});
  final Widget child;

  @override
  State<_GalleryBottomInsetScope> createState() =>
      _GalleryBottomInsetScopeState();
}

class _GalleryBottomInsetScopeState extends State<_GalleryBottomInsetScope>
    with WidgetsBindingObserver {
  double _reportedBottom = 0;
  int _query = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshReportedBottom();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => _refreshReportedBottom();

  Future<void> _refreshReportedBottom() async {
    final query = ++_query;
    final physical = await WindowInsets.bottomPhysicalPixels();
    if (!mounted || query != _query) return;
    final ratio = View.of(context).devicePixelRatio;
    final logical = ratio == 0 ? 0.0 : physical / ratio;
    if (logical == _reportedBottom) return;
    setState(() => _reportedBottom = logical);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return _NavigationInset(
      media.viewPadding.bottom,
      child: MediaQuery(
        data: applyGalleryBottomSafeInset(
          media,
          reportedBottom: _reportedBottom,
        ),
        child: widget.child,
      ),
    );
  }
}

class GalleryReadingSurface extends StatelessWidget {
  const GalleryReadingSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: GalleryWindowLayout.readingWidth,
      ),
      child: child,
    ),
  );
}

/// Root coordinate space: Scaffold handles IME; only remaining safe area is added.
@immutable
class GalleryNavigationLayout {
  factory GalleryNavigationLayout.of(
    BuildContext context, {
    required bool docked,
    required bool sideRail,
  }) => GalleryNavigationLayout(
    MediaQuery.of(context),
    docked: docked,
    sideRail: sideRail,
    visualBottom: context
        .dependOnInheritedWidgetOfExactType<_NavigationInset>()
        ?.bottom,
  );

  GalleryNavigationLayout(
    MediaQueryData media, {
    required this.docked,
    this.sideRail = false,
    double? visualBottom,
  }) : safeBottom = galleryBottomSafeInset(media),
       _visualBottom = math.max(
         0,
         (visualBottom ?? media.viewPadding.bottom) - media.viewInsets.bottom,
       ),
       extraHeight = math.max(0, media.textScaler.scale(14) / 14 - 1) * 20;
  final bool docked, sideRail;
  final double _visualBottom;
  final double safeBottom, extraHeight;
  double get contentHeight => (docked ? 65 : 62) + extraHeight;
  // A wider gesture area consumes the decorative gap before lifting the bar.
  double get bottomSpace {
    final visual = math.min(_visualBottom, safeBottom);
    final gap = docked ? (visual > 0 ? 8 : 0) : 18;
    return math.max(safeBottom, visual + gap);
  }

  double get occupiedHeight =>
      sideRail ? safeBottom : contentHeight + bottomSpace;
  double get listBottom => occupiedHeight + 16;
  double get toastBottom => occupiedHeight + 12;

  static bool showsRail(MediaQueryData media) =>
      // Use the existing ITGSA/Android wide-window threshold on the active pane.
      media.size.width - media.viewPadding.horizontal >= 840 &&
      media.size.height - media.viewPadding.vertical >= 480;
}
