part of 'gallery_app.dart';

/// Fires one selection click when a user-driven vertical scroll reaches the end.
class _GalleryScrollEndHaptic extends StatefulWidget {
  const _GalleryScrollEndHaptic({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_GalleryScrollEndHaptic> createState() =>
      _GalleryScrollEndHapticState();
}

class _GalleryScrollEndHapticState extends State<_GalleryScrollEndHaptic> {
  final _userScrolling = <Object>{};
  final _fired = <Object>{};

  Object _scrollId(ScrollNotification notification) =>
      notification.context ?? notification.metrics;

  bool _markUserScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      return notification.dragDetails != null;
    }
    if (notification is ScrollUpdateNotification) {
      return notification.dragDetails != null;
    }
    if (notification is OverscrollNotification) {
      return notification.dragDetails != null;
    }
    return false;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification.metrics.maxScrollExtent <= 0.5) return false;
    final id = _scrollId(notification);
    if (_markUserScroll(notification)) {
      _userScrolling.add(id);
    }
    final atEnd =
        notification.metrics.pixels >=
        notification.metrics.maxScrollExtent - 0.5;
    if (_userScrolling.contains(id) && atEnd && !_fired.contains(id)) {
      _fired.add(id);
      if (widget.enabled) HapticFeedback.selectionClick();
    } else if (!atEnd) {
      _fired.remove(id);
    }
    if (notification is ScrollEndNotification) {
      _userScrolling.remove(id);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: widget.child,
      );
}

/// Match the two red channel values in app_mark.svg to the animated colours.
/// Applying the filter at paint time keeps a single cached SVG picture.
ColorFilter _galleryBrandFilter(Color foreground, Color background) {
  const ink = 78.0;
  const paper = 213.0;
  List<double> row(double foreground, double background) {
    final gain = (background - foreground) * 255 / (paper - ink);
    return [gain, 0, 0, 0, foreground * 255 - gain * ink];
  }

  return ColorFilter.matrix([
    ...row(foreground.r, background.r),
    ...row(foreground.g, background.g),
    ...row(foreground.b, background.b),
    0,
    0,
    0,
    1,
    0,
  ]);
}

Column _stretchColumn(List<Widget> children) =>
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

Column _leadingColumn(List<Widget> children) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);

extension _GalleryComponents on _GalleryViewState {
  double get _extraTextScale =>
      math.max(0, MediaQuery.textScalerOf(context).scale(14) / 14 - 1);
  double _measureTextWidth(String value, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }

