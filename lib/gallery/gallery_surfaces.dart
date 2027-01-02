part of 'gallery_app.dart';

/// The navigator and route bodies remain mounted when the user changes
/// surfaces. Only the canvas, its labels and the surfaces listen to this scope.
class _AppearanceScope extends InheritedNotifier<GalleryAppearancePreferences> {
  const _AppearanceScope({required super.notifier, required super.child});

  static GalleryAppearancePreferences of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppearanceScope>()!.notifier!;
}

/// Paint the photo behind the Scaffold so it keeps its framing above the IME.
/// Each opaque route owns its canvas, including during predictive back.
class _GalleryPageScaffold extends StatelessWidget {
  const _GalleryPageScaffold({required this.body});
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final appearance = _AppearanceScope.of(context);
    final t = Theme.of(context).extension<GalleryTokens>()!;
    final image = appearance.background;
    final visible = image != null && appearance.opacity > 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (visible)
          RepaintBoundary(
            child: ColoredBox(
              color: t.canvas,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Opacity(
                    opacity: appearance.opacity,
                    child: Image.memory(
                      image.bytes,
                      key: const ValueKey('gallery-background-image'),
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                  // Keep controls and system bar icons readable even at 0%.
                  Align(
                    alignment: Alignment.topCenter,
                    child: _edge(
                      t.canvas,
                      MediaQuery.paddingOf(context).top + 108,
                      true,
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: _edge(
                      t.canvas,
                      MediaQuery.viewPaddingOf(context).bottom + 48,
                      false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        Scaffold(
          backgroundColor: visible ? Colors.transparent : t.canvas,
          resizeToAvoidBottomInset: true,
          body: BackdropGroup(child: body),
        ),
      ],
    );
  }

  Widget _edge(Color canvas, double height, bool top) => SizedBox(
    height: height,
    width: double.infinity,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          colors: [
            canvas.withValues(alpha: .98),
            canvas.withValues(alpha: .84),
            canvas.withValues(alpha: 0),
          ],
          stops: const [0, .55, 1],
        ),
      ),
    ),
  );
}

/// Titles and status lines that normally sit directly on canvas need their
/// own backing over an arbitrary photo. The photo outside stays unmodified.
class _CanvasLabel extends StatelessWidget {
  const _CanvasLabel(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final appearance = _AppearanceScope.of(context);
    if (appearance.background == null) return child;
    final t = Theme.of(context).extension<GalleryTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.canvas.withValues(alpha: t.highContrast ? 1 : .96),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: child,
      ),
    );
  }
}

/// Preserve the original shape, ink, hit target and layer ordering. In
/// particular, never put a filter or opacity layer around the foreground.
class _GallerySurface extends StatelessWidget {
  const _GallerySurface({
    this.surfaceKey,
    required this.color,
    this.shape = const RoundedRectangleBorder(),
    this.clipBehavior = Clip.antiAlias,
    required this.child,
  });
  final Key? surfaceKey;
  final Color color;
  final RoundedRectangleBorder shape;
  final Clip clipBehavior;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final active = _SurfaceFinish.enabled(context);
    return Stack(
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: [
        if (active)
          Positioned.fill(
            child: ClipRRect(
              borderRadius: shape.borderRadius,
              child: _SurfaceFinish(color),
            ),
          ),
        Material(
          key: surfaceKey,
          color: active ? Colors.transparent : color,
          shape: shape,
          clipBehavior: clipBehavior,
          child: child,
        ),
      ],
    );
  }
}

/// Mica uses a static mix of the selected wallpaper and the current theme.
/// Acrylic samples what is actually behind each clipped surface.
class _SurfaceFinish extends StatelessWidget {
  const _SurfaceFinish(this.base, {this.foreground, this.grouped = true});

  final Color base;
  final Color? foreground;
  final bool grouped;

  static bool enabled(BuildContext context) =>
      _AppearanceScope.of(context).material != GalleryMaterial.none &&
      !Theme.of(context).extension<GalleryTokens>()!.highContrast;

  // Bound the darkest possible light surface and the lightest possible dark
  // one. Outside the blur, the user's image still has its exact opacity.
  Color _legible(GalleryTokens tokens, Color shade) {
    final ink = foreground ?? tokens.muted;
    final extreme = ink.computeLuminance() > base.computeLuminance()
        ? Colors.white
        : Colors.black;
    for (var step = 0; step < 8; step++) {
      final candidate = Color.lerp(shade, base, step / 8)!;
      final fill = Color.alphaBlend(candidate, extreme);
      if (GalleryColorSpace.contrast(ink, fill) >= 4.5) {
        return candidate;
      }
    }
    return base;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<GalleryTokens>()!;
    final appearance = _AppearanceScope.of(context);
    final mode = appearance.material;
    final alt = mode == GalleryMaterial.micaAlt;
    final acrylic = mode == GalleryMaterial.acrylic;
    final tint = appearance.background?.tint;
    final accent = tint == null
        ? t.action
        : Color.alphaBlend(
            tint.withValues(alpha: tint.a * appearance.opacity),
            t.action,
          );
    final mixed = Color.lerp(base, accent, alt ? .17 : .065)!;
    final top = Color.lerp(mixed, base, alt ? .12 : .52)!;
    final bottom = Color.lerp(mixed, t.action, alt ? .04 : .018)!;
    final finish = DecoratedBox(
      key: ValueKey('surface-${mode.label}'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          // Adjacent rows in a grouped ticket meet without a tint seam.
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            _legible(t, top.withValues(alpha: acrylic ? .84 : 1)),
            _legible(t, bottom.withValues(alpha: acrylic ? .72 : 1)),
          ],
        ),
      ),
    );
    if (!acrylic) return finish;
    final blur = ImageFilter.blur(sigmaX: 16, sigmaY: 16);
    return grouped
        ? BackdropFilter.grouped(filter: blur, child: finish)
        : BackdropFilter(filter: blur, child: finish);
  }
}
