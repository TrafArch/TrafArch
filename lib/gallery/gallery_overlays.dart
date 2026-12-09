part of 'gallery_app.dart';

extension _GalleryOverlays on _GalleryViewState {
  List<Widget> _overlay() {
    final type = _entry.overlay!;
    final nameForm =
        type == GalleryOverlay.save || type == GalleryOverlay.rename;
    if (type == GalleryOverlay.contributors ||
        type == GalleryOverlay.licenseDetail) {
      return [_gallerySheet(type)];
    }
    if (type == GalleryOverlay.face) {
      return [_faceOverlay()];
    }
    if (type == GalleryOverlay.cardMenu ||
        type == GalleryOverlay.source ||
        type == GalleryOverlay.mode) {
      return _dropdownOverlay(type);
    }
    final sheet = type.isBottomSheet;
    return [
      LayoutBuilder(
        builder: (context, constraints) {
          final available = math.max(
            0.0,
            constraints.maxHeight - MediaQuery.paddingOf(context).bottom,
          );
          final gap = available < 240 ? 0.0 : 16.0;
          return Align(
            alignment: sheet ? Alignment.bottomCenter : Alignment.center,
            child: SafeArea(
              top: true,
              bottom: !sheet,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  sheet ? 0 : 16,
                  gap,
                  sheet ? 0 : 16,
                  sheet ? 0 : gap,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: sheet ? 520 : 360,
                    maxHeight: math.max(
                      0.0,
                      math.min(
                        available * .9,
                        available - gap * (sheet ? 1 : 2),
                      ),
                    ),
                  ),
                  child: FocusScope(
                    autofocus: true,
                    child: Focus(
                      autofocus:
                          type != GalleryOverlay.save &&
                          type != GalleryOverlay.rename,
                      skipTraversal: true,
                      onKeyEvent: (_, event) {
                        if (event is KeyDownEvent &&
                            event.logicalKey == LogicalKeyboardKey.escape) {
                          c.back();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: FocusTraversalGroup(
                        child: Semantics(
                          scopesRoute: true,
                          namesRoute: true,
                          label: _overlayTitle(type),
                          explicitChildNodes: true,
                          child: _overlaySurfaceTransition(
                            type,
                            DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.vertical(
                                  top: const Radius.circular(24),
                                  bottom: Radius.circular(sheet ? 0 : 24),
                                ),
                                boxShadow: t.shadows(GalleryElevation.modal),
                              ),
                              child: Material(
                                key: const ValueKey('gallery-modal-surface'),
                                color: t.raised,
                                shape: RoundedRectangleBorder(
                                  side: BorderSide(color: t.line),
                                  borderRadius: BorderRadius.vertical(
                                    top: const Radius.circular(24),
                                    bottom: Radius.circular(sheet ? 0 : 24),
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: SafeArea(
                                  top: false,
                                  left: false,
                                  right: false,
                                  child: SingleChildScrollView(
                                    padding: EdgeInsets.all(nameForm ? 18 : 22),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: _text(
                                                _overlayTitle(type),
                                                role: GalleryTypography.section,
                                                weight: FontWeight.w600,
                                              ),
                                            ),
                                            IconButton(
                                              autofocus:
                                                  type != GalleryOverlay.save &&
                                                  type != GalleryOverlay.rename,
                                              tooltip: '关闭',
                                              onPressed: c.back,
                                              icon: const Icon(
                                                Icons.close_rounded,
                                                size: 21,
                                              ),
                                            ),
                                          ],
                                        ),
                                        if (type == GalleryOverlay.delete)
                                          Divider(height: 17, color: t.line)
                                        else
                                          _gap(nameForm ? 8 : 12),
                                        _overlayBody(type),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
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
      ),
    ];
  }

  Widget _overlaySurfaceTransition(GalleryOverlay type, Widget child) {
    if (type != GalleryOverlay.delete || _reduceMotion) return child;
    final route = ModalRoute.of(context);
    if (route is! _GalleryPopupRoute) return child;
    final progress = route.animation!.drive(_ConfirmationProgress(route));
    return FadeTransition(
      opacity: progress,
      child: ClipRect(
        key: const ValueKey('gallery-confirmation-viewport'),
        clipper: _ConfirmationClipper(progress),
        child: RepaintBoundary(child: child),
      ),
    );
  }

  String _overlayTitle(GalleryOverlay type) => switch (type) {
    GalleryOverlay.save => '保存卡片',
    GalleryOverlay.face => '更换卡面',
    GalleryOverlay.trip =>
      _entry.trip?['kind'] == 'recharge' || _entry.trip?['kind'] == 'other'
          ? '交易详情'
          : '行程详情',
    GalleryOverlay.cardMenu => '卡片管理',
    GalleryOverlay.rename => '重命名',
    GalleryOverlay.delete => '删除本卡',
    GalleryOverlay.source => '记录来源',
    GalleryOverlay.mode => '交通方式',
    GalleryOverlay.export => _entry.exportTitle,
    GalleryOverlay.importPreview => _entry.exportTitle,
    GalleryOverlay.contributors => '贡献者',
    GalleryOverlay.licenseDetail => '许可证详情',
  };

  Widget _overlayBody(
    GalleryOverlay type, {
    ScrollController? scrollController,
  }) => switch (type) {
    GalleryOverlay.save => _GalleryNameForm(
      key: ValueKey('save-${c.generation}'),
      initialName: c.current.name,
      onCancel: c.back,
      onSubmit: (name) async {
        final live = _GalleryLiveScope.of(context);
        if (live == null) {
          c.save(name);
          _toast('已保存到卡包');
          return;
        }
        await _saveLiveCard(live, name);
      },
    ),
    GalleryOverlay.rename => _GalleryNameForm(
      key: ValueKey('rename-${_selectedCard.id}-${c.generation}'),
      initialName: _selectedCard.name,
      onCancel: c.back,
      onSubmit: (name) async {
        final live = _GalleryLiveScope.of(context);
        if (live == null) {
          c.rename(name);
          _toast('已更新模拟卡片名称');
          return;
        }
        final feedback = GalleryFeedbackHost.messengerOf(context);
        try {
          if (await live.rename(name)) feedback('已更新卡片名称');
        } catch (_) {
          if (mounted && c.navigationStack.last.id == _entry.id) {
            _toast('卡片名称未能保存，请重试。', type: GalleryFeedbackType.error);
          }
        }
      },
    ),
    GalleryOverlay.delete => _deleteConfirmation(),
    GalleryOverlay.cardMenu ||
    GalleryOverlay.source ||
    GalleryOverlay.mode => Column(children: _dropdownItems(type)),
    GalleryOverlay.face => _faceSheet(),
    GalleryOverlay.trip => _tripSheet(),
    GalleryOverlay.export => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _text('内容预览 · 尚未保存文件', role: GalleryTypography.caption, color: t.warn),
        _gap(14),
        _hexBox(_entry.exportText),
        _gap(14),
        _button('关闭预览', c.back, primary: true),
      ],
    ),
    GalleryOverlay.importPreview => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _text('文件摘要', role: GalleryTypography.caption, color: t.muted),
        _gap(14),
        _text(_entry.exportText, role: GalleryTypography.body),
        _gap(14),
        _button('关闭预览', c.back, primary: true),
      ],
    ),
    GalleryOverlay.contributors => _contributorSheetBody(scrollController!),
    GalleryOverlay.licenseDetail => _licenseDetailSheetBody(scrollController!),
  };

  Widget _deleteConfirmation() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: t.tone,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.credit_card_rounded, color: t.onTone),
            const SizedBox(width: 12),
            Expanded(
              child: _text(
                _selectedCard.name,
                role: GalleryTypography.card,
                color: t.onTone,
              ),
            ),
          ],
        ),
      ),
      _gap(12),
      _text(
        '将删除本卡及其读取记录。删除后可通过顶部消息撤回。',
        role: GalleryTypography.body,
        color: t.muted,
      ),
      _gap(20),
      Row(
        children: [
          Expanded(child: _button('取消', c.back)),
          const SizedBox(width: 10),
          Expanded(
            child: _button('删除卡片', () {
              unawaited(_confirmDeleteWalletCard(_entry.cardId));
            }, dangerFilled: true),
          ),
        ],
      ),
    ],
  );

