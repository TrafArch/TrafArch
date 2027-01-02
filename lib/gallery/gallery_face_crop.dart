part of 'gallery_app.dart';

/// Crop geometry relative to the centered-cover baseline (spec 2.4 §5.4).
/// [GalleryFaceCrop.scale] multiplies the cover fit; offsets are fractions of
/// the overflow margin so the same values render identically at any size.
({double width, double height, double dx, double dy}) _faceCropLayout(
  Size window,
  Size source,
  GalleryFaceCrop crop,
) {
  final cover = math.max(
    window.width / source.width,
    window.height / source.height,
  );
  final scale = crop.scale.clamp(1.0, 4.0);
  final width = source.width * cover * scale;
  final height = source.height * cover * scale;
  final overX = math.max(0.0, (width - window.width) / 2);
  final overY = math.max(0.0, (height - window.height) / 2);
  return (
    width: width,
    height: height,
    dx: crop.offsetX.clamp(-1.0, 1.0) * overX,
    dy: crop.offsetY.clamp(-1.0, 1.0) * overY,
  );
}

Rect _faceImageRect(Size window, Size source, GalleryFaceCrop crop) {
  final layout = _faceCropLayout(window, source, crop);
  return Rect.fromLTWH(
    (window.width - layout.width) / 2 + layout.dx,
    (window.height - layout.height) / 2 + layout.dy,
    layout.width,
    layout.height,
  );
}

/// The cropped face image layer shared by the detail face, wallet rows and
/// the cropper previews so all of them render one set of parameters the same
/// way. The image always covers the window; no blank edge can appear.
class _FaceCropImage extends StatelessWidget {
  const _FaceCropImage({required this.card, required this.ink, this.crop});

  final _FaceInk ink;

  final GalleryCard card;
  final GalleryFaceCrop? crop;