  Widget _text(
    String value, {
    double? size,
    TextStyle role = GalleryTypography.body,
    Color? color,
    FontWeight? weight,
    double? height,
    int? lines,
    TextAlign? align,
    bool mono = false,
  }) => Text(
    value,
    maxLines: lines,
    overflow: lines == null ? null : TextOverflow.ellipsis,
    textAlign: align,
    style: role.copyWith(
      fontSize: size,
      height: height,
      color: color ?? t.text,
      fontWeight: weight,
      fontFamily: mono ? 'monospace' : null,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );

  Widget _caption(
    String value, {
    Color? color,
    int? lines,
    TextAlign? align,
    bool mono = false,
  }) => _text(
    value,
    role: GalleryTypography.caption,
    color: color ?? t.muted,
    lines: lines,
    align: align,
    mono: mono,
  );

  Widget _mutedLabel(String value, {TextAlign? align}) =>
      _text(value, role: GalleryTypography.label, color: t.muted, align: align);

  Widget _goHomeButton() =>
      _button('前往首页', () => c.navigate(GalleryPage.home), primary: true);

  Widget _panelRows(List<Widget> rows) =>
      _panel(Column(children: rows), padding: EdgeInsets.zero);

  Widget _gap([double value = 12]) => SizedBox(height: value);
  Widget _panel(
    Widget child, {
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
    Color? color,
    double radius = 18,
    bool border = true,
  }) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      boxShadow: t.shadows(GalleryElevation.card),
    ),
    child: _GallerySurface(
      color: color ?? t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: border ? BorderSide(color: t.line) : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    ),
  );

  Widget _mainHeader() {
    final page = c.mainPage;
    final title = switch (page) {
      GalleryPage.home => 'TrafArch',
      GalleryPage.trips => '行程',
      GalleryPage.expert => '专家分析',
      GalleryPage.cards => '卡包',
      _ => '足迹',
    };
    final live = _GalleryLiveScope.of(context);
    final home = page == GalleryPage.home;
    // Keep the title baseline and action row stable when the widest main
    // header stacks, even on pages that only display Settings.
    const actionWidth = 134.0;
    const headerReserve = actionWidth + 12;
    final extra = switch (page) {
      GalleryPage.home => _icon(
        Icons.qr_code_scanner_rounded,
        '扫码',
        live == null
            ? () => c.navigate(GalleryPage.qr)
            : () async {
                if (!await live.openQr() && mounted) {
                  _toast(
                    'NFC 尚未关闭，无法进入扫码。请重试。',
                    type: GalleryFeedbackType.error,
                  );
                }
              },
        outlined: false,
        grouped: true,
        color: t.text,
      ),
      GalleryPage.expert when live == null => _icon(
        Icons.download_outlined,
        '导出卡片记录',
        () => c.export(),
        outlined: false,
        grouped: true,
        color: t.text,
      ),
      _ => null,
    };
    final extraAction = extra == null
        ? const SizedBox(key: ValueKey('no-header-extra'), height: 44)
        : Row(
            key: ValueKey('header-extra-${page.name}'),
            mainAxisSize: MainAxisSize.min,
            children: [
              if (home) ...[
                _ArchivePressTarget(
                  key: const ValueKey('annual-entry'),
                  child: _icon(
                    Icons.calendar_today_outlined,
                    '年度总结',
                    () => c.navigate(GalleryPage.annual),
                    outlined: false,
                    grouped: true,
                    color: t.text,
                  ),
                ),
                SizedBox(
                  height: 20,
                  child: VerticalDivider(width: 1, thickness: 1, color: t.line),
                ),
              ],
              extra,
              SizedBox(
                height: 20,
                child: VerticalDivider(width: 1, thickness: 1, color: t.line),
              ),
            ],
          );
    return Padding(
      key: const ValueKey('main-page-header'),
      padding: EdgeInsets.fromLTRB(
        16,
        _compactHeight ? 8 : 18,
        16,
        _compactHeight ? 8 : 14,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final titleWidth = math.max(
            _measureTextWidth('专家分析', GalleryTypography.page),
            38 + _measureTextWidth('TrafArch', GalleryTypography.section),
          );
          final stacked = constraints.maxWidth < titleWidth + headerReserve;
          return Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              SizedBox(
                width: stacked
                    ? constraints.maxWidth
                    : constraints.maxWidth - headerReserve,
                height: math.max(
                  44,
                  MediaQuery.textScalerOf(context).scale(32),
                ),
                child: Semantics(
                  header: true,
                  child: Row(
                    children: [
                      if (page == GalleryPage.home) ...[
                        SvgPicture.asset(
                          'assets/icon/app_mark.svg',
                          key: const ValueKey('gallery-brand-mark'),
                          width: 30,
                          height: 30,
                          colorFilter: _galleryBrandFilter(t.action, t.tone),
                          excludeFromSemantics: true,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: _text(
                          title,
                          role: page == GalleryPage.home
                              ? GalleryTypography.section
                              : GalleryTypography.page,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: actionWidth,
                height: 44,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _actionGroup('main', [
                    if (_reduceMotion)
                      extraAction
                    else
                      AnimatedSize(
                        duration: _GalleryMotion.page,
                        curve: _GalleryMotion.curve,
                        alignment: Alignment.centerRight,
                        child: AnimatedSwitcher(
                          duration: _reduceMotion
                              ? Duration.zero
                              : _GalleryMotion.page,
                          reverseDuration: _reduceMotion
                              ? Duration.zero
                              : _GalleryMotion.content,
                          switchInCurve: _GalleryMotion.decelerate,
                          switchOutCurve: _GalleryMotion.accelerate,
                          transitionBuilder: (child, animation) =>
                              FadeTransition(
                                opacity: animation,
                                child: ScaleTransition(
                                  scale: animation.drive(
                                    Tween(begin: .85, end: 1.0),
                                  ),
                                  child: child,
                                ),
                              ),
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.centerRight,
                            children: [
                              for (final child in previous)
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: ExcludeFocus(
                                      child: ExcludeSemantics(
                                        child: OverflowBox(
                                          minWidth: 0,
                                          maxWidth: actionWidth - 44,
                                          alignment: Alignment.centerRight,
                                          child: child,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ?current,
                            ],
                          ),
                          child: extraAction,
                        ),
                      ),
                    _icon(
                      Icons.settings_outlined,
                      '设置',
                      () => c.navigate(GalleryPage.settings),
                      outlined: false,
                      grouped: true,
                      color: t.text,
                    ),
                  ], dividers: false),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _header(String title, {bool back = false}) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 14),
    child: _leadingColumn([
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            if (back) ...[
              _icon(Icons.arrow_back_rounded, '返回', c.back),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Semantics(
                header: true,
                child: _text(title, role: GalleryTypography.page),
              ),
            ),
            if (!back)
              _actionGroup('page', [
                _icon(
                  Icons.settings_outlined,
                  '设置',
                  () => c.navigate(GalleryPage.settings),
                  outlined: false,
                  grouped: true,
                  color: t.text,
                ),
              ]),
          ],
        ),
      ),
    ]),
  );

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback action, {
    Color? color,
    bool outlined = true,
    bool grouped = false,
  }) => SizedBox(
    width: 44,
    height: 44,
    child: IconButton(
      onPressed: action,
      tooltip: label,
      style: IconButton.styleFrom(
        side: outlined ? BorderSide(color: t.line) : BorderSide.none,
        shape: grouped ? GalleryGeometry.buttonShape : const CircleBorder(),
        foregroundColor: color ?? t.muted,
        padding: EdgeInsets.zero,
      ),
      icon: Icon(icon, size: 21),
    ),
  );

  Widget _actionGroup(
    String id,
    List<Widget> actions, {
    bool dividers = true,
  }) => DecoratedBox(
    key: ValueKey('$id-action-group'),
    decoration: BoxDecoration(
      color: t.surface2,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < actions.length; i++) ...[
          if (dividers && i > 0)
            SizedBox(
              height: 20,
              child: VerticalDivider(width: 1, thickness: 1, color: t.line),
            ),
          actions[i],
        ],
      ],
    ),
  );

  Widget _button(
    String label,
    VoidCallback? action, {
    IconData? icon,
    bool primary = false,
    bool dangerFilled = false,
  }) {
    final enabled = action != null;
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
      backgroundColor: WidgetStatePropertyAll(
        !enabled
            ? t.surfaceContainer
            : dangerFilled
            ? t.dangerFill
            : primary
            ? t.action
            : t.surface,
      ),
      foregroundColor: WidgetStatePropertyAll(
        !enabled
            ? t.muted
            : dangerFilled
            ? t.onDangerFill
            : primary
            ? t.onAction
            : t.onTone,
      ),
      side: WidgetStatePropertyAll(
        BorderSide(
          color: !enabled
              ? t.outlineSoft
              : primary || dangerFilled
              ? Colors.transparent
              : t.outline,
        ),
      ),
      shape: const WidgetStatePropertyAll(GalleryGeometry.buttonShape),
      textStyle: const WidgetStatePropertyAll(GalleryTypography.button),
    );
    return GalleryPressFeedback(
      enabled: enabled,
      child: TextButton(
        onPressed: action,
        style: style,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 17),
              const SizedBox(width: 8),
            ],
            Flexible(child: Text(label, textAlign: TextAlign.center)),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label, {FontWeight? weight}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: t.secondaryContainer,
      borderRadius: BorderRadius.circular(30),
    ),
    child: _text(
      label,
      role: GalleryTypography.caption,
      height: 18 / 11,
      color: t.onSecondaryContainer,
      weight: weight ?? FontWeight.w500,
    ),
  );

  Widget _copyAccessCode(String code) => _button(
    '复制 Access Code',
    () => _copyText(code, 'Access Code'),
    icon: Icons.copy_outlined,
  );

  Widget _sectionTitle(String title, {String? trailing}) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 20, 2, 10),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 12,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _CanvasLabel(_text(title, role: GalleryTypography.section)),
        if (trailing != null) _CanvasLabel(_caption(trailing)),
      ],
    ),
  );

  Widget _kv(String label, String? value, {bool mono = false}) => Container(
    constraints: const BoxConstraints(minHeight: 44),
    padding: const EdgeInsets.symmetric(vertical: 11),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: t.line)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: math.min(112.0, MediaQuery.sizeOf(context).width * .35),
          child: _mutedLabel(label),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _text(
            value ?? '未知',
            role: GalleryTypography.field,
            align: TextAlign.right,
            mono: mono,
          ),
        ),
      ],
    ),
  );

  Widget _empty(
    String title,
    String subtitle, {
    IconData icon = Icons.credit_card_outlined,
    Widget? action,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
    child: _CanvasLabel(
      Column(
        children: [
          Icon(icon, size: 40, color: t.onTone),
          _gap(16),
          _text(
            title,
            role: GalleryTypography.card,
            weight: FontWeight.w600,
            align: TextAlign.center,
          ),
          _gap(8),
          _mutedLabel(subtitle, align: TextAlign.center),
          if (action != null) ...[_gap(18), action],
        ],
      ),
    ),
  );

  Widget _tabs(
    List<String> labels,
    int selected,
    ValueChanged<int> onSelected, {
    bool scroll = false,
    String? id,
  }) {
    Widget button(int i) => Padding(
      padding: const EdgeInsets.all(3),
      child: Semantics(
        selected: selected == i,
        child: TextButton(
          onPressed: () {
            if (selected != i) _selectionClick();
            onSelected(i);
          },
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 42),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            backgroundColor: Colors.transparent,
            foregroundColor: selected == i ? t.onTone : t.muted,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
            ),
            textStyle: GalleryTypography.label,
          ),
          child: Text(
            labels[i],
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
          ),
        ),
      ),
    );
    Widget track(List<double> widths) => Stack(
      children: [
        AnimatedPositionedDirectional(
          duration: _reduceMotion ? Duration.zero : _GalleryMotion.capsule,
          curve: _GalleryMotion.curve,
          start: widths.take(selected).fold(0.0, (a, b) => a + b) + 3,
          top: 3,
          bottom: 3,
          width: widths[selected] - 6,
          child: IgnorePointer(
            child: DecoratedBox(
              key: ValueKey('segments-${id ?? labels.first}-indicator'),
              decoration: BoxDecoration(
                color: t.tone,
                borderRadius: BorderRadius.circular(13),
              ),
            ),
          ),
        ),
        Row(
          children: List.generate(
            labels.length,
            (i) => SizedBox(width: widths[i], child: button(i)),
          ),
        ),
      ],
    );
    // Scrollable segments keep their natural text widths. The same indicator
    // moves across both equal-width and scrolling tracks without replacing it.
    final naturalWidths = labels
        .map((label) => _measureTextWidth(label, GalleryTypography.label) + 32)
        .toList();
    return Focus(
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        final next = key == LogicalKeyboardKey.arrowRight
            ? (selected + 1) % labels.length
            : key == LogicalKeyboardKey.arrowLeft
            ? (selected + labels.length - 1) % labels.length
            : key == LogicalKeyboardKey.home
            ? 0
            : key == LogicalKeyboardKey.end
            ? labels.length - 1
            : null;
        if (next == null) return KeyEventResult.ignored;
        if (next != selected) _selectionClick();
        onSelected(next);
        return KeyEventResult.handled;
      },
      child: Container(
        decoration: BoxDecoration(
          color: t.segmentTrack,
          borderRadius: BorderRadius.circular(16),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final equalWidth = constraints.maxWidth / labels.length;
            final scrolling =
                scroll || naturalWidths.any((width) => width > equalWidth);
            final widths = scrolling
                ? naturalWidths
                : List.filled(labels.length, equalWidth);
            return _GallerySegmentViewport(
              storageKey: id == null
                  ? null
                  : PageStorageKey('gallery-${c.generation}-$id'),
              widths: widths,
              viewportWidth: constraints.maxWidth,
              selected: selected,
              reduceMotion: _reduceMotion,
              child: track(widths),
            );
          },
        ),
      ),
    );
  }

  Widget _selectorButton(
    GalleryOverlay overlay, {
    required String anchor,
    required String label,
    required String tooltip,
  }) => _menuAnchor(
    anchor,
    Semantics(
      button: true,
      expanded: c.overlay == overlay,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          key: ValueKey(anchor),
          borderRadius: BorderRadius.circular(14),
          onTap: () => _openDropdown(overlay, anchor),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: t.surfaceContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: _text(
                      label,
                      role: GalleryTypography.label,
                      color: t.action,
                    ),
                  ),
                  Icon(Icons.expand_more_rounded, color: t.action, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _amount(GalleryCard card, {required double size}) => LayoutBuilder(
    builder: (context, constraints) {
      final value = c.balanceFor(card);
      final known = RegExp(r'\d').hasMatch(value);
      final display = known || card.tftBalances != null ? value : '余额暂不可用';
      return Semantics(
        label: known ? '余额 $value' : display,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: _text(
            display,
            size: !known
                ? math.min(size, 19)
                : value.length > 11
                ? size * .78
                : size,
            weight: FontWeight.w400,
            height: 1.2,
          ),
        ),
      );
    },
  );

  List<Color> _faceColors(String face) {
    final palette = GalleryCardFace.byId(face);
    return [palette.start, palette.end];
  }

  BoxDecoration _faceDecoration(
    GalleryCard card, {
    double radius = 22,
    bool border = true,
  }) => BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: _faceColors(card.face),
    ),
    border: border ? Border.all(color: const Color(0x29ffffff)) : null,
  );

  String? _balanceCurrency(GalleryCard card) => switch (c.tftSourceFor(card)) {
    TftBalanceSource.busPass => null,
    TftBalanceSource.tu || TftBalanceSource.local => 'CNY',
    null => card.currency?.name.toUpperCase(),
  };

  GalleryBalancePresentation _balancePresentation(GalleryCard card) =>
      GalleryBalancePresentation.parse(
        c.balanceFor(card),
        currencyCode: _balanceCurrency(card),
      );

  Widget _cardBadge(GalleryCard card, _FaceInk? ink, {required String id}) {
    if (_AicBrand.of(card) case final brand?) {
      return SizedBox(
        key: ValueKey('$id-badge-${card.id}'),
        width: 48,
        height: 56,
        child: Center(child: _AicLogo(brand)),
      );
    }
    final brands = _faceBrands(card);
    Widget logo(String brand) => _brandLogo(card, brand, id: id, t: t);
    return SizedBox(
      key: ValueKey('$id-badge-${card.id}'),
      width: 48,
      height: 56,
      child: brands.isEmpty
          ? _faceRegion(
              ink,
              _FaceField.badge,
              Icon(
                Icons.contactless_outlined,
                key: ValueKey('$id-contactless-${card.id}'),
                size: 32,
                color: ink?.primary ?? t.onTone,
              ),
            )
          : brands.length == 1
          ? Center(child: logo(brands.single))
          : Column(
              children: [
                for (final (index, brand) in brands.indexed) ...[
                  if (index > 0) const SizedBox(height: 4),
                  Expanded(child: logo(brand)),
                ],
              ],
            ),
    );
  }

  Widget _cardMetadata(GalleryCard card, _FaceInk? ink, {required String id}) {
    final art = _AicBrand.artwork(card);
    final color = ink?.secondary ?? art?.secondary ?? t.cardTextSecondary;
    final issuer = card.amusementIc?.issuer;
    const caption = GalleryTypography.caption;
    return _stretchColumn([
      _gap(10),
      Divider(
        key: ValueKey('$id-divider-${card.id}'),
        height: 1,
        color: ink == null && art == null
            ? t.cardDivider
            : color.withValues(alpha: .18),
      ),
      _gap(10),
      LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          key: ValueKey('$id-footer-${card.id}'),
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _faceRegion(
                  ink,
                  _FaceField.number,
                  _text(
                    card.amusementIc == null
                        ? '${card.city} · ${card.type}'
                        : issuer != null && _aicTitle(card) != issuer
                        ? 'FeliCa · $issuer'
                        : 'FeliCa · Amusement IC',
                    role: caption,
                    size: 13,
                    height: 18 / 13,
                    color: color,
                  ),
                ),
                const SizedBox(width: 12),
                _faceRegion(
                  ink,
                  _FaceField.date,
                  _text(
                    '最近读取 ${card.readDateLabel}',
                    role: caption,
                    size: 11,
                    height: 16 / 11,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _face(GalleryCard card) =>
      _withFaceInk(card, (ink) => _homeFace(card, ink));

  Widget _homeFace(GalleryCard card, _FaceInk? ink) {
    if (_AicBrand.artwork(card) case final brand?) return _AicFace(card, brand);
    final foreground = ink?.primary ?? _faceForegroundOf(card);
    final balance = _balancePresentation(card);
    final numberStyle = GalleryTypography.amount.copyWith(
      inherit: false,
      color: foreground,
      fontSize: 20,
      height: 26 / 20,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final unitStyle = GalleryTypography.caption.copyWith(
      inherit: false,
      color: ink?.secondary ?? foreground,
      fontSize: 14,
      height: 20 / 14,
    );
    return Container(
      key: ValueKey('card-face-${card.id}'),
      constraints: const BoxConstraints(minHeight: 204),
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: _faceDecoration(card, border: card.image == null),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (card.image != null)
            Positioned.fill(
              child: _FaceCropImage(card: card, ink: ink!),
            ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: IntrinsicHeight(
              child: _stretchColumn([
                Align(
                  alignment: Alignment.topLeft,
                  child: _faceRegion(
                    ink,
                    _FaceField.title,
                    Text(
                      card.name,
                      key: ValueKey('face-title-${card.id}'),
                      style: GalleryTypography.card.copyWith(
                        color: ink?.title ?? foreground,
                        fontSize: 20,
                        height: 26 / 20,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: _faceBalanceAndNumber(
                            card,
                            balance,
                            ink,
                            numberStyle: numberStyle,
                            unitStyle: unitStyle,
                          ),
                        ),
                      ),
                      if (_faceBrands(card).isNotEmpty) ...[
                        const SizedBox(width: 10),
                        _FaceBrandMark(card: card, id: 'face'),
                      ],
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _navigation() => _GalleryBottomBar(
    inputs: (
      controller: c,
      page: c.mainPage,
      docked: c.docked,
      tokens: t,
      media: MediaQuery.of(context),
      // The normalized MediaQuery can stay identical when only the visual
      // navigation inset changes inside a taller gesture region.
      bottomSpace: _navLayout.bottomSpace,
      direction: Directionality.of(context),
    ),
    measure: _measureTextWidth,
    builder: _buildNavigation,
  );

  Widget _buildNavigation(double minimumItemWidth) => Builder(
    builder: (context) =>
        _navigationBar(minimumItemWidth, _SurfaceFinish.enabled(context)),
  );

  Widget _navigationBar(double minimumItemWidth, bool material) {
    const pages = GalleryController.visibleMainPages;
    const names = _galleryDestinationLabels;
    const icons = _galleryDestinationIcons;
    final selectedIndex = pages.indexOf(c.mainPage);
    final layout = _navLayout;
    final windowWidth =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final side = ((windowWidth - pages.length * 48) / 2).clamp(0.0, 16.0);
    final floatingRadius = BorderRadius.circular(layout.contentHeight / 2);
    final floatingShape = RoundedSuperellipseBorder(
      borderRadius: floatingRadius,
    );
    final border = t.floatingNavigationBorder;

    void select(int index) {
      final page = pages[index];
      if (page == c.mainPage) return;
      if (c.hapticEnabled) HapticFeedback.selectionClick();
      c.navigate(page);
    }

    final bar = Container(
      key: const ValueKey('nav-bar'),
      height: layout.contentHeight,
      padding: c.docked ? const EdgeInsets.fromLTRB(8, 4, 8, 0) : null,
      decoration: c.docked
          ? BoxDecoration(
              color: material ? Colors.transparent : t.dockedNavigationSurface,
            )
          : ShapeDecoration(
              color: material
                  ? Colors.transparent
                  : t.surface.withValues(alpha: .78),
              shape: floatingShape,
            ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final itemWidth = constraints.maxWidth / pages.length;
          final showLabels = minimumItemWidth <= itemWidth;
          Widget items(int? previewIndex) => Row(
            children: [
              for (var index = 0; index < pages.length; index++)
                Expanded(
                  child: _GalleryNavigationItem(
                    key: ValueKey('nav-${pages[index].name}'),
                    label: names[index],
                    icon: icons[index],
                    selected: selectedIndex == index,
                    highlighted: (previewIndex ?? selectedIndex) == index,
                    docked: c.docked,
                    tokens: t,
                    reduceMotion: _reduceMotion,
                    showLabel: showLabels,
                    onTap: () => select(index),
                  ),
                ),
            ],
          );
          if (c.docked) return items(null);
          return _GalleryFloatingTrack(
            count: pages.length,
            selectedIndex: selectedIndex,
            itemWidth: itemWidth,
            height: layout.contentHeight,
            color: t.tone,
            reduceMotion: _reduceMotion,
            onSelect: select,
            items: items,
          );
        },
      ),
    );
    Widget finished(Widget content) => Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: ClipRect(child: _SurfaceFinish(t.surface, grouped: false)),
        ),
        content,
      ],
    );

    if (c.docked) {
      final docked = ColoredBox(
        key: const ValueKey('gallery-docked-bar'),
        color: material ? Colors.transparent : t.dockedNavigationSurface,
        child: Padding(
          padding: EdgeInsets.only(bottom: layout.bottomSpace),
          child: SafeArea(
            top: false,
            bottom: false,
            child: GalleryReadingSurface(child: bar),
          ),
        ),
      );
      return material ? finished(docked) : docked;
    }
    return Padding(
      padding: EdgeInsets.only(
        left: side + MediaQuery.paddingOf(context).left,
        right: side + MediaQuery.paddingOf(context).right,
        bottom: layout.bottomSpace,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: floatingShape,
            shadows: t.floatingNavigationShadows,
          ),
          child: Container(
            foregroundDecoration: border == null
                ? null
                : ShapeDecoration(shape: floatingShape.copyWith(side: border)),
            child: ClipRSuperellipse(
              borderRadius: floatingRadius,
              child: material
                  ? finished(bar)
                  : BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                      child: bar,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hexBox(String value) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: t.surface2,
      borderRadius: BorderRadius.circular(14),
    ),
    child: SelectionArea(
      child: Text(
        value,
        style: GalleryTypography.caption.copyWith(
          fontFamily: 'monospace',
          color: t.text,
        ),
      ),
    ),
  );

  Widget _expandLazy(
    String id,
    String title,
    List<Widget> Function() buildChildren, {
    bool initiallyOpen = false,
    bool collapsible = true,
    bool surface = true,
  }) {
    final open =
        !collapsible ||
        c.expanded.contains(id) ||
        initiallyOpen && !c.expanded.contains('closed:$id');
    final body = _stretchColumn([
      Semantics(
        expanded: open,
        child: InkWell(
          onTap: collapsible
              ? () => c.update(() {
                  if (open) {
                    c.expanded.remove(id);
                    c.expanded.add('closed:$id');
                  } else {
                    c.expanded.remove('closed:$id');
                    c.expanded.add(id);
                  }
                })
              : null,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: surface ? 16 : 2,
              vertical: 14,
            ),
            child: Row(
              children: [
                Expanded(
                  child: _text(
                    title,
                    role: GalleryTypography.label,
                    weight: FontWeight.w600,
                  ),
                ),
                if (collapsible) _expandArrow(open),
              ],
            ),
          ),
        ),
      ),
      _collapse(
        open,
        (_) => Padding(
          padding: EdgeInsets.fromLTRB(
            surface ? 16 : 0,
            0,
            surface ? 16 : 0,
            12,
          ),
          child: _stretchColumn(buildChildren()),
        ),
      ),
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: surface ? _panel(body, padding: EdgeInsets.zero) : body,
    );
  }
}

/// Preserve manual horizontal scrolling; reveal a newly selected segment and
/// recheck it when changing window width or system text size.
class _GallerySegmentViewport extends StatefulWidget {
  const _GallerySegmentViewport({
    required this.storageKey,
    required this.widths,
    required this.viewportWidth,
    required this.selected,
    required this.reduceMotion,
    required this.child,
  });
  final Key? storageKey;
  final List<double> widths;
  final double viewportWidth;
  final int selected;
  final bool reduceMotion;
  final Widget child;
  @override
  State<_GallerySegmentViewport> createState() =>
      _GallerySegmentViewportState();
}

class _GallerySegmentViewportState extends State<_GallerySegmentViewport> {
  final _scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_GallerySegmentViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected ||
        widget.viewportWidth != oldWidget.viewportWidth ||
        !listEquals(widget.widths, oldWidget.widths)) {
      _reveal();
    }
  }

  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients) return;
    final segmentStart = widget.widths
        .take(widget.selected)
        .fold(0.0, (a, b) => a + b);
    // The track's 3dp decoration padding need not move a manually scrolled tab.
    final start = segmentStart + 3;
    final end = segmentStart + widget.widths[widget.selected] - 3;
    final visible = _scroll.position.viewportDimension;
    final target =
        (start < _scroll.offset
                ? start
                : end > _scroll.offset + visible
                ? end - visible
                : _scroll.offset)
            .clamp(0.0, _scroll.position.maxScrollExtent);
    if ((target - _scroll.offset).abs() < .1) return;
    if (widget.reduceMotion) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: _GalleryMotion.capsule,
        curve: _GalleryMotion.curve,
      );
    }
  });
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    key: widget.storageKey,
    controller: _scroll,
    scrollDirection: Axis.horizontal,
    child: widget.child,
  );
}

/// Keep the segment strip mounted while restoring each pane's scroll offset.
class _GalleryTabbedList extends StatefulWidget {
  const _GalleryTabbedList({
    super.key,
    required this.listKey,
    required this.positionId,
    required this.padding,
    required this.children,
    this.leadingSliver,
  });
  final PageStorageKey<String> listKey;
  final String positionId;
  final EdgeInsets padding;
  final List<Widget> children;
  final Widget? leadingSliver;

  @override
  State<_GalleryTabbedList> createState() => _GalleryTabbedListState();
}

class _GalleryTabbedListState extends State<_GalleryTabbedList> {
  late final ScrollController _scroll;
  PageStorageBucket? _bucket;
  final Map<String, double> _offsets = {};
  bool _ready = false, _restoring = false;
  ValueKey<String> get _storageKey =>
      ValueKey('offsets-${widget.listKey.value}');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bucket = PageStorage.maybeOf(context);
    if (_ready) return;
    _ready = true;
    final saved = _bucket?.readState(context, identifier: _storageKey);
    if (saved is Map<String, double>) _offsets.addAll(saved);
    _scroll = ScrollController(
      keepScrollOffset: false,
      initialScrollOffset: _offsets[widget.positionId] ?? 0,
    );
  }

  void _remember(String positionId) {
    if (_restoring || !_scroll.hasClients) return;
    _offsets[positionId] = _scroll.offset;
    _bucket?.writeState(
      context,
      Map<String, double>.of(_offsets),
      identifier: _storageKey,
    );
  }

  @override
  void didUpdateWidget(_GalleryTabbedList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.positionId == oldWidget.positionId) return;
    _remember(oldWidget.positionId);
    _restoring = true;
    final target = widget.positionId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || target != widget.positionId || !_scroll.hasClients) {
        return;
      }
      // Restore after the incoming content has established its scroll extent.
      _scroll.jumpTo(
        (_offsets[target] ?? 0).clamp(0.0, _scroll.position.maxScrollExtent),
      );
      _restoring = false;
    });
  }

  @override
  void deactivate() {
    _remember(widget.positionId);
    super.deactivate();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.leadingSliver case final leading?) {
      return CustomScrollView(
        key: widget.listKey,
        controller: _scroll,
        slivers: [
          leading,
          SliverPadding(
            padding: widget.padding,
            sliver: SliverList.list(children: widget.children),
          ),
        ],
      );
    }
    return ListView(
      key: widget.listKey,
      controller: _scroll,
      padding: widget.padding,
      children: widget.children,
    );
  }
}