  Widget _gallerySheet(GalleryOverlay type) => _GallerySheet(
    key: ValueKey('gallery-sheet-${_entry.id}'),
    title: _overlayTitle(type),
    tokens: t,
    reduceMotion: _reduceMotion,
    onClose: c.back,
    onCollapse: c.back,
    content: (controller) => _overlayBody(type, scrollController: controller),
  );

  List<Widget> _dropdownOverlay(GalleryOverlay type) {
    final cardMenu = type == GalleryOverlay.cardMenu;
    final anchor = cardMenu
        ? 'card-${_selectedCard.id}'
        : 'filter-${type.name}';
    final radius = BorderRadius.circular(cardMenu ? 14 : 12);
    final geometry = _GalleryMenuGeometry(alignEnd: cardMenu);
    return [
      Positioned.fill(
        child: CustomSingleChildLayout(
          delegate: _GalleryMenuLayout(
            anchor: _entry.anchorId != null
                ? _menuBounds(_entry.anchorId!)
                : _entry.anchor ?? _menuBounds(anchor),
            geometry: geometry,
            alignEnd: cardMenu,
            width: (cardMenu ? 158 : 170) * (1 + _extraTextScale),
            bottomInset: MediaQuery.paddingOf(context).bottom,
          ),
          child: _GalleryMenuTransition(
            geometry: geometry,
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              label: _overlayTitle(type),
              explicitChildNodes: true,
              child: _dropdownFocus(
                FocusTraversalGroup(
                  policy: WidgetOrderTraversalPolicy(),
                  child: Shortcuts(
                    shortcuts: const {
                      SingleActivator(LogicalKeyboardKey.arrowDown):
                          NextFocusIntent(),
                      SingleActivator(LogicalKeyboardKey.arrowUp):
                          PreviousFocusIntent(),
                    },
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        boxShadow: t.shadows(GalleryElevation.floating),
                      ),
                      child: Material(
                        key: const ValueKey('gallery-dropdown'),
                        color: t.raised,
                        shape: RoundedRectangleBorder(borderRadius: radius),
                        clipBehavior: Clip.antiAlias,
                        child: SingleChildScrollView(
                          primary: false,
                          padding: EdgeInsets.all(cardMenu ? 6 : 5),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (i, item) in _dropdownItems(
                                type,
                              ).indexed) ...[
                                if (i > 0)
                                  Divider(
                                    height: 1,
                                    color: t.line,
                                    indent: 10,
                                    endIndent: 10,
                                  ),
                                item,
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Future<void> _requestLiveSave(_GalleryLiveRead live) async {
    if (_checkingLiveSave) return;
    final pending = live.app.pendingCardSave;
    final recovery = live.app.recoveredCapture;
    final capture = recovery?.pending ?? pending;
    if (capture == null || recovery?.canSave == false) return;
    _checkingLiveSave = true;
    try {
      final exists = await live.app.archiveCardExists(capture.fingerprint);
      if (!mounted ||
          c.page != GalleryPage.home ||
          c.overlay != null ||
          live.busy ||
          !identical(pending, live.app.pendingCardSave) ||
          !identical(recovery, live.app.recoveredCapture))
        return;
      if (exists) {
        await _saveLiveCard(live, '');
      } else {
        c.showOverlay(GalleryOverlay.save);
      }
    } catch (_) {
      if (mounted) _toast('卡片保存未完成', type: GalleryFeedbackType.error);
    } finally {
      _checkingLiveSave = false;
    }
  }

  Future<void> _saveLiveCard(_GalleryLiveRead live, String name) async {
    live.conflictResolver = _resolveLiveConflict;
    await live.save(name);
    if (!mounted) return;
    _toast(
      live.lastSaveMessage ?? '卡片保存未完成',
      type: live.lastSaveSucceeded == true
          ? GalleryFeedbackType.success
          : GalleryFeedbackType.error,
    );
  }

  Future<ArchiveConflictPolicy?> _resolveLiveConflict() =>
      showDialog<ArchiveConflictPolicy>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('记录已存在'),
          children: [
            for (final policy in ArchiveConflictPolicy.values)
              ListTile(
                title: Text(policy.label),
                onTap: () => Navigator.pop(context, policy),
              ),
          ],
        ),
      );

  Widget _dropdownFocus(Widget child) => FocusScope(
    autofocus: true,
    child: Focus(
      autofocus: true,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          c.back();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    ),
  );

  List<Widget> _dropdownItems(GalleryOverlay type) {
    if (type == GalleryOverlay.cardMenu) {
      return [
        _dropdownItem(
          '重命名',
          () => c.showOverlay(GalleryOverlay.rename),
          icon: Icons.edit_outlined,
        ),
        _dropdownItem(
          '更改卡面',
          () => c.showOverlay(GalleryOverlay.face),
          icon: Icons.palette_outlined,
        ),
        _dropdownItem(
          '删除本卡',
          () => c.showOverlay(GalleryOverlay.delete),
          icon: Icons.delete_outline_rounded,
          danger: true,
        ),
      ];
    }
    final source = type == GalleryOverlay.source;
    final selected = source ? c.source : c.mode;
    final live = _GalleryLiveScope.of(context);
    final values = live == null
        ? (c.data.json[source ? 'sources' : 'modes'] as List).cast<String>()
        : source
        ? live.sources
        : live.modes;
    return values
        .map(
          (value) => _dropdownItem(
            value,
            () => c.update(() {
              if (source) {
                c.source = value;
              } else {
                c.mode = value;
              }
              c.overlay = null;
            }),
            selected: value == selected,
          ),
        )
        .toList();
  }

  Widget _dropdownItem(
    String label,
    VoidCallback action, {
    IconData? icon,
    bool selected = false,
    bool danger = false,
  }) {
    final color = danger
        ? t.danger
        : selected
        ? t.onTone
        : t.text;
    return Semantics(
      selected: icon == null ? selected : null,
      child: TextButton(
        key: ValueKey('menu-option-$label'),
        onPressed: action,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 42),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          foregroundColor: color,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16, color: danger ? t.danger : t.muted),
              const SizedBox(width: 9),
            ],
            Expanded(
              child: _text(label, role: GalleryTypography.body, color: color),
            ),
            if (selected) ...[
              const SizedBox(width: 8),
              Icon(Icons.check_rounded, size: 14, color: t.control),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tripSheet() {
    final trip = _entry.trip;
    if (trip == null) return _text('暂无可用行程信息', color: t.muted);
    if (trip['fieldJson'] case final Map<String, dynamic> fields) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _trip(trip, interactive: false),
          const Divider(),
          _kv('导入来源', 'TrafArch 字段 JSON'),
          for (final field in fields.entries)
            _kv(
              ArchiveExportField.fromKey(field.key)?.label ?? field.key,
              field.value?.toString(),
            ),
        ],
      );
    }
    final sources = (trip['sources'] as List?) ?? [trip['source'] ?? '未记录'];
    final terminals =
        trip['terminalNumbers'] as List<_GalleryTripTerminal>? ?? const [];
    final attributeTerminals =
        sources.length > 1 || terminals.length > 1 || trip['oneWay'] == false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _trip(trip, interactive: false),
        const Divider(),
        _kv('日期', trip['isoDate'] as String? ?? trip['date'] as String?),
        _kv('记录来源', sources.join(' / ')),
        if (trip['kind'] == 'recharge')
          _kv('交易类型', '充值')
        else
          _kv(
            '交通方式',
            (trip['facility'] as TuTransitFacility?)?.modeLabel ??
                trip['mode'] as String? ??
                switch (trip['kind']) {
                  'rail' => '城市轨道交通',
                  'bus' => '公共汽电车',
                  _ => '其他',
                },
          ),
        if (trip['kind'] == 'recharge' || trip['kind'] == 'other')
          _kv('交易时间', trip['time'] as String?),
        _kv('受理城市', trip['city'] as String? ?? '未记录'),
        _kv('交易金额', trip['amount'] as String?),
        if (trip['kind'] != 'event')
          _kv('交易后余额', trip['balanceAfter'] as String?),
        if (terminals.isEmpty)
          _kv('终端编号', '未记录')
        else if (!attributeTerminals)
          _kv('终端编号', terminals.single.$3, mono: true)
        else ...[
          _gap(12),
          _text('终端编号', role: GalleryTypography.label, color: t.muted),
          for (final (source, operation, number) in terminals)
            _kv([source, ?operation].join(' · '), number, mono: true),
        ],
        if (trip['tuReaderDetails']
            case final List<(String, String)> fields) ...[
          const Divider(),
          for (final (label, value) in fields) _kv(label, value),
          if (trip['tuReaderRaw'] case final String raw)
            _kv('交易原码', raw, mono: true),
        ],
      ],
    );
  }

  Widget _faceSheet() {
    final session = c.faceCrop;
    final card = _selectedCard;
    final preview = session == null
        ? card
        : GalleryCard.preview(
            card,
            image: session.image,
            imageSize: session.sourceSize,
            detailCrop: session.detail,
            listCrop: session.list,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _face(preview),
        if (preview.image != null) ...[
          _gap(12),
          _walletCardSurface(preview, id: 'face-list'),
        ],
        _gap(18),
        _text('卡面预设', role: GalleryTypography.label, weight: FontWeight.w600),
        _gap(12),
        Row(
          children:
              [
                    ('blue', '海蓝'),
                    ('teal', '青玉'),
                    ('graphite', '鸢紫'),
                    ('amber', '暖铜'),
                  ]
                  .map(
                    (pair) => Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: TextButton(
                          onPressed: () {
                            final card = _selectedCard;
                            c.update(() {
                              if (c.live case final _GalleryLiveRead live) {
                                live.setFacePreset(card, pair.$1);
                              } else {
                                card.face = pair.$1;
                              }
                              card.image = null;
                              card.imageSize = null;
                              card.detailCrop = const GalleryFaceCrop();
                              card.listCrop = const GalleryFaceCrop();
                              c.faceCrop = null;
                            });
                            unawaited(
                              _preferences.clearFaceImage(card.id).then((_) {
                                final error = _preferences.faceError;
                                if (error != null && mounted) _toast(error);
                              }),
                            );
                          },
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.all(4),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(
                                color:
                                    _selectedCard.face == pair.$1 &&
                                        _selectedCard.image == null &&
                                        session == null
                                    ? t.onTone
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Column(
                            children: [
                              Container(
                                height: 42,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: _faceColors(pair.$1),
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              _gap(8),
                              _text(
                                pair.$2,
                                role: GalleryTypography.caption,
                                color: t.muted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
        ),
        _gap(16),
        _button(
          _pickingFaceImage ? '正在打开相册…' : '从相册选择图片',
          _pickingFaceImage ? null : _pickFaceImage,
          icon: Icons.photo_library_outlined,
        ),
        if (session != null) ...[
          _gap(8),
          _button('调整图片', c.resumeFaceCrop, icon: Icons.crop_outlined),
        ],
        _gap(8),
        _text(
          '卡面图片及裁切设置保存在本机，不会上传',
          role: GalleryTypography.caption,
          color: t.muted,
        ),
        if (_faceImageError != null) ...[
          _gap(8),
          Semantics(
            liveRegion: true,
            child: _text(
              _faceImageError!,
              role: GalleryTypography.caption,
              color: t.danger,
            ),
          ),
        ],
        _gap(10),
        _button('完成', () => _commitFaceSheet(session), primary: true),
      ],
    );
  }
}

class _ConfirmationProgress extends Animatable<double> {
  _ConfirmationProgress(this.route);

  final _GalleryPopupRoute route;

  @override
  double transform(double t) => route.motionProgress(route.animation!);
}

/// Reveal the already-laid-out surface without rebuilding or relaying out
/// the dialog content on the route ticker.
class _ConfirmationClipper extends CustomClipper<Rect> {
  _ConfirmationClipper(this.progress) : super(reclip: progress);

  final Animation<double> progress;

  @override
  Rect getClip(Size size) {
    final value = progress.value;
    if (value == 1) return Rect.largest; // Preserve the full modal shadow.
    return Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width,
      height:
          size.height *
          lerpDouble(GalleryMotion.confirmationClosedHeight, 1, value)!,
    );
  }

  @override
  bool shouldReclip(_ConfirmationClipper oldClipper) =>
      oldClipper.progress != progress;
}

/// Shared modal sheet used by the settings contributor list and license detail.
/// Medium ~57%, expanded ~90%, 24dp top corners, centred drag handle and an
/// independent scrollable body. Dragging to the minimum extent dismisses the
/// sheet through the controller's normal back path, so predictive back, the
/// barrier and the route animation stay in sync.
class _GallerySheet extends StatefulWidget {
  const _GallerySheet({
    super.key,
    required this.title,
    required this.content,
    required this.tokens,
    required this.reduceMotion,
    required this.onClose,
    required this.onCollapse,
  });

  final String title;
  final Widget Function(ScrollController) content;
  final GalleryTokens tokens;
  final bool reduceMotion;
  final VoidCallback onClose;
  final VoidCallback onCollapse;

  @override
  State<_GallerySheet> createState() => _GallerySheetState();
}

class _GallerySheetState extends State<_GallerySheet> {
  static const medium = .57;
  static const minimum = .42;
  static const expanded = .9;
  static const _stops = [minimum, medium, expanded];

  final _sheetController = DraggableScrollableController();
  VelocityTracker? _velocity;
  int? _pointer;
  double? _target;
  bool _resized = false;
  bool _closing = false;

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null || !_sheetController.isAttached || _closing) return;
    if (_target != null) {
      _target = null;
      _sheetController.jumpTo(_sheetController.size);
    }
    _pointer = event.pointer;
    _resized = false;
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer == _pointer) {
      _velocity?.addPosition(event.timeStamp, event.position);
    }
  }

  void _releasePointer(PointerEvent event) {
    if (event.pointer != _pointer) return;
    final resized = _resized;
    final tracker = _velocity!..addPosition(event.timeStamp, event.position);
    final velocity = event is PointerUpEvent
        ? tracker.getVelocity().pixelsPerSecond.dy
        : 0.0;
    _pointer = null;
    _velocity = null;
    if (!resized || !_sheetController.isAttached || _closing) return;
    final extent = _sheetController.size;
    if (extent == expanded && velocity <= 0) return;
    final projectionSeconds =
        GalleryMotion.sheetSnapProjection.inMilliseconds / 1000;
    final projected =
        extent - _sheetController.pixelsToSize(velocity * projectionSeconds);
    final stop = _stops.reduce(
      (a, b) => (projected - a).abs() <= (projected - b).abs() ? a : b,
    );
    // Let Scrollable release its drag before taking over the settling motion.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_sheetController.isAttached ||
          _pointer != null ||
          _closing ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (widget.reduceMotion || _sheetController.size == stop) {
        _sheetController.jumpTo(stop);
        return;
      }
      _target = stop;
      unawaited(
        _sheetController.animateTo(
          stop,
          duration: GalleryMotion.sheetSnap,
          curve: GalleryMotion.sheetSnapCurve,
        ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _dragHandle(DragUpdateDetails details) {
    if (!_sheetController.isAttached || _closing) return;
    _sheetController.jumpTo(
      (_sheetController.size - _sheetController.pixelsToSize(details.delta.dy))
          .clamp(minimum, expanded),
    );
  }

  bool _onExtent(DraggableScrollableNotification notification) {
    if (_pointer != null) _resized = true;
    if (_target == notification.extent) _target = null;
    final route = ModalRoute.of(context);
    if (route is _GalleryPopupRoute && !_closing) {
      route._dragVisibility.value = (notification.extent / medium).clamp(
        0.0,
        1.0,
      );
    }
    if (_closing || notification.extent > notification.minExtent + .001) {
      return false;
    }
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        widget.onCollapse();
      }
    });
    return false;
  }

  @override
  void dispose() {
    _sheetController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    const radius = Radius.circular(24);
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _releasePointer,
      onPointerCancel: _releasePointer,
      child: NotificationListener<DraggableScrollableNotification>(
        onNotification: _onExtent,
        child: DraggableScrollableSheet(
          key: const ValueKey('gallery-sheet'),
          controller: _sheetController,
          expand: false,
          initialChildSize: medium,
          minChildSize: minimum,
          maxChildSize: expanded,
          builder: (context, scrollController) => DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.vertical(top: radius),
              boxShadow: t.shadows(GalleryElevation.modal),
            ),
            child: Material(
              color: t.raised,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: radius),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragUpdate: _dragHandle,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 8),
                      child: Center(
                        child: Container(
                          key: const ValueKey('gallery-sheet-handle'),
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: t.muted.withValues(alpha: .4),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 8, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.title,
                            style: GalleryTypography.section.copyWith(
                              color: t.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: widget.onClose,
                          icon: const Icon(Icons.close_rounded, size: 21),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: t.line),
                  Expanded(child: widget.content(scrollController)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GalleryMenuLayout extends SingleChildLayoutDelegate {
  _GalleryMenuLayout({
    required this.anchor,
    required this.geometry,
    required this.alignEnd,
    required this.width,
    required this.bottomInset,
  });
  final Rect anchor;
  final _GalleryMenuGeometry geometry;
  final bool alignEnd;
  final double width, bottomInset;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final availableWidth = math.max(0.0, constraints.maxWidth - 24);
    final menuWidth = math.min(width, availableWidth);
    return BoxConstraints(
      minWidth: menuWidth,
      maxWidth: menuWidth,
      maxHeight: math.max(0, constraints.maxHeight - bottomInset - 16),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final rect = anchor;
    final x = alignEnd ? rect.right - childSize.width : rect.left;
    final below = rect.bottom + 6;
    final bottom = size.height - bottomInset - 8;
    geometry.opensUp = below + childSize.height > bottom;
    final y = geometry.opensUp ? rect.top - childSize.height - 6 : below;
    return Offset(
      x.clamp(12.0, math.max(12.0, size.width - childSize.width - 12)),
      y.clamp(8.0, math.max(8.0, bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(covariant _GalleryMenuLayout oldDelegate) =>
      anchor != oldDelegate.anchor ||
      alignEnd != oldDelegate.alignEnd ||
      width != oldDelegate.width ||
      bottomInset != oldDelegate.bottomInset ||
      geometry != oldDelegate.geometry;
}

class _GalleryNameForm extends StatefulWidget {
  const _GalleryNameForm({
    super.key,
    required this.initialName,
    required this.onCancel,
    required this.onSubmit,
  });
  final String initialName;
  final VoidCallback onCancel;
  final ValueChanged<String> onSubmit;
  @override
  State<_GalleryNameForm> createState() => _GalleryNameFormState();
}

class _GalleryNameFormState extends State<_GalleryNameForm> {
  late final TextEditingController _input;
  @override
  void initState() {
    super.initState();
    _input = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        label: '卡片名称',
        child: TextField(
          controller: _input,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(
            isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            counterText: '',
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) widget.onSubmit(value);
          },
        ),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          Expanded(
            child: TextButton(
              onPressed: widget.onCancel,
              child: const Text('取消'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              onPressed: _input.text.trim().isEmpty
                  ? null
                  : () => widget.onSubmit(_input.text),
              child: const Text('确认'),
            ),
          ),
        ],
      ),
    ],
  );
}

class _GalleryMenuGeometry {
  _GalleryMenuGeometry({required this.alignEnd});
  final bool alignEnd;
  bool opensUp = false;
}

class _GalleryMenuTransition extends StatelessWidget {
  const _GalleryMenuTransition({required this.geometry, required this.child});
  final _GalleryMenuGeometry geometry;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context)! as _GalleryPopupRoute;
    return AnimatedBuilder(
      animation: route.animation!,
      child: RepaintBoundary(child: child),
      builder: (context, child) {
        if (route.animation!.isCompleted) route._menuEntered = true;
        final value = route.configuration.reduceMotion
            ? 1.0
            : route.motionProgress(route.animation!);
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(
              0,
              GalleryMotion.menuDistance *
                  (geometry.opensUp ? 1 : -1) *
                  (1 - value),
            ),
            child: Transform.scale(
              scale: lerpDouble(
                route._menuEntered
                    ? GalleryMotion.menuExitScale
                    : GalleryMotion.menuScale,
                1,
                value,
              )!,
              alignment: geometry.opensUp
                  ? (geometry.alignEnd
                        ? Alignment.bottomRight
                        : Alignment.bottomLeft)
                  : (geometry.alignEnd
                        ? Alignment.topRight
                        : Alignment.topLeft),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
