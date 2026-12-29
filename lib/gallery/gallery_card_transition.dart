part of 'gallery_app.dart';

/// Measure the source in the inner navigator. A side rail, insets or a
/// split-screen resize can move the navigator relative to the screen.
sealed class _PageOrigin {
  _PageOrigin(Rect bounds, this.source) : bounds = ValueNotifier(bounds);
  final ValueNotifier<Rect> bounds;
  BuildContext source;
  Widget get preview;
  bool _scheduled = false;

  void attach(BuildContext next) {
    if (identical(source, next)) return;
    source = next;
    refreshAfterLayout();
  }

  void refreshAfterLayout() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      // The covered list can be reattached on pop. Its ancestors may not
      // have a size yet during buildTransitions, even if the row still does.
      final measured = _measure(source, wallet: this is _WalletOrigin);
      if (measured != null) bounds.value = measured;
    });
  }

  static Rect? _measure(BuildContext context, {required bool wallet}) {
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
    if (!wallet) return rect;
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

class _WalletOrigin extends _PageOrigin {
  _WalletOrigin(super.bounds, super.source, this._latest, this._buildPreview);

  static Rect? measure(BuildContext context) =>
      _PageOrigin._measure(context, wallet: true);

  GalleryCard _latest;
  late final _snapshot = ValueNotifier(GalleryCard.preview(_latest));
  final Widget Function(GalleryCard) _buildPreview;
  // A verified detail can arrive while predictive back is paused. Refresh
  // the preview on data changes without rebuilding it on every gesture tick.
  @override
  late final Widget preview = ValueListenableBuilder<GalleryCard>(
    valueListenable: _snapshot,
    builder: (_, card, _) => _buildPreview(card),
  );
  bool _snapshotScheduled = false;

  void attachRow(String id, BuildContext row) {
    // An archive refresh rebuilds the row around a new card object. Keep
    // measuring the same ID even after the original element is unmounted.
    if (id == _latest.id) attach(row);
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
}

class _AnnualOrigin extends _PageOrigin {
  _AnnualOrigin(this.id, super.bounds, super.source, this.preview);
  final String id;
  @override
  final Widget preview;

  static Rect? measure(BuildContext context) =>
      _PageOrigin._measure(context, wallet: false);
}

class _WalletPageExpansion extends _PageExpansion {
  const _WalletPageExpansion({
    required _WalletOrigin super.origin,
    required super.progress,
    required super.returning,
    required String super.cardId,
    required super.child,
  });
}

class _AnnualPageExpansion extends _PageExpansion {
  const _AnnualPageExpansion({
    required _AnnualOrigin super.origin,
    required super.progress,
    required super.returning,
    required super.child,
  });
}

sealed class _PageExpansion extends StatelessWidget {
  const _PageExpansion({
    required this.origin,
    required this.progress,
    required this.returning,
    this.cardId,
    required this.child,
  });
  final _PageOrigin origin;
  final double progress;
  final bool returning;
  final String? cardId;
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
      final wallet = cardId != null;
      final tokens = Theme.of(context).extension<GalleryTokens>()!;
      // A single mask, never an independently moving card over a fading page.
      // The detail always lays out at full size, including its scroll viewport.
      return Stack(
        fit: StackFit.expand,
        children: [
          if (p < 1)
            Positioned.fill(
              key: wallet
                  ? const ValueKey('wallet-flight-scrim')
                  : const ValueKey('annual-flight-scrim'),
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .34 * p),
                ),
              ),
            ),
          Positioned.fromRect(
            key: wallet
                ? ValueKey('wallet-card-flight-$cardId')
                : const ValueKey('annual-page-flight'),
            rect: rect,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(
                lerpDouble(
                  wallet ? 24 : 14,
                  0,
                  const Interval(.82, 1).transform(p),
                )!,
              ),
              child: ColoredBox(
                color: Color.lerp(
                  wallet ? tokens.cardSurface : tokens.surface2,
                  tokens.canvas,
                  reveal,
                )!,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    OverflowBox(
                      key: wallet
                          ? const ValueKey('wallet-page-layout')
                          : const ValueKey('annual-page-layout'),
                      alignment: Alignment.topCenter,
                      minWidth: size.width,
                      maxWidth: size.width,
                      minHeight: size.height,
                      maxHeight: size.height,
                      child: Transform.scale(
                        alignment: Alignment.topCenter,
                        scale: rect.width / size.width,
                        child: Opacity(
                          key: wallet
                              ? const ValueKey('wallet-flight-detail')
                              : const ValueKey('annual-flight-detail'),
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
                              key: wallet
                                  ? const ValueKey('wallet-flight-row')
                                  : const ValueKey('annual-flight-source'),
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