List<Widget> _faceBalanceAndNumber(
  GalleryCard card,
  GalleryBalancePresentation balance,
  _FaceInk? ink, {
  required TextStyle numberStyle,
  required TextStyle unitStyle,
}) {
  final cardNumber = _faceCardNumberText(card);
  final aic = card.amusementIc;
  final currencyLabel = _faceCurrencyLabel(balance.currencyLabel);
  final amount = Semantics(
    label: '余额，${balance.displayText}',
    excludeSemantics: true,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: balance.known
          ? Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                if (currencyLabel.isNotEmpty) ...[
                  Text(
                    currencyLabel,
                    key: ValueKey('face-currency-${card.id}'),
                    style: unitStyle,
                  ),
                  const SizedBox(width: 3),
                ],
                Text(
                  balance.number,
                  key: ValueKey('face-number-${card.id}'),
                  style: numberStyle,
                ),
              ],
            )
          : Text(
              balance.displayText,
              key: ValueKey('face-unknown-${card.id}'),
              style: numberStyle,
            ),
    ),
  );
  return [
    _faceRegion(
      ink,
      _FaceField.amount,
      aic == null
          ? amount
          : FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(_accessCodeLabel(card), style: numberStyle),
            ),
    ),
    const SizedBox(height: 4),
    _faceRegion(
      ink,
      _FaceField.number,
      Container(
        key: ValueKey('face-card-number-${card.id}'),
        child: Text(
          cardNumber,
          semanticsLabel: aic == null ? '卡号，$cardNumber' : cardNumber,
          textAlign: TextAlign.left,
          style: GalleryTypography.field.copyWith(
            fontFamily: 'monospace',
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 14,
            height: 20 / 14,
            fontWeight: FontWeight.w500,
            color: unitStyle.color,
          ),
        ),
      ),
    ),
  ];
}

