part of 'gallery_app.dart';

extension on GalleryGlanceType {
  bool get isAmount =>
      this == GalleryGlanceType.todaySpending ||
      this == GalleryGlanceType.monthSpending;

  String get label => switch (this) {
    GalleryGlanceType.cardCount => '卡片数量',
    GalleryGlanceType.todaySpending => '今日花销',
    GalleryGlanceType.todayTrips => '今日行程',
    GalleryGlanceType.monthSpending => '本月花销',
    GalleryGlanceType.knowledge => '知识库',
    GalleryGlanceType.recentCard => '最近使用',
  };

  IconData get icon => switch (this) {
    GalleryGlanceType.cardCount => Icons.credit_card_outlined,
    GalleryGlanceType.todaySpending => Icons.payments_outlined,
    GalleryGlanceType.todayTrips => Icons.route_outlined,
    GalleryGlanceType.monthSpending => Icons.calendar_month_outlined,
    GalleryGlanceType.knowledge => Icons.storage_outlined,
    GalleryGlanceType.recentCard => Icons.history_rounded,
  };
}

class _GlanceValue {
  const _GlanceValue(this.compact, {String? expanded, this.detail, this.cardId})
    : expanded = expanded ?? compact;

  static const loading = _GlanceValue('…', expanded: '加载中');
  static const empty = _GlanceValue('—', expanded: '暂无记录');
  static const error = _GlanceValue('!', expanded: '加载失败');
  static const unknown = _GlanceValue('?', expanded: '暂不可用');
  static const hidden = _GlanceValue('•••', expanded: '•••');

  final String compact;
  final String expanded;
  final String? detail;
  final String? cardId;
}

class _GallerySidebarGlance extends StatefulWidget {
  const _GallerySidebarGlance({
    required this.controller,
    required this.preferences,
    required this.progress,
    required this.onExpand,
    required this.enabled,
  });

  final GalleryController controller;
  final GalleryPreferences preferences;
  final double progress;
  final VoidCallback onExpand;
  final bool enabled;

  @override
  State<_GallerySidebarGlance> createState() => _GallerySidebarGlanceState();
}

class _GallerySidebarGlanceState extends State<_GallerySidebarGlance> {
  _GalleryLiveRead? _live;
  Stream<List<SavedCard>>? _wallet;
  final _spending = GalleryArchiveSpendingCache();
  (GalleryCurrency?, List<GalleryRecord>)? _directSpendingInput;
  GallerySpendingSummary? _directSpending;
  (GallerySpendingSummary, DateTime)? _rangeInput;
  final _rangeTotals = <GalleryGlanceType, _GlanceValue>{};
  List<GalleryRecord>? _countedTrips;
  DateTime? _countedDay;
  int _todayTrips = 0;
  final _itemKeys = {
    for (final type in GalleryGlanceType.values) type: GlobalKey(),
  };
  GalleryGlanceType? _pending;
  GalleryGlanceType? _highlight;
  Timer? _highlightTimer;
  bool _editing = false;