  @override
  Widget build(BuildContext context) {
    final bytes = card.image;
    if (bytes == null) return const SizedBox.shrink();
    final savedSize = card.imageSize;
    final source = savedSize != null && savedSize.isFinite && !savedSize.isEmpty
        ? savedSize
        : null;
    final effective = crop ?? card.detailCrop;
    return LayoutBuilder(
      builder: (context, constraints) {
        final window = constraints.biggest;
        if (window.isEmpty || !window.isFinite) return const SizedBox.shrink();
        final image = Image.memory(
          bytes,
          fit: source == null ? BoxFit.cover : BoxFit.fill,
          key: const ValueKey('face-source-image'),
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        );
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: _faceImageMatte),
              if (source == null)
                image
              else
                Positioned.fromRect(
                  rect: _faceImageRect(window, source, effective),
                  child: image,
                ),
              if (ink.exposure > 0)
                IgnorePointer(
                  child: ColoredBox(
                    key: const ValueKey('face-dark-exposure'),
                    color: Colors.black.withValues(alpha: ink.exposure),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Claims pointers as soon as they land inside a crop canvas so other
/// gestures on the sheet do not steal an image drag (spec 2.4 §7.3).
class _CropScaleRecognizer extends ScaleGestureRecognizer {
  @override
  void addPointer(PointerDownEvent event) {
    super.addPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// One independent crop region: the real card surface is the crop window,
/// and gestures on it only change this region's parameters.
class _FaceCropRegion extends StatefulWidget {
  const _FaceCropRegion({
    super.key,
    required this.title,
    required this.readCrop,
    required this.source,
    required this.onChanged,
    required this.child,
    this.radius = 22,
  });

  final String title;
  final ValueGetter<GalleryFaceCrop> readCrop;
  final Size source;
  final ValueChanged<GalleryFaceCrop> onChanged;
  final Widget child;

  /// Matches the preview surface radius so the active ring hugs the card edge
  /// without drawing a second outline around the image (spec 2.5 §2).
  final double radius;

  @override
  State<_FaceCropRegion> createState() => _FaceCropRegionState();
}

class _FaceCropRegionState extends State<_FaceCropRegion> {
  final _surfaceKey = GlobalKey();
  double _startScale = 1;
  bool _active = false;

  Size get _window {
    final box = _surfaceKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size : Size.zero;
  }

  void _onStart(ScaleStartDetails details) {
    // Adding or lifting a finger restarts the recognizer, sometimes before
    // the preview has rebuilt. The draft already contains the last update.
    _startScale = widget.readCrop().scale;
    setState(() => _active = true);
  }

  void _onUpdate(ScaleUpdateDetails details) {
    final window = _window;
    if (!_active || window.isEmpty) return;
    final current = widget.readCrop();
    final scale = (_startScale * details.scale).clamp(1.0, 4.0);
    final scaled = _faceCropLayout(
      window,
      widget.source,
      current.copyWith(scale: scale),
    );
    final base = _faceCropLayout(window, widget.source, current);
    final overX = math.max(0.0, (scaled.width - window.width) / 2);
    final overY = math.max(0.0, (scaled.height - window.height) / 2);
    // Scale about the fingers, including when they pan during a pinch. Both
    // focal points and the image center are relative to the crop window.
    final focus = details.localFocalPoint - window.center(Offset.zero);
    final previousFocus = focus - details.focalPointDelta;
    final center = Offset(base.dx, base.dy);
    final moved = focus + (center - previousFocus) * (scale / current.scale);
    final px = moved.dx.clamp(-overX, overX);
    final py = moved.dy.clamp(-overY, overY);
    // Store only the movement the cover bounds allowed.
    widget.onChanged(
      current.copyWith(
        scale: scale,
        offsetX: overX > 0 ? px / overX : 0,
        offsetY: overY > 0 ? py / overY : 0,
      ),
    );
  }

  void _onEnd(ScaleEndDetails details) {
    setState(() => _active = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<GalleryTokens>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                style: GalleryTypography.label.copyWith(
                  color: t.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(
              onPressed: () => widget.onChanged(const GalleryFaceCrop()),
              child: const Text('恢复默认'),
            ),
          ],
        ),
        Flexible(
          child: LayoutBuilder(
            builder: (context, constraints) => FittedBox(
              fit: BoxFit.scaleDown,
              // Keep the surface's natural aspect ratio, including when
              // the window is short. The recognizer still uses local units.
              child: SizedBox(
                width: constraints.maxWidth,
                child: AnimatedContainer(
                  duration: _GalleryMotion.highlight,
                  curve: _GalleryMotion.decelerate,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.radius),
                    border: _active
                        ? Border.all(color: t.onTone, width: 2)
                        : null,
                  ),
                  child: RawGestureDetector(
                    key: const ValueKey('face-crop-canvas'),
                    gestures: {
                      _CropScaleRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            _CropScaleRecognizer
                          >(
                            () => _CropScaleRecognizer(),
                            (recognizer) => recognizer
                              ..onStart = _onStart
                              ..onUpdate = _onUpdate
                              ..onEnd = _onEnd,
                          ),
                    },
                    child: KeyedSubtree(key: _surfaceKey, child: widget.child),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

extension _GalleryFaceCropper on _GalleryViewState {
  // The underlying selection may move to the live card after a deletion.
  // The sheet and any pending picker result still belong to its original ID.
  GalleryCard? get _faceTarget =>
      c.cards.where((card) => card.id == _entry.cardId).firstOrNull;

  GalleryCard? get _activeFaceTarget {
    if (!mounted || c.navigationStack.last.id != _entry.id) return null;
    final live = _GalleryLiveScope.of(context);
    if (live != null &&
        live._detailId == _entry.cardId &&
        !live._detail.containsKey(_entry.cardId)) {
      return null;
    }
    return _faceTarget;
  }

  GalleryCard? _faceForWrite() {
    final card = _activeFaceTarget;
    if (card == null) return null;
    final live = _GalleryLiveScope.of(context);
    if (live != null && live._deletingCards.contains(card.id)) {
      _toast('正在删除这张卡片，未更换卡面。', type: GalleryFeedbackType.warning);
      return null;
    }
    return card;
  }

  Future<void> _reportFaceWrite(
    String id,
    Future<bool> write,
    String failure,
  ) async {
    // The sheet can close before the write finishes. Only a newer choice
    // for this same card makes its failure irrelevant.
    final preferences = _preferences;
    final revision = preferences.faceRevision(id);
    final feedback = GalleryFeedbackHost.messengerOf(context);
    if (!await write && preferences.faceRevision(id) == revision) {
      feedback(failure, type: GalleryFeedbackType.error);
    }
  }

  /// The face overlay hosts both the change-face sheet and the cropper as
  /// internal states of one route (spec 2.4 §3.2); no second sheet is pushed.
  Widget _faceOverlay() {
    final live = _GalleryLiveScope.of(context);
    final archived = live != null && live._detailId == _entry.cardId;
    final loading = archived && live._detailLoading;
    final card = _faceTarget;
    final session = c.faceCrop;
    final unavailable =
        card == null ||
        (archived && !live._detail.containsKey(_entry.cardId)) ||
        (session != null && session.cardId != _entry.cardId);
    final cropping = !unavailable && (session?.editing ?? false);
    return LayoutBuilder(
      builder: (context, constraints) {
        final bottom = MediaQuery.paddingOf(context).bottom;
        final available = math.max(0.0, constraints.maxHeight - bottom);
        final gap = available < 240 ? 0.0 : (cropping ? 8.0 : 16.0);
        final route = ModalRoute.of(context);
        Widget faceBody() => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: _text(
                    '更换卡面',
                    role: GalleryTypography.section,
                    weight: FontWeight.w600,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: c.back,
                  icon: const Icon(Icons.close_rounded, size: 21),
                ),
              ],
            ),
            _gap(12),
            if (loading)
              const Center(
                child: CircularProgressIndicator(semanticsLabel: '正在加载卡片档案'),
              )
            else if (unavailable)
              _text(
                archived && live._detailIssue != null
                    ? '卡片档案加载失败，请重新打开。'
                    : '未找到这张卡片',
              )
            else
              _faceSheet(),
          ],
        );

        Widget sheetBody() => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(22, 22, 22, 22 + bottom),
          child: faceBody(),
        );

        Widget content;
        if (session != null && cropping) {
          final animation =
              route?.animation ?? const AlwaysStoppedAnimation(1.0);
          content = AnimatedBuilder(
            animation: animation,
            builder: (context, _) {
              final value = animation.value;
              if (value >= 1) return _faceCropper(session, card);
              // Predictive back crossfades the cropper back into the sheet
              // without moving or flickering the route itself.
              return Stack(
                children: [
                  Opacity(
                    opacity: 1 - value,
                    child: IgnorePointer(child: sheetBody()),
                  ),
                  Opacity(opacity: value, child: _faceCropper(session, card)),
                ],
              );
            },
          );
        } else {
          content = sheetBody();
        }
        return Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            top: true,
            // 半模态表面直达屏幕物理底部，系统导航栏区域由表面自身填充；
            // 列表末尾与裁切器固定操作行分别避让手势区。
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(0, gap, 0, 0),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 520,
                  maxHeight: math.max(
                    0.0,
                    cropping
                        ? constraints.maxHeight - gap
                        : math.min(available * .9, available - gap),
                  ),
                ),
                child: _overlayFocus(
                  child: FocusTraversalGroup(
                    child: Semantics(
                      scopesRoute: true,
                      namesRoute: true,
                      label: cropping ? '调整图片' : '更换卡面',
                      explicitChildNodes: true,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(24),
                          ),
                          boxShadow: t.shadows(GalleryElevation.modal),
                        ),
                        child: _GallerySurface(
                          surfaceKey: const ValueKey('gallery-face-surface'),
                          color: t.raised,
                          shape: RoundedRectangleBorder(
                            side: BorderSide(color: t.line),
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(24),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: _reduceMotion
                              ? content
                              : AnimatedSize(
                                  duration: _GalleryMotion.sheet,
                                  curve: _GalleryMotion.curve,
                                  alignment: Alignment.topCenter,
                                  child: content,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _faceCropper(GalleryFaceCropSession session, GalleryCard card) {
    final preview = GalleryCard.preview(
      card,
      image: session.image,
      imageSize: session.sourceSize,
      detailCrop: session.detail,
      listCrop: session.list,
    );
    final balance = _balancePresentation(preview);
    return Column(
      key: ObjectKey(session),
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 8, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回更换卡面',
                onPressed: c.exitFaceCrop,
                icon: const Icon(Icons.arrow_back_rounded, size: 21),
              ),
              Expanded(
                child: _text(
                  '调整图片',
                  role: GalleryTypography.section,
                  weight: FontWeight.w600,
                ),
              ),
              TextButton(
                onPressed: _confirmResetAllCrops,
                child: const Text('重置全部'),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: t.line),
        Flexible(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: LayoutBuilder(
              builder: (context, box) {
                final wideAndShort = box.maxWidth >= 448 && box.maxHeight < 280;
                final gap = box.maxHeight < 360 ? 4.0 : 10.0;
                final previewWidth = wideAndShort
                    ? (box.maxWidth - gap) / 2
                    : box.maxWidth;
                final layout = _DetailCardLayout(
                  context,
                  preview,
                  balance,
                  previewWidth,
                );
                final detail = _FaceCropRegion(
                  key: const ValueKey('face-crop-region-detail'),
                  title: '卡片详情页',
                  readCrop: () => session.detail,
                  source: session.sourceSize,
                  onChanged: (crop) => c.updateFaceCrop(detail: crop),
                  child: _GalleryDetailFace(
                    card: preview,
                    balance: balance,
                    layout: layout,
                  ),
                );
                final list = _FaceCropRegion(
                  key: const ValueKey('face-crop-region-list'),
                  title: '卡包列表页',
                  readCrop: () => session.list,
                  source: session.sourceSize,
                  radius: 24,
                  onChanged: (crop) => c.updateFaceCrop(list: crop),
                  child: _walletCardSurface(preview, id: 'crop-list'),
                );
                if (wideAndShort) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: detail),
                      SizedBox(width: gap),
                      Expanded(child: list),
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flexible(flex: 3, child: detail),
                    SizedBox(height: gap),
                    Flexible(flex: 2, child: list),
                  ],
                );
              },
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            10,
            16,
            12 + MediaQuery.paddingOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_faceImageError case final error?) ...[
                Semantics(
                  liveRegion: true,
                  child: _caption(error, color: t.danger),
                ),
                _gap(8),
              ],
              Row(
                children: [
                  Expanded(
                    child: _button(
                      _pickingFaceImage ? '正在打开相册…' : '换一张',
                      _pickingFaceImage ? null : _pickFaceImage,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: _button('完成', c.exitFaceCrop, primary: true)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _confirmResetAllCrops() {
    final controller = c;
    final session = controller.faceCrop;
    if (session == null || !session.editing) return;
    GalleryFeedbackHost.showScopedAction(
      context,
      '重置两个区域的裁切？',
      owner: controller,
      isActive: () =>
          mounted && identical(controller.faceCrop, session) && session.editing,
      actionLabel: '重置',
      onAction: () => controller.updateFaceCrop(
        detail: const GalleryFaceCrop(),
        list: const GalleryFaceCrop(),
      ),
    );
  }

  /// The outer sheet's 完成 is the only place that commits the image and both
  /// crop parameter sets onto the card (spec 2.4 §8.2).
  void _commitFaceSheet(GalleryFaceCropSession? session, String? style) {
    final card = session == null && style == null
        ? _activeFaceTarget
        : _faceForWrite();
    if (card == null ||
        !identical(c.faceCrop, session) ||
        _draftFace != style ||
        _invalidFaceColor) {
      return;
    }
    if (session != null) {
      if (session.cardId != card.id || session.editing) return;
      c.update(() {
        card.image = session.image;
        card.imageSize = session.sourceSize;
        card.detailCrop = session.detail;
        card.listCrop = session.list;
        c.faceCrop = null;
      }, '保存卡面图片');
      unawaited(
        _reportFaceWrite(
          card.id,
          _preferences.saveFaceImage(card),
          '卡面图片未能保存到本机。',
        ),
      );
    } else if (style != null) {
      c.update(() {
        card.face = style;
        card.image = null;
        card.imageSize = null;
        card.detailCrop = const GalleryFaceCrop();
        card.listCrop = const GalleryFaceCrop();
      }, '保存卡面样式');
      unawaited(
        _reportFaceWrite(
          card.id,
          _preferences.persistFaceSnapshot(
            card.id,
            GalleryFaceSnapshot.preset(style),
          ),
          '卡面样式未能保存到本机。',
        ),
      );
    }
    c.back();
  }

  Widget _walletAmount(GalleryCard card, _FaceInk? ink) {
    final value = _balancePresentation(card);
    final numberStyle = GalleryTypography.lead.copyWith(
      inherit: false,
      color: ink?.primary ?? t.cardTextPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final currencyStyle = GalleryTypography.caption.copyWith(
      inherit: false,
      color: ink?.secondary ?? t.cardTextSecondary,
    );
    return Semantics(
      label: '余额，${value.displayText}',
      excludeSemantics: true,
      child: !value.known
          ? _text(
              value.displayText,
              role: GalleryTypography.label,
              color: ink?.secondary ?? t.cardTextSecondary,
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  if (value.currencyLabel.isNotEmpty) ...[
                    Text(
                      value.currencyLabel,
                      key: ValueKey('wallet-currency-${card.id}'),
                      maxLines: 1,
                      softWrap: false,
                      textAlign: TextAlign.left,
                      style: currencyStyle,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    value.number,
                    key: ValueKey('wallet-number-${card.id}'),
                    maxLines: 1,
                    softWrap: false,
                    textAlign: TextAlign.left,
                    style: numberStyle,
                  ),
                ],
              ),
            ),
    );
  }

  /// The real wallet row surface, shared by the wallet list, the cropper's
  /// list region and the face sheet preview so the crop window always matches
  /// the component that renders it (spec 2.4 §6.2). One clip rounds both the
  /// image and the surface; image faces add no extra border (spec 2.5 §2).
  Widget _walletCardSurface(
    GalleryCard card, {
    required String id,
    Widget Function(Color)? trailing,
    VoidCallback? onTap,
  }) => _withFaceInk(
    card,
    (ink) => Builder(
      builder: (context) =>
          _walletSurfaceContent(context, card, ink, id, trailing, onTap),
    ),
    wallet: true,
  );

  Widget _walletSurfaceContent(
    BuildContext context,
    GalleryCard card,
    _FaceInk? ink,
    String id,
    Widget Function(Color)? trailing,
    VoidCallback? onTap,
  ) {
    final art = _AicBrand.artwork(card);
    final solid = ink?.solid;
    final color = solid?.start ?? t.cardSurface;
    final material =
        art == null && card.image == null && _SurfaceFinish.enabled(context);
    return Container(
      key: ValueKey('$id-card-${card.id}'),
      clipBehavior: Clip.antiAlias,
      decoration: card.image == null
          ? BoxDecoration(
              color: material
                  ? Colors.transparent
                  : art == null
                  ? color
                  : Color(art.start),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color:
                    (art?.foreground ?? solid?.foreground)?.withValues(
                      alpha: .16,
                    ) ??
                    t.cardDivider,
              ),
            )
          : _faceDecoration(card, radius: 24, border: false),
      child: Stack(
        children: [
          if (material)
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(23),
                child: _SurfaceFinish(
                  color,
                  foreground: solid?.secondaryForeground,
                ),
              ),
            ),
          if (art != null)
            Positioned.fill(
              child: CustomPaint(
                key: ValueKey('aic-wallet-${art.issuer}'),
                painter: _AicArtwork(art, wallet: true),
              ),
            ),
          if (card.image != null)
            Positioned.fill(
              child: _FaceCropImage(card: card, ink: ink!, crop: card.listCrop),
            ),
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(24),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                child: _stretchColumn([
                  Row(
                    children: [
                      _cardBadge(card, ink, id: id),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _stretchColumn([
                          _faceRegion(
                            ink,
                            _FaceField.title,
                            _text(
                              _aicTitle(card),
                              role: GalleryTypography.card,
                              size: 18,
                              height: 24 / 18,
                              color:
                                  ink?.primary ??
                                  art?.foreground ??
                                  t.cardTextPrimary,
                            ),
                          ),
                          if (card.amusementIc == null) ...[
                            _gap(1),
                            _faceRegion(
                              ink,
                              _FaceField.amount,
                              _walletAmount(card, ink),
                            ),
                          ],
                        ]),
                      ),
                      if (trailing != null) ...[
                        const SizedBox(width: 8),
                        _faceRegion(
                          ink,
                          _FaceField.handle,
                          art == null
                              ? trailing(ink?.secondary ?? t.cardTextSecondary)
                              : Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: Color(art.start)
                                            .withValues(alpha: .9),
                                      ),
                                      child: const SizedBox.square(
                                        dimension: 34,
                                      ),
                                    ),
                                    trailing(art.foreground),
                                  ],
                                ),
                        ),
                      ],
                    ],
                  ),
                  _cardMetadata(card, ink, id: id),
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
