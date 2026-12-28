part of 'gallery_app.dart';

extension _GalleryDetail on _GalleryViewState {
  Widget _detail() {
    final live = _GalleryLiveScope.of(context);
    final target = c.cards
        .where((card) => card.id == _entry.cardId)
        .firstOrNull;
    final archived = live != null && live._detailId == _entry.cardId;
    final archiveUnavailable =
        archived &&
        (live._detailLoading ||
            live._detailIssue != null ||
            !live._detail.containsKey(_entry.cardId));
    // Only the visible wallet row can supply the interim card. Missing ids,
    // errors and direct navigation never borrow the previous card's face.
    final preview = archived && live._detailLoading && target != null
        ? live._detailPreview
        : null;
    if (live != null &&
        preview == null &&
        (target == null || archiveUnavailable)) {
      return _list([
        _header('卡片详情', back: true),
        if (archived && live._detailLoading)
          const _ArchiveLoadFeedback(
            key: ValueKey('pending-wallet-detail'),
            child: Center(
              child: CircularProgressIndicator(semanticsLabel: '正在加载卡片档案'),
            ),
          )
        else if (archived && live._detailIssue != null)
          _empty('卡片档案加载失败', '请返回后重新打开卡片详情。', icon: Icons.error_outline)
        else
          _empty('未找到这张卡片', '请返回后重新选择卡片。'),
      ]);
    }
    final loading = preview != null;
    final canChooseTab = loading && live?._detailInputReady == true;
    final card = preview ?? target ?? _selectedCard;
    if (!loading && card.id == _entry.cardId) {
      final route = ModalRoute.settingsOf(context);
      if (route is _GalleryRoutePage) route.cardOrigin?.confirm(card);
    }
    final ledger = loading ? const <GalleryRecord>[] : c.ledger(card);
    final tuReaderArchiveId = live?.tuReaderArchiveIdFor(card.id);
    final List<_GroupedTripRow> tripRows;
    if (c.detailTab != 0) {
      tripRows = const [];
    } else if (ledger is _IndexedLedger && ledger.dayStarts != null) {
      tripRows = _IndexedTripRows(
        ledger,
        ledger.dayStarts!,
        live?._today ?? DateTime.now(),
      );
    } else {
      tripRows = _tripGroupRows(ledger);
    }
    final periods = !loading && c.detailTab == 1
        ? _spendingPeriods(live?._today ?? GalleryController.clock)
        : null;
    final body = switch (c.detailTab) {
      _ when canChooseTab => <Widget>[
        _ArchiveLoadFeedback(
          key: const ValueKey('pending-wallet-verification'),
          child: _detailLoadingStatus(textOnly: true),
        ),
      ],
      _ when loading => const <Widget>[],
      1 => _spendingChildren(card),
      2 => [_cardInformation(card)],
      _ => <Widget>[
        if (ledger.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
            child: Column(
              children: [
                Icon(Icons.credit_card_outlined, size: 40, color: t.onTone),
                _gap(16),
                _text(
                  _emptyLedgerLabel(live?.historyFor(card.id)),
                  role: GalleryTypography.card,
                  weight: FontWeight.w600,
                  align: TextAlign.center,
                ),
              ],
            ),
          ),
        if (card.saved && tuReaderArchiveId != null)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => unawaited(_rematchTuReader(tuReaderArchiveId)),
              child: const Text('用当前数据库重新匹配'),
            ),
          ),
      ],
    };
    const navHeight = 56.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(1.0, constraints.maxWidth - 32);
        final balance = _balancePresentation(card);
        final layout = _DetailCardLayout(context, card, balance, width);
        final tabsHeight = math.max(
          54.0,
          MediaQuery.textScalerOf(context).scale(18) + 26,
        );
        final baseHeaderHeight = navHeight + tabsHeight + 24;
        const periodHeaderHeight = _spendingPeriodHeight + 4;
        final pinPeriods =
            periods != null &&
            constraints.maxHeight >= baseHeaderHeight + periodHeaderHeight + 72;
        final compactHeaderHeight =
            baseHeaderHeight + (pinPeriods ? periodHeaderHeight : 0);
        final section = [if (periods != null && !pinPeriods) periods, ...body];
        final face = OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: layout.expandedHeight,
          maxHeight: layout.expandedHeight,
          child: RepaintBoundary(
            child: _GalleryDetailFace(
              card: card,
              balance: balance,
              layout: layout,
            ),
          ),
        );
        final tabs = SizedBox(
          key: canChooseTab ? const ValueKey('pending-wallet-detail') : null,
          height: tabsHeight,
          child: loading && !canChooseTab
              ? _ArchiveLoadFeedback(
                  key: const ValueKey('pending-wallet-detail'),
                  child: _detailLoadingStatus(),
                )
              : _tabs(
                  ['最近交易', '消费统计', '卡片信息'],
                  c.detailTab,
                  (index) => c.update(() => c.detailTab = index),
                  id: 'detail-tabs',
                ),
        );
        final pinnedPeriods = pinPeriods ? periods : null;
        return CustomScrollView(
          key: loading
              ? ValueKey('opening-detail-${card.id}')
              : PageStorageKey('gallery-${c.generation}-detail-${card.id}'),
          physics: loading ? const NeverScrollableScrollPhysics() : null,
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: _GalleryCollapsingHeaderDelegate(
                expandedHeight: compactHeaderHeight + layout.expandedHeight,
                compactHeight: compactHeaderHeight,
                builder: (progress) => ColoredBox(
                  key: const ValueKey('detail-pinned-header'),
                  color: t.bg,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        _detailNav(progress, card, navHeight, loading: loading),
                        SizedBox(
                          key: ValueKey('detail-card-face-${card.id}'),
                          height: _detailLerp(
                            layout.expandedHeight,
                            0,
                            progress,
                          ),
                          child: ClipRect(
                            child: Opacity(
                              opacity: (1 - progress).clamp(0.0, 1.0),
                              child: face,
                            ),
                          ),
                        ),
                        _gap(12),
                        tabs,
                        _gap(12),
                        if (pinnedPeriods != null) ...[_gap(4), pinnedPeriods],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                30 + MediaQuery.paddingOf(context).bottom,
              ),
              sliver: SliverList.builder(
                itemCount: section.length + tripRows.length,
                itemBuilder: (_, index) => index < section.length
                    ? section[index]
                    : _tripGroupItem(tripRows[index - section.length]),
              ),
            ),
            SliverLayoutBuilder(
              builder: (context, constraints) => SliverToBoxAdapter(
                child: SizedBox(
                  height: math.max(
                    0.0,
                    constraints.viewportMainAxisExtent +
                        layout.expandedHeight -
                        constraints.precedingScrollExtent,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  String _emptyLedgerLabel(ArchiveHistoryResult? history) {
    if (history != null) {
      if (history.hasUnobservedMacauPassHistory) return '未能确认澳门通交易记录';
      final suica = projectSuicaArchive(history);
      if (suica.isHistoryUnobserved) return '尚未读取到 Suica 历史记录';
      if (suica.issues.isNotEmpty) return 'Suica 历史记录无法解析';
    }
    return '暂无交易记录';
  }

  Widget _detailLoadingStatus({bool textOnly = false}) {
    const label = '正在加载卡片档案';
    return Center(
      child: textOnly || _reduceMotion
          ? Semantics(
              liveRegion: true,
              child: _text(
                label,
                role: GalleryTypography.label,
                color: t.muted,
              ),
            )
          : LinearProgressIndicator(
              minHeight: 3,
              color: t.action,
              backgroundColor: t.tone,
              borderRadius: BorderRadius.circular(2),
              semanticsLabel: label,
            ),
    );
  }

  /// Top navigation whose title crossfades from the page name to the card
  /// identity (name · tail) as the face collapses (spec 2.2 §13, user mock).
  Widget _detailNav(
    double progress,
    GalleryCard card,
    double height, {
    required bool loading,
  }) {
    final titleHeight = MediaQuery.textScalerOf(context).scale(32);
    return Container(
      height: height,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: t.line.withValues(alpha: progress)),
        ),
      ),
      child: Row(
        children: [
          _icon(Icons.arrow_back_rounded, '返回', c.back),
          const SizedBox(width: 8),
          Expanded(
            child: SizedBox(
              height: titleHeight,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Opacity(
                    opacity: (1 - progress * 1.6).clamp(0.0, 1.0),
                    child: Semantics(
                      header: true,
                      child: _text('卡片详情', role: GalleryTypography.page),
                    ),
                  ),
                  Opacity(
                    opacity: ((progress - .25) / .75).clamp(0.0, 1.0),
                    child: Semantics(
                      header: true,
                      child: _text(
                        '${card.name} · ${card.tail}',
                        role: GalleryTypography.card.copyWith(
                          fontSize: 18,
                          height: 26 / 18,
                        ),
                        lines: 1,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!loading)
            _actionGroup('page', [
              _menuAnchor(
                'detail-card-${card.id}',
                _icon(
                  Icons.more_horiz_rounded,
                  '${card.name} 管理',
                  () => _openDropdown(
                    GalleryOverlay.cardMenu,
                    'detail-card-${card.id}',
                    card: card,
                  ),
                  outlined: false,
                  grouped: true,
                ),
              ),
              _icon(
                Icons.download_outlined,
                '导出本卡记录',
                () {
                  final live = _GalleryLiveScope.of(context);
                  if (live == null) {
                    c.export();
                    return;
                  }
                  final saved = live.savedCardFor(card.id);
                  if (saved != null) {
                    unawaited(
                      exportArchiveJson(
                        context,
                        live.app,
                        card: saved,
                        navigationRevision: widget.navigationRevision,
                        onNotice: (message, failed) => _toast(
                          message,
                          type: failed
                              ? GalleryFeedbackType.error
                              : GalleryFeedbackType.success,
                        ),
                      ),
                    );
                  }
                },
                outlined: false,
                grouped: true,
                color: t.text,
              ),
            ]),
        ],
      ),
    );
  }

  Widget _cardInformation(GalleryCard card) {
    final live = _GalleryLiveScope.of(context);
    final archive = card.saved ? live?.suicaArchiveFor(card.id) : null;
    final number = archive?.suicaManualNumber;
    final extensions =
        live?.historyFor(card.id)?.cardExtensions ?? const <String, dynamic>{};
    final imported = tuReaderStoredCards(extensions);
    final matchedApps = {
      for (final app in tuReaderMatchedApplications(extensions))
        (app['sourceCardId'], app['appId']): app,
    };
    final issue = live?.archiveIssue != null
        ? '无法确认档案身份，暂不能编辑卡面编号。'
        : archive?.suicaManualNumberEditIssue;
    return _panel(
      Column(
        children: [
          if (card.applicationNumbers.length < 2)
            _kv('完整卡号', card.applicationNumbers.values.firstOrNull ?? card.pan)
          else
            for (final entry in card.applicationNumbers.entries)
              _kv('${entry.key} 卡号', entry.value),
          if (live != null && archive != null) ...[
            _kv('卡面编号（手工填写）', number?.formatted ?? '未填写'),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: issue != null
                    ? _text(
                        issue,
                        role: GalleryTypography.caption,
                        color: t.muted,
                      )
                    : Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (number != null)
                            IconButton(
                              tooltip: '复制卡面编号',
                              icon: const Icon(Icons.copy_outlined, size: 19),
                              onPressed: () => _copyText(number.value, '卡面编号'),
                            ),
                          _button(
                            number == null ? '填写卡面编号' : '修改卡面编号',
                            () => showGalleryDialog<void>(
                              context: context,
                              barrierDismissible: false,
                              builder: (_) => _GallerySuicaManualNumberDialog(
                                number: number,
                                onSave: (value) => live.setSuicaManualNumber(
                                  archive.saved,
                                  value,
                                ),
                              ),
                            ),
                            icon: Icons.edit_outlined,
                          ),
                        ],
                      ),
              ),
            ),
          ],
          for (final row in <(String, String)>[
            ('发卡地', card.city),
            ('卡种', card.type),
            ('有效期', card.validityLabel),
            ('当前余额', c.balanceFor(card)),
            ('最近读取', card.when),
            ('协议', card.type),
          ])
            _kv(row.$1, row.$2),
          for (final snapshot in imported) ...[
            _kv(
              '行旅录卡名',
              tuReaderText((snapshot['card'] as Map?)?['name']) ?? '未知',
            ),
            _kv(
              '行旅录卡型',
              ((snapshot['card'] as Map?)?['card_type'] as String?) ?? '未知',
            ),
            if (snapshot['apps'] case final List apps)
              for (final app in apps.whereType<Map<String, dynamic>>()) ...[
                const Divider(),
                _kv('应用 AID', tuReaderText(app['selected_aid']) ?? '未知'),
                _kv('行旅录应用卡号', tuReaderText(app['app_card_number']) ?? '未知'),
                _kv(
                  '行旅录钱包余额',
                  app['balance_fen'] is int ? '${app['balance_fen']} 分' : '未知',
                ),
                _kv('应用读取时间', _tuReaderAppReadTime(app['read_at'])),
                if (app['select_resp'] == null) _kv('应用来源', '行旅录导入推断'),
                if (matchedApps[(
                      (snapshot['card'] as Map?)?['card_id'],
                      app['app_id'],
                    )]
                    case final matched?)
                  ..._tuReaderMatchedAppFields(matched),
              ],
          ],
        ],
      ),
    );
  }

  List<Widget> _tuReaderMatchedAppFields(Map<String, dynamic> app) => [
    for (final (label, key) in const [
      ('TA 应用', 'applicationName'),
      ('TA 协议', 'protocol'),
      ('TA 卡名', 'officialName'),
      ('TA 发卡机构', 'issuerName'),
      ('TA 发卡地', 'cityName'),
      ('发行机构代码', 'issuerCode'),
      ('发卡城市码', 'cityCode'),
      ('TA 卡号', 'cardNumber'),
      ('应用序列号', 'serial'),
      ('应用生效日', 'effectiveDate'),
      ('应用到期日', 'expiryDate'),
      ('应用版本', 'applicationVersion'),
      ('参考库版本', 'referenceVersion'),
    ])
      if (tuReaderText(app[key]) case final value?) _kv(label, value),
    if (tuReaderText(app['cardType']) case final cardType?)
      _kv('TA 卡种', cardTypeLabel(cardType)),
    if (app['interop'] case final bool enabled)
      _kv('互联互通', enabled ? '启用' : '未启用'),
    if (app['balanceFen'] case final int value) _kv('TA 解析余额响应', '$value 分'),
    if (app['identificationSource'] case final String source)
      _kv('TA 识别依据', tuReaderCardSourceLabel(source)),
  ];

  String _tuReaderAppReadTime(Object? epoch) {
    if (epoch is! int || epoch <= 0 || epoch > 8640000000000000) return '未读取';
    return DateTime.fromMillisecondsSinceEpoch(epoch)
        .toLocal()
        .toString()
        .substring(0, 19);
  }

  Future<void> _selectSpendingPeriod(
    GallerySpendingPeriod period,
    DateTime now,
  ) async {
    if (period != GallerySpendingPeriod.custom) {
      _updateDetail(() {
        _spendingSelection = GallerySpendingSelection.forPeriod(period, now);
        _followCurrentSpendingPeriod = period != GallerySpendingPeriod.all;
      });
      return;
    }
    final first = _spendingSelection.start ?? galleryCalendarDay(now);
    final last = _spendingSelection.end ?? first;
    final selected = await showGalleryDialog<DateTimeRange>(
      context: context,
      useSurfaceTransition: true,
      builder: (_) => _GalleryRangePickerDialog(
        initialStart: first,
        initialEnd: last,
        today: now,
      ),
    );
    if (!mounted || selected == null) return;
    _updateDetail(() {
      _spendingSelection = GallerySpendingSelection.between(
        selected.start,
        selected.end,
      );
      _followCurrentSpendingPeriod = false;
    });
  }

  void _shiftSpendingPeriod(int direction) {
    final today =
        _GalleryLiveScope.of(context)?._today ??
        galleryCalendarDay(GalleryController.clock);
    _updateDetail(() {
      _spendingSelection = _spendingSelection.shift(direction);
      _followCurrentSpendingPeriod =
          _spendingSelection.period != GallerySpendingPeriod.custom &&
          _spendingSelection.contains(today);
    });
  }

  String _spendingDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  Widget _spendingPeriodButton(
    GallerySpendingPeriod period,
    String label,
    DateTime now,
  ) {
    final selected =
        _spendingSelection.period == period &&
        (period == GallerySpendingPeriod.all ||
            period == GallerySpendingPeriod.custom ||
            _followCurrentSpendingPeriod);
    return Semantics(
      button: true,
      selected: selected,
      child: Container(
        key: ValueKey('spending-period-${period.name}'),
        decoration: BoxDecoration(
          color: selected ? t.tone : t.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? t.tone : t.line),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              if (!selected) _selectionClick();
              _selectSpendingPeriod(period, now);
            },
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    label,
                    style: GalleryTypography.label.copyWith(
                      fontWeight: FontWeight.w500,
                      color: selected ? t.onTone : t.muted,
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

  List<Widget> _spendingChildren(GalleryCard card) {
    final live = _GalleryLiveScope.of(context);
    if (live?.indexedSpendingFor(card.id) case final summary?) {
      return _spendingWidgets(summary.inRange(_spendingSelection));
    }
    final history = live?.historyFor(card.id);
    return _spendingWidgets(
      history == null
          ? GallerySpendingSummary(
              card.currency,
              c.ledger(card),
              selection: _spendingSelection,
            )
          : _archiveSpending.summary(
              history,
              c.ledger(card),
              _spendingSelection,
            ),
    );
  }

  Widget _spendingPeriods(DateTime now) => SizedBox(
    key: const ValueKey('spending-periods'),
    height: _spendingPeriodHeight,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, (period, label)) in [
          (GallerySpendingPeriod.all, '全部'),
          (GallerySpendingPeriod.week, '本周'),
          (GallerySpendingPeriod.month, '本月'),
          (GallerySpendingPeriod.year, '本年'),
          (GallerySpendingPeriod.custom, '自定义'),
        ].indexed) ...[
          if (index > 0) const SizedBox(width: 8),
          Expanded(child: _spendingPeriodButton(period, label, now)),
        ],
      ],
    ),
  );

  List<Widget> _spendingWidgets(GallerySpendingSummary summary) {
    final range = _spendingSelection.start == null
        ? '全部已保留记录'
        : '${_spendingDate(_spendingSelection.start!)} ～ ${_spendingDate(_spendingSelection.end!)}';
    return <Widget>[
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            IconButton(
              tooltip: '上一时段',
              onPressed: _spendingSelection.start == null
                  ? null
                  : () => _shiftSpendingPeriod(-1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Expanded(
              child: _text(
                range,
                role: GalleryTypography.label,
                align: TextAlign.center,
              ),
            ),
            IconButton(
              tooltip: '下一时段',
              onPressed: _spendingSelection.start == null
                  ? null
                  : () => _shiftSpendingPeriod(1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
      ),
      if (summary.amountOutOfRange)
        _panel(
          _empty(
            '消费总额超出显示范围',
            '请缩小统计时段，或在最近交易中查看明细。',
            icon: Icons.receipt_long_outlined,
          ),
        )
      else if (summary.hasMixedCurrencies)
        _panel(
          _empty(
            '币种或金额单位不同，无法合计',
            '请选择只包含一种币种和金额单位的时段，或在最近交易中查看明细。',
            icon: Icons.currency_exchange_outlined,
          ),
        )
      else if (summary.currency == null && summary.hasDebits)
        _panel(
          _empty(
            '此币种或金额单位暂不支持合计',
            '所选时段有扣款，请在最近交易中查看明细。',
            icon: Icons.currency_exchange_outlined,
          ),
        )
      else
        ..._spendingFigures(summary),
    ];
  }

  List<Widget> _spendingFigures(GallerySpendingSummary summary) {
    return <Widget>[
      _panel(
        Row(
          key: const ValueKey('spending-overview'),
          children: [
            for (final (index, metric) in [
              ('总消费', summary.format(summary.total)),
              ('乘车次数', '${summary.rideCount} 次'),
              (
                '日均消费',
                summary.dailyAverage == null
                    ? '暂不可用'
                    : summary.format(summary.dailyAverage!),
              ),
            ].indexed) ...[
              if (index > 0)
                SizedBox(
                  height: 40,
                  child: VerticalDivider(width: 16, color: t.line),
                ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _text(
                      metric.$1,
                      role: GalleryTypography.caption,
                      color: t.muted,
                      align: TextAlign.center,
                    ),
                    _gap(8),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _text(metric.$2, role: GalleryTypography.stat),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      ),
      _sectionTitle(
        '消费趋势',
        trailing: switch (summary.bucketUnit) {
          GallerySpendingBucketUnit.day => '按日',
          GallerySpendingBucketUnit.month => '按月',
          GallerySpendingBucketUnit.year => '按年',
        },
      ),
      if (summary.undatedCount > 0) ...[
        _text(
          _spendingSelection.period == GallerySpendingPeriod.all
              ? '${summary.undatedCount} 笔消费未记录完整日期，已计入总额和分类，未纳入趋势及日均。'
              : '${summary.undatedCount} 笔同币种消费未记录完整日期，未纳入所选日期。可在最近交易中查看。',
          role: GalleryTypography.caption,
          color: t.muted,
        ),
        _gap(12),
      ],
      _panel(_spendingChart(summary)),
      _sectionTitle('分类开销'),
      _panel(_spendingCategories(summary)),
    ];
  }

  Widget _spendingChart(GallerySpendingSummary summary) {
    final buckets = summary.buckets;
    if (buckets.isEmpty) {
      return _empty(
        '暂无可绘制的日期记录',
        '完整日期的消费将显示在这里',
        icon: Icons.bar_chart_rounded,
      );
    }
    final palette = t.cardChart;
    final rawMax = buckets.map((entry) => entry.amount).reduce(math.max);
    final axis = _niceAxisScale(rawMax);
    final intervals = axis.max ~/ axis.step;
    final ticks = [for (var i = 0; i <= intervals; i++) i * axis.step];
    final tickLabels = [for (final v in ticks) summary.format(v)];
    final axisWidth =
        tickLabels
            .map((label) => _measureTextWidth(label, GalleryTypography.caption))
            .reduce(math.max) +
        12;
    const barHeight = 120.0;
    final scaler = MediaQuery.textScalerOf(context);
    final labelHeight = scaler.scale(18);
    final topOffset = labelHeight + 8;
    final totalHeight = topOffset + barHeight + 8 + labelHeight;
    final columnWidth = math.max(
      52.0,
      buckets
          .map(
            (entry) =>
                math.max(
                  _measureTextWidth(
                    summary.format(entry.amount),
                    GalleryTypography.caption,
                  ),
                  _measureTextWidth(entry.label, GalleryTypography.caption),
                ) +
                16,
          )
          .reduce(math.max),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final gutter = math.min(axisWidth, constraints.maxWidth * .5);
        final chartWidth = math.max(
          constraints.maxWidth - gutter,
          columnWidth * buckets.length,
        );
        return SizedBox(
          height: totalHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: gutter,
                height: totalHeight,
                child: Stack(
                  children: [
                    for (final (index, value) in ticks.indexed)
                      Positioned(
                        right: 6,
                        width: math.max(8, gutter - 10),
                        top:
                            topOffset +
                            barHeight * (1 - value / axis.max) -
                            labelHeight / 2,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: _text(
                            tickLabels[index],
                            role: GalleryTypography.caption,
                            color: palette.axis,
                            lines: 1,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: const PageStorageKey('gallery-spending-chart'),
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: chartWidth,
                    height: totalHeight,
                    child: Stack(
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          top: topOffset,
                          height: barHeight,
                          child: CustomPaint(
                            painter: _SpendingGridPainter(
                              ticks.length - 1,
                              palette.grid,
                              palette.axis,
                            ),
                          ),
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            for (final (index, bucket) in buckets.indexed)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                  ),
                                  child: Semantics(
                                    label:
                                        '${bucket.label}，${summary.format(bucket.amount)}',
                                    excludeSemantics: true,
                                    child: Column(
                                      children: [
                                        _text(
                                          summary.format(bucket.amount),
                                          role: GalleryTypography.caption,
                                          color: palette.label,
                                          lines: 1,
                                        ),
                                        _gap(8),
                                        Container(
                                          height: barHeight,
                                          alignment: Alignment.bottomCenter,
                                          child: TweenAnimationBuilder<double>(
                                            key: ValueKey(
                                              'spending-bar-$index',
                                            ),
                                            tween: Tween(
                                              begin: 0,
                                              end: bucket.amount / axis.max,
                                            ),
                                            duration: _reduceMotion
                                                ? Duration.zero
                                                : _GalleryMotion.expand,
                                            curve: _GalleryMotion.standard,
                                            builder: (_, value, _) => Container(
                                              height: math.max(
                                                2,
                                                value * barHeight,
                                              ),
                                              decoration: BoxDecoration(
                                                color: palette.sequence(
                                                  bucket.amount / axis.max,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                            ),
                                          ),
                                        ),
                                        _gap(8),
                                        _text(
                                          bucket.label,
                                          role: GalleryTypography.caption,
                                          color: palette.axis,
                                          lines: 1,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _spendingCategories(GallerySpendingSummary summary) {
    final palette = t.cardChart;
    final categories = [
      (TripModeFilter.rail, GalleryChartCategory.railTransit),
      (TripModeFilter.bus, GalleryChartCategory.publicTransit),
      (TripModeFilter.other, GalleryChartCategory.other),
    ];
    final names = [for (final (mode, _) in categories) tripModeLabels[mode]!];
    final colors = [
      for (final (_, category) in categories) palette.category(category),
    ];
    final fractions = [
      for (final name in names)
        summary.total == 0
            ? 0.0
            : (summary.categories[name] ?? 0) / summary.total,
    ];
    final ring = SizedBox(
      width: 144,
      height: 144,
      child: TweenAnimationBuilder<List<double>>(
        tween: _SpendingFractionsTween(
          begin: List.filled(categories.length, 0),
          end: fractions,
        ),
        duration: _reduceMotion ? Duration.zero : _GalleryMotion.expand,
        curve: _GalleryMotion.standard,
        builder: (_, values, child) => CustomPaint(
          painter: _SpendingRingPainter(
            values,
            colors,
            palette.track,
            palette.surface,
          ),
          child: child,
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _text(
                  '总开销',
                  role: GalleryTypography.caption,
                  color: palette.label,
                ),
                _gap(4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _text(
                    summary.format(summary.total),
                    role: GalleryTypography.section,
                    color: palette.label,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final legend = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary.categories.isEmpty)
          _text('暂无支出数据', role: GalleryTypography.caption, color: palette.label)
        else
          for (final (index, name) in names.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Icon(Icons.circle, size: 9, color: colors[index]),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _text(
                          name,
                          role: GalleryTypography.label,
                          color: palette.label,
                        ),
                        _text(
                          '${summary.format(summary.categories[name] ?? 0)} · ${(fractions[index] * 100).toStringAsFixed(1)}%',
                          role: GalleryTypography.caption,
                          color: palette.label,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) =>
          constraints.maxWidth < 300 || _extraTextScale >= .5
          ? Column(children: [ring, _gap(12), legend])
          : Row(
              children: [
                ring,
                const SizedBox(width: 16),
                Expanded(child: legend),
              ],
            ),
    );
  }
}

/// Keep the selected face and back button responsive during verification.
/// Delay only the feedback, never the ledger or a failure message.
class _ArchiveLoadFeedback extends StatefulWidget {
  const _ArchiveLoadFeedback({required this.child, required super.key});

  final Widget child;

  @override
  State<_ArchiveLoadFeedback> createState() => _ArchiveLoadFeedbackState();
}

class _ArchiveLoadFeedbackState extends State<_ArchiveLoadFeedback> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(GalleryMotion.fast, () => setState(() => _timer = null));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_timer != null) return const SizedBox.shrink();
    // Never animate progress inside a moving card or annual ticket. Results
    // can replace this widget on any frame, including during the transition.
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null) return widget.child;
    return AnimatedBuilder(
      animation: animation,
      child: widget.child,
      builder: (_, child) =>
          animation.isCompleted ? child! : const SizedBox.shrink(),
    );
  }
}

const _spendingPeriodHeight = 42.0;

double _detailLerp(double first, double last, double progress) =>
    first + (last - first) * progress;

/// Round the trend scale to a 1/2/5 unit so the axis quantum stays readable and
/// changes with the selected range's amounts. Values are currency minor units.
({int max, int step}) _niceAxisScale(int rawMax) {
  if (rawMax <= 1) return (max: 1, step: 1);
  final rough = rawMax / 4;
  final magnitude = math
      .pow(10, (math.log(rough) / math.ln10).floor())
      .toDouble();
  final residual = rough / magnitude;
  final nice = residual <= 1
      ? 1.0
      : residual <= 2
      ? 2.0
      : residual <= 5
      ? 5.0
      : 10.0;
  final step = math.max(1, (nice * magnitude).round());
  // Rounding up and advancing beyond the last tick can both overflow even
  // when the imported debit fits. Use the exact peak if the next tick cannot.
  final intervals = (rawMax - 1) ~/ step + 1;
  if (intervals > 0x7fffffffffffffff ~/ step) {
    return (max: rawMax, step: rawMax);
  }
  return (max: intervals * step, step: step);
}

Size _measureDetailText(
  BuildContext context,
  String value,
  TextStyle style,
  double width,
) {
  final painter = TextPainter(
    text: TextSpan(text: value, style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: math.max(1.0, width));
  final size = painter.size;
  painter.dispose();
  return size;
}

class _DetailCardLayout {
  _DetailCardLayout(
    BuildContext context,
    GalleryCard card,
    GalleryBalancePresentation balance,
    double width,
  ) {
    final brands = _faceBrands(card);
    final titleStyle = GalleryTypography.card.copyWith(
      fontSize: 24,
      height: 30 / 24,
    );
    final amountStyle = GalleryTypography.amount.copyWith(
      fontSize: 23,
      height: 28 / 23,
    );
    final unitStyle = GalleryTypography.caption.copyWith(
      fontSize: 16,
      height: 22 / 16,
    );
    final cardNumberStyle = GalleryTypography.field.copyWith(
      fontFamily: 'monospace',
      fontSize: 14,
      height: 20 / 14,
      fontWeight: FontWeight.w500,
    );
    final titleHeight = _measureDetailText(
      context,
      card.name,
      titleStyle,
      math.max(1.0, width - 40),
    ).height;
    final brandWidth = brands.isEmpty ? 0.0 : (brands.length > 1 ? 64.0 : 68.0);
    final logoHeight = brands.length > 1 ? 42.0 : 44.0;
    final brandHeight = brands.isEmpty
        ? 0.0
        : brands.length * logoHeight + (brands.length - 1) * 2;
    final lowerWidth = math.max(
      1.0,
      width - 40 - (brands.isEmpty ? 0 : brandWidth + 10),
    );
    lowerRightInset = 20 + (brands.isEmpty ? 0 : brandWidth + 10);
    final amountHeight = _measureDetailText(
      context,
      balance.known ? balance.number : balance.displayText,
      amountStyle,
      lowerWidth,
    ).height;
    final currencyLabel = _faceCurrencyLabel(balance.currencyLabel);
    final unitHeight = currencyLabel.isEmpty
        ? 0.0
        : _measureDetailText(
            context,
            currencyLabel,
            unitStyle,
            lowerWidth,
          ).height;
    final cardNumberHeight = _measureDetailText(
      context,
      _faceCardNumberText(card),
      cardNumberStyle,
      lowerWidth,
    ).height;
    final balanceHeight = math.max(amountHeight, unitHeight);
    final lowerContentHeight = balanceHeight + 4 + cardNumberHeight;
    expandedHeight = math.max(
      204.0,
      40 + titleHeight + 4 + math.max(lowerContentHeight, brandHeight),
    );
  }
  late final double expandedHeight;
  late final double lowerRightInset;
}

/// The expanded identity card. On scroll the parent shrinks and fades this
/// surface to nothing while the top navigation takes over the card identity
/// (spec 2.2 §13–14, user mock); there is no separate compact capsule.
class _GalleryDetailFace extends StatelessWidget {
  const _GalleryDetailFace({
    required this.card,
    required this.balance,
    required this.layout,
  });
  final GalleryCard card;
  final GalleryBalancePresentation balance;
  final _DetailCardLayout layout;

  @override
  Widget build(BuildContext context) => _withFaceInk(card, _content);

  Widget _content(_FaceInk? ink) {
    final face = GalleryCardFace.byId(card.face);
    final foreground = ink?.primary ?? face.foreground;
    final nameStyle = GalleryTypography.card.copyWith(
      fontSize: 24,
      height: 30 / 24,
      color: ink?.title ?? foreground,
    );
    final amountStyle = GalleryTypography.amount.copyWith(
      color: foreground,
      fontSize: 23,
      height: 28 / 23,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final unitStyle = GalleryTypography.caption.copyWith(
      color: ink?.secondary ?? foreground,
      fontSize: 16,
      height: 22 / 16,
    );
    final cardNumberStyle = GalleryTypography.field.copyWith(
      fontFamily: 'monospace',
      fontFeatures: const [FontFeature.tabularFigures()],
      fontSize: 14,
      height: 20 / 14,
      fontWeight: FontWeight.w500,
      color: ink?.secondary ?? foreground,
    );
    final currencyLabel = _faceCurrencyLabel(balance.currencyLabel);
    final cardNumber = _faceCardNumberText(card);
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
                    style: amountStyle,
                  ),
                ],
              )
            : Text(
                balance.displayText,
                key: ValueKey('face-unknown-${card.id}'),
                style: amountStyle,
              ),
      ),
    );
    return SizedBox(
      key: ValueKey('card-face-${card.id}'),
      width: double.infinity,
      height: layout.expandedHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [face.start, face.end],
            ),
            border: card.image == null
                ? Border.all(color: const Color(0x29ffffff))
                : null,
          ),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              if (card.image != null)
                Positioned.fill(
                  child: _FaceCropImage(card: card, ink: ink!),
                ),
              Positioned(
                left: 20,
                top: 20,
                right: 20,
                child: _faceRegion(
                  ink,
                  _FaceField.title,
                  Text(
                    card.name,
                    key: ValueKey('face-title-${card.id}'),
                    style: nameStyle,
                  ),
                ),
              ),
              Positioned(
                left: 20,
                right: layout.lowerRightInset,
                bottom: 20,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _faceRegion(ink, _FaceField.amount, amount),
                    const SizedBox(height: 4),
                    _faceRegion(
                      ink,
                      _FaceField.number,
                      Container(
                        key: ValueKey('face-card-number-${card.id}'),
                        child: Text(
                          cardNumber,
                          semanticsLabel: '卡号，$cardNumber',
                          textAlign: TextAlign.left,
                          style: cardNumberStyle,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_faceBrands(card).isNotEmpty)
                Positioned(
                  right: 20,
                  bottom: 20,
                  child: _FaceBrandMark(card: card, id: 'detail-face'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpendingFractionsTween extends Tween<List<double>> {
  _SpendingFractionsTween({required super.begin, required super.end});
  @override
  List<double> lerp(double t) => [
    for (var i = 0; i < end!.length; i++) _detailLerp(begin![i], end![i], t),
  ];
}

class _SpendingRingPainter extends CustomPainter {
  _SpendingRingPainter(this.values, this.colors, this.track, this.surface);
  final List<double> values;
  final List<Color> colors;
  final Color track, surface;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(7);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..color = track;
    canvas.drawOval(rect, paint);
    final hasSegments = values.where((value) => value > 0).length > 1;
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = values[i] * math.pi * 2;
      if (sweep > 0) {
        // Bound the separator by the slice size so very small slices remain visible.
        final inset = hasSegments ? math.min(.012, sweep / 4) : 0.0;
        if (inset > 0) {
          canvas.drawArc(rect, start, sweep, false, paint..color = surface);
        }
        canvas.drawArc(
          rect,
          start + inset,
          sweep - 2 * inset,
          false,
          paint..color = colors[i],
        );
      }
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_SpendingRingPainter old) =>
      !listEquals(values, old.values) ||
      !listEquals(colors, old.colors) ||
      track != old.track ||
      surface != old.surface;
}

class _SpendingGridPainter extends CustomPainter {
  _SpendingGridPainter(this.intervals, this.grid, this.axis);
  final int intervals;
  final Color grid, axis;
  @override
  void paint(Canvas canvas, Size size) {
    if (intervals <= 0) return;
    final paint = Paint()..strokeWidth = 1;
    for (var i = 0; i <= intervals; i++) {
      final y = size.height * (1 - i / intervals);
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        paint..color = i == 0 ? axis : grid,
      );
    }
  }

  @override
  bool shouldRepaint(_SpendingGridPainter old) =>
      intervals != old.intervals || grid != old.grid || axis != old.axis;
}

bool _sameCalendarDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _rangeDayKey(DateTime day) =>
    'range-day-${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

class _GallerySuicaManualNumberDialog extends StatefulWidget {
  const _GallerySuicaManualNumberDialog({
    required this.number,
    required this.onSave,
  });

  final SuicaManualNumber? number;
  final Future<void> Function(String?) onSave;

  @override
  State<_GallerySuicaManualNumberDialog> createState() =>
      _GallerySuicaManualNumberDialogState();
}

class _GallerySuicaManualNumberDialogState
    extends State<_GallerySuicaManualNumberDialog> {
  final _form = GlobalKey<FormState>();
  late String? _value = widget.number?.formatted;
  bool _saving = false;
  String? _saveError;

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.onSave(_value);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = '卡面编号保存失败，请重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(widget.number == null ? '填写卡面编号' : '修改卡面编号'),
      scrollable: true,
      content: Form(
        key: _form,
        child: TextFormField(
          initialValue: widget.number?.formatted,
          enabled: !_saving,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: '卡面编号',
            hintText: 'JE123 4567 8901 2345',
            helperText: '仅保存为本地备注，留空可清除。',
            helperMaxLines: 3,
            errorText: _saveError,
            errorMaxLines: 4,
          ),
          onChanged: (value) {
            _value = value;
            if (_saveError != null) setState(() => _saveError = null);
          },
          validator: (value) {
            try {
              normalizeSuicaManualNumber(value);
              return null;
            } on FormatException {
              return '请输入 2 位英文字母和 15 位数字，可带空格';
            }
          },
          onFieldSubmitted: (_) => _save(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving
              ? null
              : () {
                  if (!_saving) Navigator.of(context).pop();
                },
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    ),
  );
}

class _GalleryRangePickerDialog extends StatefulWidget {
  const _GalleryRangePickerDialog({
    required this.initialStart,
    required this.initialEnd,
    required this.today,
  });
  final DateTime initialStart, initialEnd, today;
  @override
  State<_GalleryRangePickerDialog> createState() =>
      _GalleryRangePickerDialogState();
}

class _GalleryRangePickerDialogState extends State<_GalleryRangePickerDialog> {
  late DateTime? _start = widget.initialStart;
  late DateTime? _end = widget.initialEnd;
  late DateTime _month = DateTime(
    widget.initialStart.year,
    widget.initialStart.month,
  );

  void _pick(DateTime day) {
    setState(() {
      if (_start == null || _end != null) {
        _start = day;
        _end = null;
      } else if (day.isBefore(_start!)) {
        _start = day;
      } else {
        _end = day;
      }
    });
  }

  Widget _dayCell(DateTime day, GalleryTokens t) {
    final endpoint =
        (_start != null && _sameCalendarDay(day, _start!)) ||
        (_end != null && _sameCalendarDay(day, _end!));
    final inRange =
        _start != null &&
        _end != null &&
        !day.isBefore(_start!) &&
        !day.isAfter(_end!);
    final isToday = _sameCalendarDay(day, widget.today);
    return Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        key: ValueKey(_rangeDayKey(day)),
        borderRadius: BorderRadius.circular(10),
        onTap: () => _pick(day),
        child: Container(
          decoration: BoxDecoration(
            color: endpoint
                ? t.tone
                : inRange
                ? t.tone.withValues(alpha: .25)
                : null,
            borderRadius: BorderRadius.circular(10),
            border: isToday && !endpoint ? Border.all(color: t.line) : null,
          ),
          alignment: Alignment.center,
          child: Text(
            '${day.day}',
            style: GalleryTypography.label.copyWith(
              color: endpoint ? t.onTone : t.text,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<GalleryTokens>()!;
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leading = DateTime(_month.year, _month.month, 1).weekday - 1;
    return GalleryPanelDialog(
      key: const ValueKey('spending-range-dialog'),
      backgroundColor: t.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: t.line),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择消费日期',
                      style: GalleryTypography.section.copyWith(color: t.text),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('range-prev-month'),
                    tooltip: '上一月',
                    onPressed: () => setState(
                      () => _month = DateTime(_month.year, _month.month - 1),
                    ),
                    icon: Icon(Icons.chevron_left_rounded, color: t.text),
                  ),
                  Text(
                    '${_month.year}年${_month.month}月',
                    key: const ValueKey('range-month-label'),
                    style: GalleryTypography.label.copyWith(color: t.text),
                  ),
                  IconButton(
                    key: const ValueKey('range-next-month'),
                    tooltip: '下一月',
                    onPressed: () => setState(
                      () => _month = DateTime(_month.year, _month.month + 1),
                    ),
                    icon: Icon(Icons.chevron_right_rounded, color: t.text),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final weekday in ['一', '二', '三', '四', '五', '六', '日'])
                    Expanded(
                      child: Center(
                        child: Text(
                          weekday,
                          style: GalleryTypography.caption.copyWith(
                            color: t.muted,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 7,
                children: [
                  for (var i = 0; i < leading; i++) const SizedBox.shrink(),
                  for (var day = 1; day <= daysInMonth; day++)
                    _dayCell(DateTime(_month.year, _month.month, day), t),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: const ValueKey('range-cancel'),
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      '取消',
                      style: GalleryTypography.button.copyWith(color: t.muted),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('range-confirm'),
                    onPressed: _start == null
                        ? null
                        : () => Navigator.of(context).pop(
                            DateTimeRange(start: _start!, end: _end ?? _start!),
                          ),
                    child: Text(
                      '确定',
                      style: GalleryTypography.button.copyWith(color: t.text),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
