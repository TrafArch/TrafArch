part of 'gallery_app.dart';

bool _isBrtLine(String? line) => line?.trim().toUpperCase() == 'BRT';

class _GalleryRailLineCatalogScope
    extends InheritedNotifier<ValueListenable<DownloadedVisualPack?>> {
  _GalleryRailLineCatalogScope({required this.catalog, required super.child})
    : super(notifier: catalog == null ? downloadedVisualSnapshot : null);

  final GalleryRailLineCatalog? catalog;

  static GalleryRailLineCatalog? of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_GalleryRailLineCatalogScope>();
    if (scope == null || scope.catalog != null) return scope?.catalog;
    final pack = scope.notifier!.value;
    if (pack != null) return GalleryRailLineCatalog.fromDownloaded(pack);
    // Only a visible badge needs this read. Simultaneous requests, including
    // city logos, share the store's pending load.
    unawaited(loadDownloadedVisualPack());
    return null;
  }

  @override
  bool updateShouldNotify(_GalleryRailLineCatalogScope oldWidget) =>
      catalog != oldWidget.catalog;
}

class _GalleryRailLineBadge extends StatelessWidget {
  const _GalleryRailLineBadge({
    super.key,
    required this.line,
    this.cityCode,
    this.cityName,
    this.citySystem,
    this.labelFallback,
    this.darkTicket = false,
  });

  final String line;
  final String? cityCode;
  final String? cityName;
  final String? citySystem;
  final Widget? labelFallback;
  final bool darkTicket;

  Widget _label(Color background, Color foreground) => DecoratedBox(
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Text(
        line,
        style: GalleryJourneyTypography.line.copyWith(color: foreground),
      ),
    ),
  );

  Widget _coloredLabel(Color background) {
    final luminance = background.computeLuminance() + .05;
    final foreground = luminance / .05 >= 1.05 / luminance
        ? Colors.black
        : Colors.white;
    return _label(background, foreground);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = theme.extension<GalleryTokens>()!;
    late final neutral =
        labelFallback ??
        (darkTicket
            ? _label(_BusinessInk.smoke, _BusinessInk.gold)
            : _label(tokens.tripBadgeRail, tokens.tripBadgeOnRail));
    if (cityCode == null && cityName == null) return neutral;
    final catalog = _GalleryRailLineCatalogScope.of(context);
    if (catalog == null) return neutral;
    final code = catalog.tuCode(cityCode, cityName, citySystem);
    if (code == null) return neutral;
    final label = catalog.lineKey(code, line);
    Widget fallback() {
      if (labelFallback != null) return neutral;
      final approved = catalog.approvedColor(code, label);
      if (approved != null) return _coloredLabel(approved);
      final color = catalog.paletteColor(code, label);
      return color == null ? neutral : _coloredLabel(color);
    }

    final icon = catalog.icon(code, label);
    if (icon == null) return fallback();
    final path = darkTicket || theme.brightness == Brightness.dark
        ? icon.darkPath ?? icon.path
        : icon.path;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final width = math.min(
          math.min(60 * scale, constraints.maxWidth),
          24 * scale * icon.aspectRatio,
        );
        final height = width / icon.aspectRatio;
        Widget svg(String path) {
          Widget onError() => path == icon.path ? fallback() : svg(icon.path);
          final data = catalog.downloadedLineSvg(path);
          if (data == null) return onError();
          return SvgPicture.memory(
            data,
            key: ObjectKey(data),
            width: width,
            height: height,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            placeholderBuilder: labelFallback == null ? null : (_) => neutral,
            errorBuilder: (_, _, _) => onError(),
          );
        }

        return Semantics(
          label: line,
          image: true,
          child: ExcludeSemantics(child: svg(path)),
        );
      },
    );
  }
}