String _accessCodeLabel(GalleryCard card) {
  final aic = card.amusementIc!;
  return aic.issuer != null && card.name != aic.displayName
      ? '${aic.issuer} · Access Code'
      : 'Access Code';
}

String _faceCardNumberText(GalleryCard card) {
  if (card.amusementIc case final identity?) {
    return identity.formattedAccessCode ?? '未读取';
  }
  final numbers = card.applicationNumbers;
  if (numbers.isEmpty) {
    final number = _formatFaceCardNumber(card.pan);
    final lingnanOnly =
        card.applications.length == 1 && card.applications.single == 'lingnan';
    if (lingnanOnly && number != '未提供' && number != '未知') {
      return 'LNP $number';
    }
    return number;
  }
  return numbers.entries
      .map((entry) {
        final number = _formatFaceCardNumber(entry.value);
        return switch (entry.key) {
          'TU' => number,
          final label when label.startsWith('岭南通') => 'LNP $number',
          final label when numbers.length > 1 => '$label $number',
          _ => number,
        };
      })
      .join('\n');
}

String _formatFaceCardNumber(String value) {
  final text = value.trim();
  if (text.isEmpty) return '未提供';
  final digits = text.replaceAll(RegExp(r'\s+'), '');
  if (!RegExp(r'^\d+$').hasMatch(digits)) return text;
  return RegExp(r'\d{1,4}')
      .allMatches(digits)
      .map((group) => group[0])
      .join(' ');
}

