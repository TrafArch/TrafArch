part of 'gallery_app.dart';

extension _GalleryOverlays on _GalleryViewState {
  List<Widget> _overlay() {
    final type = _entry.overlay!;
    final nameForm =
        type == GalleryOverlay.save || type == GalleryOverlay.rename;
    if (type == GalleryOverlay.annualLetter) {
      return [_annualLetterSheet()];
    }
    if (_usesAdaptiveModalShell(type)) {
      return [_gallerySheet(type)];
    }
    if (type == GalleryOverlay.face) {
      return [_faceOverlay()];
    }
    final layout = _GalleryModalLayout.resolve(context, type);
    if (layout.presentation == _GalleryModalPresentation.menu) {
      return _dropdownOverlay(type);
    }
    final sheet = layout.isSheet;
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
    final route = ModalRoute.of(context);
    if (route is! _GalleryPopupRoute || !route._popup) return child;
    final panel = GalleryRoutePopupDrag(
      route: route,
      onProgressChanged: (progress) =>
          route._dragVisibility.value = 1 - progress,
      child: child,
    );
    // The centered reveal lives in [buildGalleryPopupTransition], which the
    // route already applies to this page. Repeating the clip and fade here
    // would reveal and dim the surface twice.
    return panel;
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
    GalleryOverlay.annualYear => '选择年份',
    GalleryOverlay.export => _entry.exportTitle,
    GalleryOverlay.importPreview => _entry.exportTitle,
    GalleryOverlay.contributors => '贡献者',
    GalleryOverlay.licenseDetail => '许可证详情',
    GalleryOverlay.annualLetter => c.annualLetterCardMode ? '年度总结卡片' : '年末来信',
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
    GalleryOverlay.rename || GalleryOverlay.delete
        when !c.cards.any((card) => card.id == _entry.cardId) =>
      _text('未找到这张卡片', color: t.muted),
    GalleryOverlay.rename => _GalleryNameForm(
      key: ValueKey('rename-${_selectedCard.id}-${c.generation}'),
      initialName: _selectedCard.name,
      onCancel: c.back,
      onSubmit: (name) async {
        if (c.navigationStack.last.id != _entry.id) return;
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
    GalleryOverlay.mode ||
    GalleryOverlay.annualYear => Column(children: _dropdownItems(type)),
    GalleryOverlay.face => _faceSheet(),
    GalleryOverlay.trip => SafeArea(
      top: false,
      left: false,
      right: false,
      child: SingleChildScrollView(
        // The phone sheet and drawer use different scroll controllers. Keep
        // the reading position in this trip's route when the shell changes.
        key: const PageStorageKey('trip-detail-scroll'),
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
        child: _adaptiveTripDetail(),
      ),
    ),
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
    GalleryOverlay.annualLetter => const SizedBox.shrink(),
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
    layout: _GalleryModalLayout.resolve(context, type),
    trip: type == GalleryOverlay.trip,
    tokens: t,
    reduceMotion: _reduceMotion,
    onClose: c.back,
    content: (controller) => _overlayBody(type, scrollController: controller),
  );

  List<Widget> _dropdownOverlay(GalleryOverlay type) {
    final cardMenu = type == GalleryOverlay.cardMenu;
    final annualYear = type == GalleryOverlay.annualYear;
    final anchor = cardMenu
        ? 'card-${_selectedCard.id}'
        : annualYear
        ? 'annual-year-selector'
        : 'filter-${type.name}';
    final radius = BorderRadius.circular(cardMenu || annualYear ? 14 : 12);
    final geometry = _GalleryMenuGeometry(alignEnd: cardMenu || annualYear);
    return [
      Positioned.fill(
        child: CustomSingleChildLayout(
          delegate: _GalleryMenuLayout(
            anchor: _entry.anchorId != null
                ? _menuBounds(_entry.anchorId!)
                : _entry.anchor ?? _menuBounds(anchor),
            geometry: geometry,
            alignEnd: cardMenu || annualYear,
            width:
                (cardMenu
                    ? 158
                    : annualYear
                    ? 140
                    : 170) *
                (1 + _extraTextScale),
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
      if (recovery == null) {
        await live.protect(() => live.saveHomeCard(capture));
        return;
      }
      bool current() =>
          mounted &&
          c.page == GalleryPage.home &&
          c.overlay == null &&
          !live.busy &&
          identical(pending, live.app.pendingCardSave) &&
          identical(recovery, live.app.recoveredCapture);
      final bool exists;
      try {
        exists = await live.app.hasArchiveSaveTarget(capture);
      } catch (_) {
        if (current()) {
          _toast('无法核对已有卡片，请重试。', type: GalleryFeedbackType.error);
        }
        return;
      }
      if (!current()) return;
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
    final feedback = GalleryFeedbackHost.messengerOf(context);
    final result = await live.save(name, resolveConflict: _resolveLiveConflict);
    if (result == null) return;
    feedback(
      result.message,
      type: result.succeeded
          ? GalleryFeedbackType.success
          : GalleryFeedbackType.error,
    );
  }

  Future<ArchiveConflictPolicy?> _resolveLiveConflict() =>
      showGalleryDialog<ArchiveConflictPolicy>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('记录已存在'),
          children: [
            for (final policy in [
              ArchiveConflictPolicy.skip,
              ArchiveConflictPolicy.overwrite,
            ])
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
    if (type == GalleryOverlay.annualYear) {
      final live = _GalleryLiveScope.of(context);
      final years = live?.annualReport?.years ?? const <int>[];
      final today = live?.annualToday ?? DateTime.now();
      final selected = c.annualYear;
      final current = selected != null && years.contains(selected)
          ? selected
          : live?.annualReport?.defaultYear(today.year) ?? today.year;
      return [
        for (final year in years)
          _dropdownItem(
            '$year 年',
            () => c.update(() {
              c.annualYear = year;
              c.overlay = null;
            }),
            selected: year == current,
          ),
      ];
    }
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

  Future<void> _selectFacePreset(String preset) async {
    final card = _faceForWrite();
    if (card == null) return;
    c.update(() {
      card.face = preset;
      card.image = null;
      card.imageSize = null;
      card.detailCrop = const GalleryFaceCrop();
      card.listCrop = const GalleryFaceCrop();
      c.faceCrop = null;
    });
    await _reportFaceWrite(
      card.id,
      _preferences.persistFaceSnapshot(
        card.id,
        GalleryFaceSnapshot.preset(preset),
      ),
      '卡面预设未能保存到本机。',
    );
  }

  Widget _faceSheet() {
    final session = c.faceCrop;
    final card = _faceTarget;
    if (card == null || (session != null && session.cardId != card.id)) {
      return _text('未找到这张卡片');
    }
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
                          onPressed: () => _selectFacePreset(pair.$1),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.all(4),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(
                                color:
                                    card.face == pair.$1 &&
                                        card.image == null &&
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

/// The same scrollable body and focus scope stay mounted across presentations.
class _GallerySheet extends StatefulWidget {
  const _GallerySheet({
    super.key,
    required this.title,
    required this.layout,
    required this.trip,
    required this.content,
    required this.tokens,
    required this.reduceMotion,
    required this.onClose,
  });

  final String title;
  final _GalleryModalLayout layout;
  final bool trip;
  final Widget Function(ScrollController) content;
  final GalleryTokens tokens;
  final bool reduceMotion;
  final VoidCallback onClose;

  @override
  State<_GallerySheet> createState() => _GallerySheetState();
}

class _GallerySheetState extends State<_GallerySheet> {
  static const medium = .57;
  static const minimum = .42;
  static const expanded = .9;
  double get _initial => medium;

  final _sheetController = DraggableScrollableController();
  final _sizedScroll = ScrollController();
  ScrollController? _tripScroll;
  VelocityTracker? _velocity;
  int? _pointer;
  double? _target;
  bool _resized = false;
  bool _closing = false;

  Widget _content(ScrollController controller) {
    if (widget.trip) _tripScroll = controller;
    return widget.content(controller);
  }

  @override
  void didUpdateWidget(_GallerySheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.layout.isDrawer == oldWidget.layout.isDrawer) return;
    // PageStorage normally records the offset at scroll end. The old
    // scrollable is replaced before then when resizing during a drag/fling.
    final scroll = _tripScroll;
    if (scroll != null && scroll.hasClients) {
      final position = scroll.position;
      final storage = position.context.storageContext;
      PageStorage.maybeOf(storage)?.writeState(storage, position.pixels);
    }
    _pointer = null;
    _velocity = null;
    _target = null;
    _closing = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sheetController.isAttached) return;
      final route = ModalRoute.of(context);
      if (route is _GalleryPopupRoute) route._dragVisibility.value = 1;
      if (!widget.layout.isDrawer) _sheetController.jumpTo(_initial);
    });
  }

  void _onPointerDown(PointerDownEvent event) {
    if (widget.layout.isDrawer ||
        _pointer != null ||
        !_sheetController.isAttached ||
        _closing) {
      return;
    }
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
    final canceled = event is PointerCancelEvent;
    final velocity = !canceled ? tracker.getVelocity().pixelsPerSecond.dy : 0.0;
    _pointer = null;
    _velocity = null;
    if (!resized || !_sheetController.isAttached || _closing) return;
    final extent = _sheetController.size;
    if (extent == expanded && velocity <= 0) return;
    final projectionSeconds =
        GalleryMotion.sheetSnapProjection.inMilliseconds / 1000;
    final projected =
        extent - _sheetController.pixelsToSize(velocity * projectionSeconds);
    final stop = [
      if (!canceled) minimum,
      _initial,
      expanded,
    ].reduce((a, b) => (projected - a).abs() <= (projected - b).abs() ? a : b);
    // Let Scrollable release its drag before taking over the settling motion.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_sheetController.isAttached ||
          _pointer != null ||
          _closing ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (_sheetController.size == minimum && stop == minimum) {
        _closeAtMinimum();
      } else if (widget.reduceMotion || _sheetController.size == stop) {
        _sheetController.jumpTo(stop);
      } else {
        _target = stop;
        unawaited(
          _sheetController.animateTo(
            stop,
            duration: GalleryMotion.sheetSnap,
            curve: GalleryMotion.sheetSnapCurve,
          ),
        );
      }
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
    if (widget.layout.isDrawer) return false;
    if (_pointer != null) _resized = true;
    if (_target == notification.extent) _target = null;
    final route = ModalRoute.of(context);
    if (route is _GalleryPopupRoute && !_closing) {
      route._dragVisibility.value = (notification.extent / _initial).clamp(
        0.0,
        1.0,
      );
    }
    if (!_closing &&
        _pointer == null &&
        notification.extent <= notification.minExtent + .001) {
      _closeAtMinimum();
    }
    return false;
  }

  void _closeAtMinimum() {
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _closing &&
          !widget.layout.isDrawer &&
          ModalRoute.of(context)?.isCurrent == true) {
        widget.onClose();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Reserve the trip content height on the first visible frame. The 90%
  /// ceiling still scrolls long details or enlarged text.
  Widget _contentSizedSheet() {
    final t = widget.tokens;
    const corners = BorderRadius.vertical(top: Radius.circular(24));
    return KeyedSubtree(
      key: const ValueKey('gallery-sheet'),
      child: LayoutBuilder(
        builder: (context, constraints) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: constraints.maxHeight * expanded,
          ),
          child: _tripSurface(
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: corners,
                boxShadow: t.shadows(GalleryElevation.modal),
              ),
              child: Material(
                key: const ValueKey('gallery-modal-surface'),
                color: t.raised,
                shape: RoundedRectangleBorder(
                  borderRadius: corners,
                  side: BorderSide(color: t.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 8),
                      child: Center(
                        child: Container(
                          key: const ValueKey('gallery-sheet-handle'),
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: t.mutedText,
                            borderRadius: BorderRadius.circular(2),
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
                    Flexible(fit: FlexFit.loose, child: _content(_sizedScroll)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tripSurface(Widget child) =>
      widget.trip ? _GalleryTripSurface(child: child) : child;

  @override
  void dispose() {
    _sheetController.dispose();
    _sizedScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    const radius = Radius.circular(24);
    final drawer = widget.layout.isDrawer;
    final corners = drawer
        ? const BorderRadius.horizontal(left: radius)
        : const BorderRadius.vertical(top: radius);
    return Align(
      alignment: drawer ? Alignment.centerRight : Alignment.bottomCenter,
      child: AnimatedContainer(
        duration: widget.reduceMotion
            ? Duration.zero
            : GalleryMotion.drawerResize,
        curve: GalleryMotion.standard,
        width: drawer ? widget.layout.drawerWidth : null,
        constraints: drawer ? null : const BoxConstraints(maxWidth: 520),
        child: FocusScope(
          autofocus: true,
          child: Focus(
            autofocus: true,
            skipTraversal: true,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.escape) {
                widget.onClose();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              label: widget.title,
              explicitChildNodes: true,
              child: Listener(
                onPointerDown: _onPointerDown,
                onPointerMove: _onPointerMove,
                onPointerUp: _releasePointer,
                onPointerCancel: _releasePointer,
                child: NotificationListener<DraggableScrollableNotification>(
                  onNotification: _onExtent,
                  child: widget.trip && !drawer
                      ? GalleryRoutePopupDrag(
                          route: ModalRoute.of(context)!,
                          onProgressChanged: (progress) {
                            final route = ModalRoute.of(context);
                            if (route is _GalleryPopupRoute) {
                              route._dragVisibility.value = 1 - progress;
                            }
                          },
                          child: _contentSizedSheet(),
                        )
                      : DraggableScrollableSheet(
                          key: const ValueKey('gallery-sheet'),
                          controller: _sheetController,
                          expand: false,
                          initialChildSize: drawer ? 1 : _initial,
                          minChildSize: drawer ? 1 : minimum,
                          maxChildSize: drawer ? 1 : expanded,
                          builder: (context, scrollController) => _tripSurface(
                            DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: corners,
                                boxShadow: t.shadows(GalleryElevation.modal),
                              ),
                              child: Material(
                                key: const ValueKey('gallery-modal-surface'),
                                color: t.raised,
                                shape: RoundedRectangleBorder(
                                  borderRadius: corners,
                                  side: BorderSide(color: t.line),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Column(
                                  children: [
                                    if (drawer)
                                      const SizedBox.shrink()
                                    else
                                      GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onVerticalDragUpdate: _dragHandle,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            top: 10,
                                            bottom: 8,
                                          ),
                                          child: Center(
                                            child: Container(
                                              key: const ValueKey(
                                                'gallery-sheet-handle',
                                              ),
                                              width: 40,
                                              height: 4,
                                              decoration: BoxDecoration(
                                                color: t.mutedText,
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        18,
                                        drawer ? 8 : 0,
                                        8,
                                        6,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              widget.title,
                                              style: GalleryTypography.section
                                                  .copyWith(
                                                    color: t.text,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: '关闭',
                                            onPressed: widget.onClose,
                                            icon: const Icon(
                                              Icons.close_rounded,
                                              size: 21,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Divider(height: 1, color: t.line),
                                    Expanded(child: _content(scrollController)),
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
  final Future<void> Function(String) onSubmit;
  @override
  State<_GalleryNameForm> createState() => _GalleryNameFormState();
}

class _GalleryNameFormState extends State<_GalleryNameForm> {
  late final TextEditingController _input;
  bool _submitting = false;

  Future<void> _submit(String value) async {
    if (_submitting || value.trim().isEmpty) return;
    final route = ModalRoute.of(context);
    if (route is _GalleryPopupRoute &&
        route.configuration.controller.navigationStack.last.id !=
            route.configuration.entry.id) {
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.onSubmit(value);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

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
          onSubmitted: _submit,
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
              onPressed: _submitting || _input.text.trim().isEmpty
                  ? null
                  : () => _submit(_input.text),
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