  void _syncWallet() {
    final prefs = widget.preferences;
    // The default layout includes both wallet items. Wait for the saved
    // selection before subscribing to the full index on a wide launch.
    final types = prefs.glance.types;
    if (prefs.glanceLoading ||
        (!types.contains(GalleryGlanceType.cardCount) &&
            !types.contains(GalleryGlanceType.recentCard))) {
      _wallet = null;
    } else {
      _wallet ??= _live?.app.cardRepository.watchWalletIndex();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final live = _GalleryLiveScope.of(context);
    if (identical(_live, live)) return;
    _live = live;
    _wallet = null;
    _syncWallet();
  }

  @override
  void didUpdateWidget(_GallerySidebarGlance oldWidget) {
    super.didUpdateWidget(oldWidget);
    // _GalleryNavigator already rebuilds the rail on preference changes.
    _syncWallet();
    if (!widget.enabled || widget.progress < oldWidget.progress) {
      _pending = null;
      _highlight = null;
      _highlightTimer?.cancel();
    } else if (_pending case final type? when widget.progress >= 1) {
      _pending = null;
      _highlight = type;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _highlight != type) return;
        if (_itemKeys[type]?.currentContext case final item?) {
          unawaited(Scrollable.ensureVisible(item, alignment: .5));
        }
        _highlightTimer?.cancel();
        _highlightTimer = Timer(GalleryMotion.glanceHighlight, () {
          if (mounted) setState(() => _highlight = null);
        });
      });
    }
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    super.dispose();
  }

  DateTime get _today =>
      _live?._today ?? galleryCalendarDay(GalleryController.clock);

  _GlanceValue _walletValue(
    GalleryGlanceType type,
    AsyncSnapshot<List<SavedCard>> wallet,
  ) {
    final count = type == GalleryGlanceType.cardCount;
    if (_live == null) {
      final cards = widget.controller.savedCards;
      if (count) return _countValue(cards.length, '张');
      // Frozen Gallery fixtures store the most recent read as civil text.
      GalleryCard? recent;
      DateTime? newest;
      for (final card in cards) {
        final date = _previewReadDate(card.when);
        if (date == null || (newest != null && !date.isAfter(newest))) continue;
        recent = card;
        newest = date;
      }
      if (recent == null || newest == null) return _GlanceValue.empty;
      return _recentValue(recent.id, recent.name, newest);
    }
    if (wallet.hasError) return _GlanceValue.error;
    final rows = wallet.data;
    if (rows == null || wallet.connectionState == ConnectionState.waiting) {
      return _GlanceValue.loading;
    }
    if (count) return _countValue(rows.length, '张');
    // The wallet index sorts known read times first, newest first.
    final card = rows.firstOrNull;
    final time = card?.lastReadAt;
    if (card == null || time == null) return _GlanceValue.empty;
    return _recentValue(
      card.id,
      card.displayName,
      DateTime.fromMillisecondsSinceEpoch(time),
    );
  }

  DateTime? _previewReadDate(String value) {
    final parts = RegExp(r'^(今天|昨天|(\d{1,2})月(\d{1,2})日) (\d{2}):(\d{2})$')
        .firstMatch(value);
    if (parts == null) return null;
    final date = switch (parts[1]) {
      '今天' => _today,
      '昨天' => _today.subtract(const Duration(days: 1)),
      _ => DateTime.utc(
        _today.year,
        int.parse(parts[2]!),
        int.parse(parts[3]!),
      ),
    };
    return date.add(
      Duration(hours: int.parse(parts[4]!), minutes: int.parse(parts[5]!)),
    );
  }

  _GlanceValue _recentValue(String id, String name, DateTime date) =>
      _GlanceValue('${date.month}/${date.day}', detail: name, cardId: id);

  _GlanceValue _knowledgeValue() {
    final app = _live?.app;
    if (app != null) {
      final knowledge = app.knowledgeBase;
      if (knowledge == null) {
        return app.references.error == null
            ? _GlanceValue.loading
            : _GlanceValue.error;
      }
      if (knowledge.loadIssues.containsKey('TU') ||
          knowledge.loadIssues.containsKey('CU')) {
        return _GlanceValue.error;
      }
      return _countValue(knowledge.coverageDatasets.length, '个地区条目');
    }
    final systems = widget.controller.data.knowledge['systems'];
    if (systems is! Map) return _GlanceValue.empty;
    final count = systems.values
        .whereType<Map>()
        .map((system) => system['regions'])
        .whereType<List>()
        .fold<int>(0, (sum, regions) => sum + regions.length);
    return _countValue(count, '个地区条目');
  }

  _GlanceValue _countValue(int count, String unit) => count == 0
      ? _GlanceValue.empty
      : _GlanceValue('$count', expanded: '$count $unit');

  _GlanceValue _rideValue(List<GalleryRecord> trips) {
    final today = _today;
    if (!identical(_countedTrips, trips) || _countedDay != today) {
      _countedTrips = trips;
      _countedDay = today;
      _todayTrips = trips.where((record) {
        return switch (record['kind']) {
          'event' || 'recharge' => false,
          _ => galleryRecordedDate(record) == today,
        };
      }).length;
    }
    return _countValue(_todayTrips, '笔');
  }

  _GlanceValue _spendingValue(
    GalleryGlanceType type,
    List<GalleryRecord> trips,
  ) {
    final card = widget.controller.current;
    final history = _live?.currentHistory;
    final summary = history == null
        ? _directSpendingSummary(card.currency, trips)
        : _spending.summary(
            history,
            trips,
            const GallerySpendingSelection.all(),
          );
    final today = _today;
    final rangeInput = history != null && summary.currency == null
        ? (summary, today)
        : null;
    if (_rangeInput != rangeInput) {
      _rangeInput = rangeInput;
      _rangeTotals.clear();
    }
    if (rangeInput != null) {
      // An archive without a single supported currency may have only
      // recharges, or its unsupported debits may fall outside this period.
      // Filter once per period, including during the rail expansion animation.
      return _rangeTotals.putIfAbsent(type, () {
        final start = type == GalleryGlanceType.todaySpending
            ? today
            : DateTime.utc(today.year, today.month);
        final range = summary.inRange(
          GallerySpendingSelection.between(start, today),
        );
        if (!range.hasDebits) return _GlanceValue.empty;
        return range.currency == null
            ? _GlanceValue.unknown
            : _GlanceValue(range.format(range.total));
      });
    }
    if (summary.currency == null) {
      return trips.isEmpty ? _GlanceValue.empty : _GlanceValue.unknown;
    }
    final total = type == GalleryGlanceType.todaySpending
        ? summary.daily[today]
        : summary.daily.entries
              .where(
                (entry) =>
                    entry.key.year == today.year &&
                    entry.key.month == today.month &&
                    !entry.key.isAfter(today),
              )
              .fold<int>(0, (sum, entry) => sum + entry.value);
    return total == null || total == 0
        ? _GlanceValue.empty
        : _GlanceValue(summary.format(total));
  }

  GallerySpendingSummary _directSpendingSummary(
    GalleryCurrency? currency,
    List<GalleryRecord> trips,
  ) {
    final input = (currency, trips);
    if (_directSpendingInput != input) {
      _directSpendingInput = input;
      _directSpending = GallerySpendingSummary(currency, trips);
    }
    return _directSpending!;
  }

  _GlanceValue _value(
    GalleryGlanceType type,
    AsyncSnapshot<List<SavedCard>> wallet,
  ) {
    final prefs = widget.preferences;
    if (prefs.glance.hideAmounts && type.isAmount) return _GlanceValue.hidden;
    if (prefs.glanceLoading) return _GlanceValue.loading;
    switch (type) {
      case GalleryGlanceType.cardCount:
      case GalleryGlanceType.recentCard:
        return _walletValue(type, wallet);
      case GalleryGlanceType.knowledge:
        return _knowledgeValue();
      case GalleryGlanceType.todayTrips:
      case GalleryGlanceType.todaySpending:
      case GalleryGlanceType.monthSpending:
        final controller = widget.controller;
        if (controller.readState == GalleryReadState.reading) {
          return _GlanceValue.loading;
        }
        if (_live?.error != null ||
            controller.readState == GalleryReadState.failed) {
          return _GlanceValue.error;
        }
        if (!_hasTripResult) return _GlanceValue.empty;
        final trips = _live?.trips ?? controller.trips;
        return type.isAmount ? _spendingValue(type, trips) : _rideValue(trips);
    }
  }

  bool get _hasTripResult => _live?.hasTripResult ?? widget.controller.hasRead;

  void _activate(GalleryGlanceType type, _GlanceValue value) {
    if (widget.progress < 1) {
      _pending = type;
      widget.onExpand();
      return;
    }
    final controller = widget.controller;
    switch (type) {
      case GalleryGlanceType.cardCount:
        controller.navigate(GalleryPage.cards);
      case GalleryGlanceType.recentCard:
        if (value.cardId case final id?) {
          controller.openCardId(id);
        } else {
          controller.navigate(GalleryPage.cards);
        }
      case GalleryGlanceType.knowledge:
        controller.navigate(GalleryPage.knowledge);
      case GalleryGlanceType.todayTrips:
        controller.navigate(GalleryPage.trips);
      case GalleryGlanceType.todaySpending:
      case GalleryGlanceType.monthSpending:
        if (!_hasTripResult) {
          controller.navigate(GalleryPage.trips);
          return;
        }
        controller.openCard(controller.current);
        controller.update(() => controller.detailTab = 1, '打开消费统计');
    }
  }

  Future<void> _customize() async {
    if (_editing) return;
    _editing = true;
    try {
      await showGalleryDialog<void>(
        context: context,
        useRootNavigator: true,
        builder: (context) => _GlanceEditor(preferences: widget.preferences),
      );
    } finally {
      _editing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.preferences;
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final progress = widget.progress.clamp(0.0, 1.0);
    return Align(
      alignment: Alignment.bottomCenter,
      child: SingleChildScrollView(
        primary: false,
        clipBehavior: Clip.hardEdge,
        child: StreamBuilder<List<SavedCard>>(
          // Drop the previous index and errors as soon as it is disconnected.
          key: ObjectKey(_wallet),
          stream: _wallet,
          builder: (context, wallet) => Column(
            key: const ValueKey('gallery-sidebar-glance'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Divider(height: 12, color: tokens.line),
              for (final type in prefs.glance.types)
                Builder(
                  key: _itemKeys[type],
                  builder: (context) {
                    final value = _value(type, wallet);
                    return _GlanceItem(
                      type: type,
                      value: value,
                      progress: progress,
                      highlighted: _highlight == type,
                      onTap: widget.enabled
                          ? () => _activate(type, value)
                          : null,
                    );
                  },
                ),
              Align(
                alignment: Alignment.lerp(
                  Alignment.center,
                  Alignment.centerRight,
                  progress,
                )!,
                child: IconButton(
                  key: const ValueKey('gallery-sidebar-glance-customize'),
                  tooltip: '自定义侧栏速览',
                  color: tokens.muted,
                  onPressed: widget.enabled && !prefs.glanceLoading
                      ? _customize
                      : null,
                  icon: const Icon(Icons.tune_rounded, size: 19),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlanceItem extends StatelessWidget {
  const _GlanceItem({
    required this.type,
    required this.value,
    required this.progress,
    required this.highlighted,
    required this.onTap,
  });

  final GalleryGlanceType type;
  final _GlanceValue value;
  final double progress;
  final bool highlighted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final label = type.isAmount || type == GalleryGlanceType.todayTrips
        ? '${type.label} · 当前卡片'
        : [type.label, ?value.detail].join(' · ');
    final description = value == _GlanceValue.hidden ? '金额已隐藏' : value.expanded;
    final valueColor = value == _GlanceValue.error
        ? tokens.danger
        : highlighted
        ? tokens.onTone
        : tokens.text;
    final secondary = highlighted ? tokens.onTone : tokens.muted;
    final scaler = MediaQuery.textScalerOf(context);
    final valueHeight = scaler.scale(13) * 1.35 + 2;
    final labelHeight = scaler.scale(12) * 1.4;
    final compactHeight = math.max(48.0, 26 + valueHeight);
    final expandedHeight = math.max(50.0, 10 + valueHeight + labelHeight);
    final height = lerpDouble(compactHeight, expandedHeight, progress)!;
    const radius = BorderRadius.all(Radius.circular(14));

    return Semantics(
      button: true,
      enabled: onTap != null,
      label: '$label，$description',
      hint: progress < 1 ? '展开侧栏' : null,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('gallery-glance-${type.name}'),
          excludeFromSemantics: true,
          onTap: onTap,
          borderRadius: radius,
          child: SizedBox(
            height: height,
            child: AnimatedContainer(
              duration: GalleryMotion.duration(
                context,
                GalleryMotion.highlight,
              ),
              decoration: BoxDecoration(
                color: highlighted ? tokens.tone : Colors.transparent,
                borderRadius: radius,
              ),
              child: ExcludeSemantics(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth;
                    final iconLeft = lerpDouble(
                      (width - 20) / 2,
                      10,
                      progress,
                    )!;
                    final valueLeft = lerpDouble(4, 40, progress)!;
                    final right = lerpDouble(4, 8, progress)!;
                    final valueTop = lerpDouble(
                      25,
                      (expandedHeight - valueHeight - labelHeight) / 2,
                      progress,
                    )!;
                    return Stack(
                      children: [
                        Positioned(
                          left: iconLeft,
                          top: lerpDouble(4, (height - 20) / 2, progress),
                          child: Icon(type.icon, size: 20, color: secondary),
                        ),
                        Positioned(
                          left: valueLeft,
                          right: right,
                          top: valueTop,
                          height: valueHeight,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.lerp(
                              Alignment.center,
                              Alignment.centerLeft,
                              progress,
                            )!,
                            child: Text(
                              progress < .5 ? value.compact : value.expanded,
                              style: GalleryTypography.label.copyWith(
                                color: valueColor,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: valueLeft,
                          right: right,
                          top: valueTop + valueHeight,
                          child: Opacity(
                            opacity: const Interval(.45, 1).transform(progress),
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GalleryTypography.caption.copyWith(
                                color: secondary,
                              ),
                            ),
                          ),
                        ),
                      ],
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
}

class _GlanceEditor extends StatefulWidget {
  const _GlanceEditor({required this.preferences});

  final GalleryPreferences preferences;

  @override
  State<_GlanceEditor> createState() => _GlanceEditorState();
}

class _GlanceEditorState extends State<_GlanceEditor> {
  late final _types = widget.preferences.glance.types.toList();
  late bool _hideAmounts = widget.preferences.glance.hideAmounts;
  bool _saving = false;

  void _move(int from, int to) => setState(() {
    _types.insert(to, _types.removeAt(from));
  });

  void _restore() => setState(() {
    const defaults = GalleryGlanceConfig.defaults();
    _types
      ..clear()
      ..addAll(defaults.types);
    _hideAmounts = defaults.hideAmounts;
  });

  Future<void> _save() async {
    final route = ModalRoute.of(context);
    final feedback = GalleryFeedbackHost.messengerOf(context);
    setState(() => _saving = true);
    final preferences = widget.preferences;
    final choice = GalleryGlanceConfig(
      types: _types,
      hideAmounts: _hideAmounts,
    );
    await preferences.setGlance(choice);
    if (!mounted || route == null || !route.isActive) {
      _reportClosedSave(preferences, choice, feedback);
      return;
    }
    if (route.isCurrent && preferences.glanceError == null) {
      Navigator.pop(context);
    } else {
      setState(() => _saving = false);
    }
  }

  static void _reportClosedSave(
    GalleryPreferences preferences,
    GalleryGlanceConfig choice,
    GalleryFeedbackMessenger feedback,
  ) {
    final error = preferences.glanceError;
    if (error == null || !identical(preferences.glance, choice)) return;
    feedback(
      error,
      type: GalleryFeedbackType.error,
      actionLabel: '重试保存',
      onAction: () async {
        if (preferences.glanceError == null ||
            !identical(preferences.glance, choice)) {
          return;
        }
        await preferences.setGlance(choice);
        _reportClosedSave(preferences, choice, feedback);
      },
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const ValueKey('gallery-sidebar-glance-editor'),
    scrollable: true,
    title: const Text('自定义侧栏速览'),
    content: SizedBox(
      width: 400,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('已选 ${_types.length} / ${GalleryGlanceConfig.limit}'),
          for (final (index, type) in _types.indexed)
            Row(
              key: ValueKey(type),
              children: [
                Icon(type.icon, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text(type.label)),
                IconButton(
                  tooltip: '上移${type.label}',
                  onPressed: _saving || index == 0
                      ? null
                      : () => _move(index, index - 1),
                  icon: const Icon(Icons.keyboard_arrow_up),
                ),
                IconButton(
                  tooltip: '下移${type.label}',
                  onPressed: _saving || index == _types.length - 1
                      ? null
                      : () => _move(index, index + 1),
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
                IconButton(
                  tooltip: '移除${type.label}',
                  onPressed: _saving
                      ? null
                      : () => setState(() => _types.remove(type)),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ],
            ),
          if (_types.length < GalleryGlanceConfig.limit)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final type in GalleryGlanceType.values)
                  if (!_types.contains(type))
                    ActionChip(
                      avatar: const Icon(Icons.add, size: 16),
                      label: Text(type.label),
                      onPressed: _saving
                          ? null
                          : () => setState(() => _types.add(type)),
                    ),
              ],
            ),
          const Divider(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('隐藏金额'),
            value: _hideAmounts,
            onChanged: _saving
                ? null
                : (value) => setState(() => _hideAmounts = value),
          ),
          if (widget.preferences.glanceError case final error?)
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : _restore,
        child: const Text('恢复默认'),
      ),
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _saving ? null : _save, child: const Text('保存')),
    ],
  );
}
