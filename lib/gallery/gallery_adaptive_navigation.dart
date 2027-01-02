part of 'gallery_app.dart';

const _galleryDestinationLabels = ['首页', '行程', '专家', '卡包'];
const _galleryDestinationIcons = [
  Icons.home_outlined,
  Icons.route_outlined,
  Icons.science_outlined,
  Icons.credit_card_outlined,
];

class _GalleryRailScope extends InheritedWidget {
  const _GalleryRailScope({required this.active, required super.child});

  final bool active;

  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_GalleryRailScope>()?.active ??
      false;

  @override
  bool updateShouldNotify(_GalleryRailScope oldWidget) =>
      oldWidget.active != active;
}

/// The rail owns a separate part of the window. The inner Navigator's bounds
/// are the content pane, so its overlays cannot cover or reflow the rail.
class _GalleryAdaptiveNavigation extends StatefulWidget {
  const _GalleryAdaptiveNavigation({
    required this.controller,
    required this.preferences,
    required this.child,
  });

  final GalleryController controller;
  final GalleryPreferences preferences;
  final Widget child;

  @override
  State<_GalleryAdaptiveNavigation> createState() =>
      _GalleryAdaptiveNavigationState();
}

class _GalleryAdaptiveNavigationState
    extends State<_GalleryAdaptiveNavigation> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final active = GalleryNavigationLayout.showsRail(media);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: _expanded ? 1 : 0),
      duration: GalleryMotion.duration(context, GalleryMotion.railResize),
      curve: GalleryMotion.standard,
      child: widget.child,
      builder: (context, progress, child) {
        final width = active
            ? lerpDouble(72, 208, progress)! + media.viewPadding.left
            : 0.0;
        return _GalleryRailScope(
          active: active,
          child: Row(
            textDirection: TextDirection.ltr,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: width, child: active ? _rail(progress) : null),
              Expanded(
                child: MediaQuery(
                  data: active
                      ? media
                            .removePadding(removeLeft: true)
                            .removeViewPadding(removeLeft: true)
                            .copyWith(
                              size: Size(
                                media.size.width - width,
                                media.size.height,
                              ),
                              systemGestureInsets: media.systemGestureInsets
                                  .copyWith(left: 0),
                            )
                      : media,
                  child: child!,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _rail(double progress) {
    final controller = widget.controller;
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final enabled = controller.overlay == null;
    final destination = GalleryController.visibleMainPages;
    return ExcludeFocus(
      excluding: !enabled,
      child: IgnorePointer(
        ignoring: !enabled,
        child: _GallerySurface(
          surfaceKey: const ValueKey('gallery-navigation'),
          color: tokens.surface,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(right: BorderSide(color: tokens.line)),
            ),
            child: SafeArea(
              right: false,
              child: Padding(
                // The rail is outside the page Scaffold. SafeArea already
                // accounts for the part of the navigation bar above the IME.
                padding: EdgeInsets.fromLTRB(
                  8,
                  8,
                  8,
                  8 + MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // Keep destinations pinned while a full glance control fits.
                    const rowHeight = 48.0;
                    final scrollRail =
                        constraints.maxHeight <
                        (destination.length + 2) * rowHeight + 16;
                    final glance = _GallerySidebarGlance(
                      controller: controller,
                      preferences: widget.preferences,
                      progress: progress,
                      onExpand: () => setState(() => _expanded = true),
                      enabled: enabled,
                    );
                    final column = Column(
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: IconButton(
                            key: const ValueKey('gallery-rail-toggle'),
                            tooltip: _expanded ? '收起侧栏' : '展开侧栏',
                            icon: Icon(
                              _expanded
                                  ? Icons.menu_open_rounded
                                  : Icons.menu_rounded,
                            ),
                            onPressed: () =>
                                setState(() => _expanded = !_expanded),
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final (index, page) in destination.indexed)
                          _destination(
                            page,
                            index,
                            progress,
                            selected: controller.mainPage == page,
                          ),
                        const SizedBox(height: 8),
                        if (scrollRail) glance else Expanded(child: glance),
                      ],
                    );
                    if (!scrollRail) return column;
                    return SingleChildScrollView(
                      primary: false,
                      child: Material(
                        type: MaterialType.transparency,
                        child: column,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _destination(
    GalleryPage page,
    int index,
    double progress, {
    required bool selected,
  }) {
    final controller = widget.controller;
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final color = selected ? tokens.onTone : tokens.muted;
    final label = _galleryDestinationLabels[index];
    return Semantics(
      selected: selected,
      label: label,
      child: Tooltip(
        message: label,
        child: InkWell(
          key: ValueKey('nav-${page.name}'),
          borderRadius: BorderRadius.circular(14),
          onTap: controller.overlay != null
              ? null
              : () {
                  if (controller.page == page) return;
                  if (controller.hapticEnabled) HapticFeedback.selectionClick();
                  controller.navigate(page);
                },
          child: Ink(
            height: 48,
            decoration: BoxDecoration(
              color: selected ? tokens.tone : null,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: lerpDouble(56, 44, progress),
                  child: Icon(_galleryDestinationIcons[index], color: color),
                ),
                Expanded(
                  child: ExcludeSemantics(
                    child: Opacity(
                      opacity: progress,
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: GalleryTypography.navigation.copyWith(
                          color: color,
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
    );
  }
}
