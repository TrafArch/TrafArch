part of 'gallery_app.dart';

/// The source is the wallet row, but the destination is the entire route.
/// Both are measured in the inner navigator, not the physical screen (rail,
/// insets and split screens may all change the navigator's origin).
class _WalletOrigin {
  _WalletOrigin(Rect bounds, this.source, this._latest, this._buildPreview)
    : bounds = ValueNotifier(bounds);
  final ValueNotifier<Rect> bounds;
  BuildContext source;
  GalleryCard _latest;
  late final _snapshot = ValueNotifier(GalleryCard.preview(_latest));
  final Widget Function(GalleryCard) _buildPreview;
  // A verified detail can arrive while predictive back is paused. Refresh
  // the preview on data changes without rebuilding it on every gesture tick.
  late final Widget preview = ValueListenableBuilder<GalleryCard>(
    valueListenable: _snapshot,
    builder: (_, card, _) => _buildPreview(card),
  );
  bool _scheduled = false;
  bool _snapshotScheduled = false;

  void attachRow(String id, BuildContext row) {
    // An archive refresh rebuilds the row around a new card object. Keep
    // measuring the same ID even after the original element is unmounted.
    if (id != _latest.id || identical(source, row)) return;
    source = row;
    refreshAfterLayout();
  }

  void confirm(GalleryCard card) {
    // A face restore updates the existing card in place. Compare the mutable
    // wallet fields with the snapshot already shown in the flight.
    final shown = _snapshot.value;
    if (identical(card, _latest) &&
        card.name == shown.name &&
        card.rawBalance == shown.rawBalance &&
        card.face == shown.face &&
        identical(card.image, shown.image) &&
        card.imageSize == shown.imageSize &&
        card.listCrop == shown.listCrop) {
      return;
    }
    _latest = card;
    if (_snapshotScheduled) return;
    _snapshotScheduled = true;
    // The detail confirms its card during layout. The row is a sibling and
    // may already have built in this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapshotScheduled = false;
      _snapshot.value = GalleryCard.preview(_latest);
    });
  }

  void refreshAfterLayout() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      // The covered list can be reattached on pop. Its ancestors may not
      // have a size yet during buildTransitions, even if the row still does.
      final measured = measure(source);
      if (measured != null) bounds.value = measured;
    });
  }

  static Rect? measure(BuildContext context) {
    if (!context.mounted) return null;
    final box = context.findRenderObject();
    final host = Navigator.of(context).context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty ||
        host is! RenderBox ||
        !host.hasSize) {
      return null;
    }
    final rect = box.localToGlobal(Offset.zero, ancestor: host) & box.size;
    if (!rect.isFinite || !(Offset.zero & host.size).overlaps(rect)) {
      return null;
    }
    final header = context
        .findAncestorStateOfType<_GalleryViewState>()
        ?._walletHeaderKey
        .currentContext
        ?.findRenderObject();
    if (header is RenderBox &&
        header.attached &&
        header.hasSize &&
        rect.top <
            header.localToGlobal(Offset.zero, ancestor: host).dy +
                header.size.height) {
      return null;
    }
    return rect;
  }
}

class _WalletPageExpansion extends StatelessWidget {
  const _WalletPageExpansion({
    required this.origin,
    required this.progress,
    required this.returning,
    required this.cardId,
    required this.child,
  });
  final _WalletOrigin origin;
  final double progress;
  final bool returning;
  final String cardId;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Rect>(
    valueListenable: origin.bounds,
    builder: (_, source, _) => _layout(source),
  );

