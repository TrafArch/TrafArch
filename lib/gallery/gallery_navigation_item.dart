part of 'gallery_app.dart';

class _GalleryFloatingTrack extends StatefulWidget {
  const _GalleryFloatingTrack({
    required this.count,
    required this.selectedIndex,
    required this.itemWidth,
    required this.height,
    required this.color,
    required this.reduceMotion,
    required this.onSelect,
    required this.items,
  });

  final int count, selectedIndex;
  final double itemWidth, height;
  final Color color;
  final bool reduceMotion;
  final ValueChanged<int> onSelect;
  final Widget Function(int? previewIndex) items;

  @override
  State<_GalleryFloatingTrack> createState() => _GalleryFloatingTrackState();
}

class _GalleryFloatingTrackState extends State<_GalleryFloatingTrack>
    with TickerProviderStateMixin {
  static const _restInset = 4.0;
  static const _overshoot = .22;
  static const _verticalTolerance = 40.0;

  late final _position = AnimationController.unbounded(
    vsync: this,
    value: math.max(0, widget.selectedIndex).toDouble(),
  );
  late final _lift = AnimationController(vsync: this);
  Offset? _dragOrigin;
  double _dragStartSlot = 0;
  int? _previewIndex;

  int get _lastIndex => widget.count - 1;

  void _settle(int index) {
    final target = math.max(0, index).toDouble();
    if (widget.reduceMotion || widget.selectedIndex < 0) {
      _position.value = target;
    } else if (_position.value != target || _position.isAnimating) {
      _position.animateTo(
        target,
        duration: _GalleryMotion.capsule,
        curve: _GalleryMotion.curve,
      );
    }
  }

  void _press(bool pressed) {
    final target = pressed && !widget.reduceMotion ? 1.0 : 0.0;
    if (widget.reduceMotion) {
      _lift.value = target;
    } else {
      _lift.animateTo(
        target,
        duration: pressed ? _GalleryMotion.instant : _GalleryMotion.capsule,
        curve: _GalleryMotion.curve,
      );
    }
  }

  @override
  void didUpdateWidget(_GalleryFloatingTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedIndex != oldWidget.selectedIndex ||
        widget.itemWidth != oldWidget.itemWidth) {
      _dragOrigin = null;
      _previewIndex = null;
      _press(false);
      if (oldWidget.selectedIndex < 0) {
        _position.value = math.max(0, widget.selectedIndex).toDouble();
      } else {
        _settle(widget.selectedIndex);
      }
    }
    if (widget.reduceMotion && !oldWidget.reduceMotion) {
      _press(false);
      if (_dragOrigin == null) _settle(widget.selectedIndex);
    }
  }

  void _preview(double slot) {
    _position.value = slot;
    final index = slot.round().clamp(0, _lastIndex);
    if (_previewIndex != index) setState(() => _previewIndex = index);
  }

  void _start(DragStartDetails details) {
    if (widget.itemWidth <= 0) return;
    _dragOrigin = details.localPosition;
    _dragStartSlot = (details.localPosition.dx / widget.itemWidth)
        .floor()
        .clamp(0, _lastIndex)
        .toDouble();
    _preview(_dragStartSlot);
  }

  void _update(DragUpdateDetails details) {
    final origin = _dragOrigin;
    if (origin == null) return;
    final delta = details.localPosition - origin;
    if (delta.dy.abs() > _verticalTolerance) {
      _cancel();
      return;
    }
    _preview(_dragStartSlot + delta.dx / widget.itemWidth);
  }

  void _end(DragEndDetails details) {
    if (_dragOrigin == null) return;
    final projectedDelta =
        (details.velocity.pixelsPerSecond.dx * .12 / widget.itemWidth).clamp(
          -1.0,
          1.0,
        );
    final target = (_position.value + projectedDelta).round().clamp(
      0,
      _lastIndex,
    );
    _resetDrag();
    if (target == widget.selectedIndex) _settle(target);
    widget.onSelect(target);
  }

  void _resetDrag() {
    _dragOrigin = null;
    if (_previewIndex != null) setState(() => _previewIndex = null);
    _press(false);
  }

  void _cancel() {
    final wasDragging = _dragOrigin != null;
    _resetDrag();
    if (wasDragging) _settle(widget.selectedIndex);
  }

  double get _visibleSlot {
    final slot = _position.value;
    final edge = slot.clamp(0.0, _lastIndex.toDouble());
    final excess = slot - edge;
    return edge + _overshoot * excess / (_overshoot + excess.abs());
  }

  @override
  void dispose() {
    _position.dispose();
    _lift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerCancel: (_) => _cancel(),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragDown: (_) => _press(true),
      onHorizontalDragStart: _start,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _cancel,
      child: _track(),
    ),
  );

  Widget _track() => Stack(
    clipBehavior: Clip.none,
    fit: StackFit.expand,
    children: [
      if (widget.selectedIndex >= 0 || _previewIndex != null)
        AnimatedBuilder(
          animation: Listenable.merge([_position, _lift]),
          builder: (context, _) {
            final inset = _restInset * (1 - _lift.value);
            return Positioned(
              left: _visibleSlot * widget.itemWidth + inset,
              top: inset,
              bottom: inset,
              width: math.max(0, widget.itemWidth - 2 * inset),
              child: IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey('nav-capsule'),
                  decoration: ShapeDecoration(
                    color: widget.color,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(
                        widget.height / 2 - inset,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      widget.items(_previewIndex),
    ],
  );
}

/// Paint glyphs once with an explicit color. Material's inherited animated text
/// and icon themes must not add a second state transition around these items.
class _GalleryNavigationItem extends StatefulWidget {
  const _GalleryNavigationItem({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.highlighted,
    required this.docked,
    required this.tokens,
    required this.reduceMotion,
    required this.onTap,
    required this.showLabel,
  });
  final String label;
  final IconData icon;
  final bool selected, highlighted, docked, reduceMotion;
  final bool showLabel;
  final GalleryTokens tokens;
  final VoidCallback onTap;
  @override
  State<_GalleryNavigationItem> createState() => _GalleryNavigationItemState();
}

class _GalleryNavigationItemState extends State<_GalleryNavigationItem> {
  bool _showFocus = false;
  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return Semantics(
      label: widget.label,
      excludeSemantics: true,
      button: true,
      selected: widget.selected,
      onTap: widget.onTap,
      child: Tooltip(
        message: widget.label,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (value) => setState(() => _showFocus = value),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onTap();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: widget.onTap,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.docked ? 16 : 25),
                border: _showFocus ? Border.all(color: t.onTone) : null,
              ),
              child: TweenAnimationBuilder<double>(
                // Animate selection independently of the global theme. Both
                // endpoints come from the palette currently on screen.
                tween: Tween<double>(end: widget.highlighted ? 1 : 0),
                duration: widget.reduceMotion
                    ? Duration.zero
                    : _GalleryMotion.capsule,
                curve: _GalleryMotion.curve,
                builder: (context, highlight, _) {
                  final foreground = Color.lerp(t.muted, t.onTone, highlight)!;
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedContainer(
                        duration: widget.reduceMotion
                            ? Duration.zero
                            : _GalleryMotion.capsule,
                        curve: _GalleryMotion.curve,
                        width: widget.docked ? 56 : 20,
                        height: widget.docked ? 28 : 20,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            TweenAnimationBuilder<double>(
                              tween: Tween<double>(
                                end: widget.docked && widget.selected ? 1 : 0,
                              ),
                              duration: widget.reduceMotion
                                  ? Duration.zero
                                  : _GalleryMotion.capsule,
                              curve: _GalleryMotion.curve,
                              builder: (context, opacity, _) => DecoratedBox(
                                decoration: BoxDecoration(
                                  // Fade only alpha: transparent black would
                                  // darken the capsule during color interpolation.
                                  color: t.tone.withValues(alpha: opacity),
                                  borderRadius: BorderRadius.circular(28),
                                ),
                              ),
                            ),
                            Icon(
                              widget.icon,
                              size: widget.docked ? 22 : 20,
                              color: foreground,
                              shadows: const [],
                            ),
                          ],
                        ),
                      ),
                      if (widget.showLabel) ...[
                        SizedBox(height: widget.docked ? 2 : 3),
                        Text(
                          widget.label,
                          maxLines: 1,
                          style: GalleryTypography.navigation.copyWith(
                            inherit: false,
                            height: widget.docked ? 16 / 12 : 1,
                            color: foreground,
                            shadows: const [],
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