String _faceCurrencyLabel(String value) =>
    value.startsWith('CNY ') ? 'CN ${value.substring(4)}' : value;

List<String> _faceBrands(GalleryCard card) => [
  for (final application in [
    'tu',
    'cu',
    'lingnan',
    'shenzhen',
    'suica',
    'octopus',
  ])
    if (card.applications.contains(application)) application,
];

Color _faceForegroundOf(GalleryCard card) {
  if (card.image != null) {
    return GalleryCardFace.imageForeground;
  }
  return GalleryCardFace.byId(card.face).foreground;
}

String _brandAsset(String brand) => switch (brand) {
  'tu' => 'tunion',
  'lingnan' => 'lingnan-tong',
  'shenzhen' => 'shenzhen-tong',
  _ => brand,
};

String _brandPath(String brand) => switch (brand) {
  'cu' => 'assets/gallery/city-union-logo.png',
  'lingnan' || 'shenzhen' => 'assets/gallery/${_brandAsset(brand)}-logo.png',
  _ => 'assets/gallery/${_brandAsset(brand)}-logo.svg',
};

Future<void> _precacheBrand(BuildContext context, String brand) async {
  final path = _brandPath(brand);
  if (path.endsWith('.png')) {
    await precacheImage(AssetImage(path), context, onError: (_, _) {});
  } else {
    await SvgAssetLoader(path).loadBytes(context);
  }
}