  Widget _layout(Rect source) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (size.isEmpty) return child;
      // A paused predictive gesture has no animation ticks to pick up a
      // resized viewport. Remeasure after both routes finish layout.
      if (returning) origin.refreshAfterLayout();
      final p = progress.clamp(0.0, 1.0);
      final rect = Rect.lerp(source, Offset.zero & size, p)!;
      final reveal = GalleryMotion.sharedDetailReveal(p);
      final tokens = Theme.of(context).extension<GalleryTokens>()!;
      // A single mask, never an independently moving card over a fading page.
      // The detail always lays out at full size, including its scroll viewport.
      return Stack(
        fit: StackFit.expand,
        children: [
          if (p < 1)
            Positioned.fill(
              key: const ValueKey('wallet-flight-scrim'),
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .34 * p),
                ),
              ),
            ),
          Positioned.fromRect(
            key: ValueKey('wallet-card-flight-$cardId'),
            rect: rect,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(
                lerpDouble(24, 0, const Interval(.82, 1).transform(p))!,
              ),
              child: ColoredBox(
                color: Color.lerp(tokens.cardSurface, tokens.canvas, reveal)!,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    OverflowBox(
                      key: const ValueKey('wallet-page-layout'),
                      alignment: Alignment.topCenter,
                      minWidth: size.width,
                      maxWidth: size.width,
                      minHeight: size.height,
                      maxHeight: size.height,
                      child: Transform.scale(
                        alignment: Alignment.topCenter,
                        scale: rect.width / size.width,
                        child: Opacity(
                          key: const ValueKey('wallet-flight-detail'),
                          opacity: reveal,
                          child: RepaintBoundary(child: child),
                        ),
                      ),
                    ),
                    if (p < 1 && reveal < 1)
                      IgnorePointer(
                        child: ExcludeSemantics(
                          child: ExcludeFocus(
                            child: Opacity(
                              key: const ValueKey('wallet-flight-row'),
                              opacity: 1 - reveal,
                              child: FittedBox(
                                fit: BoxFit.fitWidth,
                                alignment: Alignment.topCenter,
                                child: SizedBox(
                                  width: source.width,
                                  child: origin.preview,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// Home header button expanding into the annual report, measured in the
/// inner navigator like the wallet card flight.
class _AnnualOrigin {
  _AnnualOrigin(this.id, Rect bounds, this.source, this.preview)
    : bounds = ValueNotifier(bounds);
  final String id;
  final ValueNotifier<Rect> bounds;
  BuildContext source;
  final Widget preview;
  bool _scheduled = false;

  void attach(BuildContext button) {
    if (identical(source, button)) return;
    source = button;
    refreshAfterLayout();
  }

  void refreshAfterLayout() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final measured = measure(source);
      if (measured != null) bounds.value = measured;
    });
  }

  static Rect? measure(BuildContext context) {
    if (!context.mounted) return null;
    final box = context.findRenderObject();
    final host = Navigator.of(context).context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty ||
        host is! RenderBox ||
        !host.hasSize) {
      return null;
    }
    final rect = box.localToGlobal(Offset.zero, ancestor: host) & box.size;
    if (!rect.isFinite || !(Offset.zero & host.size).overlaps(rect)) {
      return null;
    }
    return rect;
  }
}

class _AnnualPageExpansion extends StatelessWidget {
  const _AnnualPageExpansion({
    required this.origin,
    required this.progress,
    required this.returning,
    required this.child,
  });
  final _AnnualOrigin origin;
  final double progress;
  final bool returning;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Rect>(
    valueListenable: origin.bounds,
    builder: (_, source, _) => _layout(source),
  );

  Widget _layout(Rect source) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (size.isEmpty) return child;
      if (returning) origin.refreshAfterLayout();
      final p = progress.clamp(0.0, 1.0);
      final rect = Rect.lerp(source, Offset.zero & size, p)!;
      final reveal = GalleryMotion.sharedDetailReveal(p);
      final tokens = Theme.of(context).extension<GalleryTokens>()!;
      return Stack(
        fit: StackFit.expand,
        children: [
          if (p < 1)
            Positioned.fill(
              key: const ValueKey('annual-flight-scrim'),
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .34 * p),
                ),
              ),
            ),
          Positioned.fromRect(
            key: const ValueKey('annual-page-flight'),
            rect: rect,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(
                lerpDouble(14, 0, const Interval(.82, 1).transform(p))!,
              ),
              child: ColoredBox(
                color: Color.lerp(tokens.surface2, tokens.canvas, reveal)!,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    OverflowBox(
                      key: const ValueKey('annual-page-layout'),
                      alignment: Alignment.topCenter,
                      minWidth: size.width,
                      maxWidth: size.width,
                      minHeight: size.height,
                      maxHeight: size.height,
                      child: Transform.scale(
                        alignment: Alignment.topCenter,
                        scale: rect.width / size.width,
                        child: Opacity(
                          key: const ValueKey('annual-flight-detail'),
                          opacity: reveal,
                          child: RepaintBoundary(child: child),
                        ),
                      ),
                    ),
                    if (p < 1 && reveal < 1)
                      IgnorePointer(
                        child: ExcludeSemantics(
                          child: ExcludeFocus(
                            child: Opacity(
                              key: const ValueKey('annual-flight-source'),
                              opacity: 1 - reveal,
                              child: FittedBox(
                                fit: BoxFit.fitWidth,
                                alignment: Alignment.topCenter,
                                child: SizedBox(
                                  width: source.width,
                                  child: origin.preview,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
