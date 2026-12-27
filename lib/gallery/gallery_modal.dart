part of 'gallery_app.dart';

enum _GalleryModalPresentation { sheet, drawer, dialog, menu }

bool _usesAdaptiveModalShell(GalleryOverlay overlay) => switch (overlay) {
  GalleryOverlay.contributors ||
  GalleryOverlay.licenseDetail ||
  GalleryOverlay.trip ||
  GalleryOverlay.annualLetter => true,
  _ => false,
};

@immutable
class _GalleryDrawerSizing {
  const _GalleryDrawerSizing({
    required this.minimum,
    required this.preferred,
    required this.maximum,
    required this.maxRatio,
  });

  final double minimum, preferred, maximum, maxRatio;

  double? resolve(double available, double textScale) {
    final limit = math.min(
      maximum,
      math.min(available * maxRatio, available - 280),
    );
    final readable = minimum * textScale;
    if (limit < readable) return null;
    return (preferred * textScale).clamp(readable, limit);
  }
}

class _GalleryModalLayout {
  const _GalleryModalLayout(this.presentation, {this.drawerWidth = 0});

  factory _GalleryModalLayout.resolve(
    BuildContext context,
    GalleryOverlay overlay,
  ) {
    if (overlay == GalleryOverlay.cardMenu ||
        overlay == GalleryOverlay.source ||
        overlay == GalleryOverlay.mode ||
        overlay == GalleryOverlay.annualYear) {
      return const _GalleryModalLayout(_GalleryModalPresentation.menu);
    }
    if (!overlay.isBottomSheet) {
      return const _GalleryModalLayout(_GalleryModalPresentation.dialog);
    }
    final sizing = switch (overlay) {
      GalleryOverlay.contributors => const _GalleryDrawerSizing(
        minimum: 300,
        preferred: 340,
        maximum: 420,
        maxRatio: .38,
      ),
      GalleryOverlay.licenseDetail ||
      GalleryOverlay.annualLetter => const _GalleryDrawerSizing(
        minimum: 360,
        preferred: 500,
        maximum: 640,
        maxRatio: .55,
      ),
      GalleryOverlay.trip => const _GalleryDrawerSizing(
        minimum: 340,
        preferred: 440,
        maximum: 560,
        maxRatio: .48,
      ),
      _ => null,
    };
    final media = MediaQuery.of(context);
    // The keyboard resizes the surface without changing its presentation.
    final safe = media.viewPadding;
    final width = media.size.width - safe.horizontal;
    if (sizing != null && _GalleryRailScope.activeOf(context)) {
      final textScale = math.max(1.0, media.textScaler.scale(15) / 15);
      final drawerWidth = sizing.resolve(width, textScale);
      if (drawerWidth != null) {
        return _GalleryModalLayout(
          _GalleryModalPresentation.drawer,
          drawerWidth: drawerWidth,
        );
      }
    }
    return const _GalleryModalLayout(_GalleryModalPresentation.sheet);
  }

  final _GalleryModalPresentation presentation;
  final double drawerWidth;
  bool get isDrawer => presentation == _GalleryModalPresentation.drawer;
  bool get isSheet => presentation == _GalleryModalPresentation.sheet;
}