Widget _brandLogo(
  GalleryCard card,
  String brand, {
  required String id,
  required GalleryTokens t,
}) {
  final key = ValueKey('$id-${_brandAsset(brand)}-${card.id}');
  final path = _brandPath(brand);
  if (path.endsWith('.png')) {
    return Image.asset(
      path,
      key: key,
      fit: BoxFit.contain,
      semanticLabel: switch (brand) {
        'cu' => '城市一卡通 CITY UNION',
        'lingnan' => '岭南通 Lingnan Pass',
        _ => '深圳通 Shenzhen Tong',
      },
    );
  }
  return SvgPicture.asset(
    path,
    key: key,
    colorFilter: brand == 'suica' && (t.dark || card.image != null)
        ? ColorFilter.mode(
            card.image == null ? t.text : _faceForegroundOf(card),
            BlendMode.srcIn,
          )
        : null,
    fit: BoxFit.contain,
    semanticsLabel: switch (brand) {
      'tu' => '交通联合 CHINA T-UNION',
      'suica' => 'Suica',
      _ => '八达通 Octopus',
    },
  );
}

class _FaceBrandMark extends StatelessWidget {
  const _FaceBrandMark({required this.card, required this.id});
  final GalleryCard card;
  final String id;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<GalleryTokens>()!;
    final brands = _faceBrands(card);
    final logoWidth = brands.length > 1 ? 64.0 : 68.0;
    final logoHeight = brands.length > 1 ? 42.0 : 44.0;
    const logoGap = 2.0;
    return SizedBox(
      key: ValueKey('$id-brand-${card.id}'),
      width: logoWidth,
      height: brands.length * logoHeight + (brands.length - 1) * logoGap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, brand) in brands.indexed) ...[
            if (index > 0) const SizedBox(height: logoGap),
            SizedBox(
              width: logoWidth,
              height: logoHeight,
              child: _brandLogo(card, brand, id: id, t: t),
            ),
          ],
        ],
      ),
    );
  }
}
