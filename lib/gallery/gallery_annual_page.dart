part of 'gallery_app.dart';

extension _GalleryAnnualPage on _GalleryViewState {
  Widget _annualPage() {
    final live = _GalleryLiveScope.of(context);
    final report = live?.annualReport;
    final today = live?.annualToday ?? DateTime.now();
    final selected = c.annualYear;
    final filter = _entry.annualFilter;
    final year =
        filter?.year ??
        (selected != null && report?.years.contains(selected) == true
            ? selected
            : report?.defaultYear(today.year) ?? today.year);
    final summary = report?.forYear(year);
    final ranked = _viewPage == GalleryPage.annualRanks;
    final records = live?.annualRecords ?? const <String, GalleryRecord>{};
    final cards = live?.annualCards ?? const <String, GalleryCard>{};
    if (filter != null && summary != null) {
      return _annualTripList(summary, filter, records, cards);
    }
    if (ranked && summary != null) {
      final stations = summary.stations.isNotEmpty;
      return _annualScroll(_header(stations ? '全部站点' : '全部线路', back: true), [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _text(
              '$year 年 · ${stations ? '${summary.stations.length} 个站点' : '${summary.lines.length} 条线路'}',
              role: GalleryTypography.label,
              color: t.muted,
            ),
          ),
        ),
        SliverList.builder(
          itemCount: stations ? summary.stations.length : summary.lines.length,
          itemBuilder: (_, index) {
            final item = (stations ? summary.stations : summary.lines)[index];
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _panel(
                _annualRankRow(
                  index: index,
                  label: item.place.label,
                  subtitle: [
                    if (item.place.subtitle case final subtitle?
                        when subtitle.trim().isNotEmpty)
                      subtitle,
                    '最近一次 ${_annualShortDate(item.latestDate)}',
                  ].join(' · '),
                  count: item.count,
                  onTap: () => _annualOpenList(
                    stations
                        ? AnnualTripFilterKind.station
                        : AnnualTripFilterKind.line,
                    item.place.label,
                    year,
                    item.place.id,
                  ),
                ),
                padding: EdgeInsets.zero,
              ),
            );
          },
        ),
      ]);
    }

    return _annualScroll(_annualHeading(year, report?.years ?? const []), [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (live?.annualLoading == true && report == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: CircularProgressIndicator(semanticsLabel: '正在整理年度足迹'),
                ),
              )
            else if (live?.annualFailed == true && report == null)
              _annualEmpty(
                '暂时无法读取卡包档案',
                '请重新加载年度足迹。',
                '重新加载',
                live!.retryAnnual,
              )
            else ...[
              if (report != null &&
                  (report.unreadableCardIds.isNotEmpty ||
                      live?.annualFailed == true)) ...[
                _annualNotice(
                  report.unreadableCardIds.isNotEmpty
                      ? '有 ${report.unreadableCardIds.length} 张卡的档案无法完整读取；只统计能核实的记录。'
                      : '暂时无法刷新卡包档案。',
                  live!.retryAnnual,
                ),
                _gap(),
              ],
              if ((live?.annualUnresolvedCardCount ?? 0) > 0) ...[
                _annualNotice(
                  '有 ${live!.annualUnresolvedCardCount} 张导入卡的归属无法确认，暂不计入，以免重复统计。',
                ),
                _gap(),
              ],
              if (summary == null || summary.tripCount == 0)
                if ((live?.annualSavedCardCount ?? 0) == 0)
                  _annualEmpty(
                    '还没有已保存的行程',
                    '读取交通卡后，把卡片保存到卡包，年度足迹就会在这里更新。',
                    '返回首页',
                    c.back,
                  )
                else if (report != null &&
                    report.unreadableCardIds.isNotEmpty &&
                    report.readableCardIds.isEmpty)
                  _annualEmpty('暂无可读取的行程', '请重新加载卡包档案后再试。')
                else
                  _annualEmpty('没有可统计的乘车记录', '卡包中没有能确认日期的乘车行程。')
              else ...[
                _annualTicket(summary, today),
                _annualSection(
                  '每月乘车',
                  action: '全部行程',
                  onTap: () =>
                      _annualOpenList(AnnualTripFilterKind.all, '全部行程', year),
                ),
                _annualTrend(summary),
                _annualRankSections(summary),
                if (summary.earliest case final earliest?) ...[
                  _annualSection('这一年的起点'),
                  _annualMilestone(
                    summary,
                    earliest.date,
                    earliest.tripId,
                    records,
                    cards,
                  ),
                ],
                if (summary.cities.length > 1) ...[
                  _annualSection('乘车城市'),
                  _panel(
                    Column(
                      children: [
                        for (final (index, item) in summary.cities.indexed) ...[
                          if (index > 0) Divider(height: 1, color: t.line),
                          _annualRankRow(
                            index: index,
                            label: item.place.label,
                            subtitle:
                                '${summary.stationCountsByCity[item.place.id] ?? 0} 个已识别站点',
                            count: item.count,
                            onTap: () => _annualOpenList(
                              AnnualTripFilterKind.city,
                              item.place.label,
                              year,
                              item.place.id,
                            ),
                          ),
                        ],
                      ],
                    ),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ],
            ],
          ],
        ),
      ),
    ]);
  }

  Widget _annualScroll(Widget header, List<Widget> slivers) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.max(0, _bodySize.height - 72),
        ),
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          child: header,
        ),
      ),
      Expanded(
        child: CustomScrollView(
          key: PageStorageKey('gallery-annual-${_entry.id}'),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                30 + MediaQuery.paddingOf(context).bottom,
              ),
              sliver: SliverMainAxisGroup(slivers: slivers),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _annualHeading(int year, List<int> years) {
    if (years.isEmpty) return _header('年度足迹', back: true);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 14),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final menu = PopupMenuButton<int>(
            key: const ValueKey('annual-year-selector'),
            tooltip: '选择年份，当前 $year 年',
            initialValue: year,
            onSelected: c.selectAnnualYear,
            position: PopupMenuPosition.under,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            color: t.raised,
            itemBuilder: (_) => [
              for (final item in years)
                CheckedPopupMenuItem<int>(
                  value: item,
                  checked: item == year,
                  child: _text('$item 年'),
                ),
            ],
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: t.surfaceContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _text(
                      '$year 年',
                      role: GalleryTypography.label,
                      color: t.action,
                    ),
                    Icon(Icons.expand_more_rounded, color: t.action, size: 18),
                  ],
                ),
              ),
            ),
          );
          final stacked =
              constraints.maxWidth <
              82 +
                  _measureTextWidth('年度足迹', GalleryTypography.page) +
                  _measureTextWidth('$year 年', GalleryTypography.label);
          final heading = Semantics(
            header: true,
            child: _text('年度足迹', role: GalleryTypography.page),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Row(
                children: [
                  _icon(Icons.arrow_back_rounded, '返回', c.back),
                  const SizedBox(width: 8),
                  Expanded(child: heading),
                  if (!stacked) ...[const SizedBox(width: 8), menu],
                ],
              ),
              if (stacked) ...[_gap(8), menu],
            ],
          );
        },
      ),
    );
  }

  Widget _annualEmpty(
    String title,
    String detail, [
    String? action,
    VoidCallback? onTap,
  ]) => _panel(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(Icons.calendar_today_outlined, size: 34, color: t.action),
        _gap(12),
        _text(title, role: GalleryTypography.section, align: TextAlign.center),
        _gap(6),
        _text(detail, color: t.muted, align: TextAlign.center),
        if (action != null) ...[
          _gap(12),
          Center(
            child: FilledButton(onPressed: onTap, child: Text(action)),
          ),
        ],
      ],
    ),
    padding: const EdgeInsets.all(24),
  );

  Widget _annualNotice(String text, [VoidCallback? retry]) => _panel(
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, color: t.onWarningContainer, size: 19),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _text(
                text,
                color: t.onWarningContainer,
                role: GalleryTypography.label,
              ),
              if (retry != null)
                TextButton(onPressed: retry, child: const Text('重新加载')),
            ],
          ),
        ),
      ],
    ),
    color: t.warningContainer,
    padding: EdgeInsets.fromLTRB(14, 12, 14, retry == null ? 12 : 4),
  );

  Widget _annualTicket(AnnualFootprintYear year, DateTime today) {
    final title = switch (year.cities.length) {
      0 => '${year.year} 年出行记录',
      1 => '在${year.cities.single.place.label}的出行记录',
      final count => '在 $count 座城市乘过车',
    };
    final period = year.year == today.year
        ? '截至 ${_annualShortDate(today)}'
        : '1 月至 12 月';
    final rail = (year.modeCounts[TripModeFilter.rail] ?? 0) > 0;
    final bus = (year.modeCounts[TripModeFilter.bus] ?? 0) > 0;
    return _panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: t.tone,
            child: Stack(
              children: [
                PositionedDirectional(
                  start: 0,
                  end: 0,
                  bottom: 0,
                  height: 92,
                  child: CustomPaint(
                    painter: _AnnualScenePainter(t, bus: bus && !rail),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 93),
                  child: _text(
                    title,
                    role: GalleryTypography.section,
                    color: t.onTone,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (value, label) in [
                  ('${year.tripCount}', '乘车趟数'),
                  ('${year.dayCount}', '出行天数'),
                  (
                    year.stations.isEmpty ? '—' : '${year.stations.length}',
                    '到访站点',
                  ),
                ])
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(
                        children: [
                          _text(
                            value,
                            role: GalleryTypography.stat,
                            align: TextAlign.center,
                          ),
                          _gap(2),
                          _text(
                            label,
                            role: GalleryTypography.caption,
                            color: t.muted,
                            align: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            height: 12,
            child: CustomPaint(painter: _AnnualTicketDivider(t)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 5, 16, 14),
            child: Row(
              children: [
                Icon(Icons.credit_card_outlined, size: 17, color: t.muted),
                const SizedBox(width: 7),
                Expanded(
                  child: _text(
                    '${year.cards.length} 张卡 · $period',
                    role: GalleryTypography.caption,
                    color: t.muted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      padding: EdgeInsets.zero,
      radius: 20,
    );
  }

  Widget _annualSection(
    String title, {
    String? action,
    VoidCallback? onTap,
  }) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: _text(title, role: GalleryTypography.section),
          ),
        ),
        if (action != null)
          TextButton(
            onPressed: onTap,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _text(action, role: GalleryTypography.label, color: t.action),
                Icon(Icons.chevron_right_rounded, size: 17, color: t.action),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _annualTrend(AnnualFootprintYear year) {
    final counts = year.monthCounts;
    final peak = counts.reduce(math.max);
    final peakMonths = [
      for (final (index, count) in counts.indexed)
        if (count == peak) index + 1,
    ];
    final modes = [
      for (final (mode, label, icon, category) in [
        (
          TripModeFilter.rail,
          '轨道交通',
          Icons.train_outlined,
          GalleryChartCategory.railTransit,
        ),
        (
          TripModeFilter.bus,
          '公共汽电车',
          Icons.directions_bus_outlined,
          GalleryChartCategory.publicTransit,
        ),
        (
          TripModeFilter.other,
          '其他交通',
          Icons.route_outlined,
          GalleryChartCategory.other,
        ),
      ])
        if ((year.modeCounts[mode] ?? 0) > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: t.cardChart.category(category)),
              const SizedBox(width: 6),
              _text(
                '$label ${year.modeCounts[mode]} 趟',
                role: GalleryTypography.caption,
              ),
            ],
          ),
    ];
    return _panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.trending_up_rounded, color: t.action, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: _text(
                  peakMonths.length == 1
                      ? '${peakMonths.single} 月乘车最多，共 $peak 趟'
                      : '${peakMonths.join('、')} 月并列最多，各 $peak 趟',
                  role: GalleryTypography.label,
                ),
              ),
            ],
          ),
          _gap(10),
          LayoutBuilder(
            builder: (_, constraints) {
              final minimum = math.max(
                24.0,
                math.max(
                      _measureTextWidth('12', GalleryTypography.caption),
                      _measureTextWidth('$peak', GalleryTypography.caption),
                    ) +
                    6,
              );
              // Narrow layouts keep dates legible and offer horizontal drag.
              final span = math.max(constraints.maxWidth, minimum * 12);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: span,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final (index, count) in counts.indexed)
                        Expanded(
                          child: _annualMonthBar(index + 1, count, peak, () {
                            _annualOpenList(
                              AnnualTripFilterKind.month,
                              '${index + 1} 月行程',
                              year.year,
                              '${index + 1}',
                            );
                          }),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
          if (modes.isNotEmpty) ...[
            _gap(10),
            Divider(height: 1, color: t.line),
            _gap(9),
            Wrap(spacing: 16, runSpacing: 8, children: modes),
          ],
        ],
      ),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
    );
  }

  Widget _annualMonthBar(int month, int count, int peak, VoidCallback onTap) {
    final label = '$month 月，$count 趟';
    final selected = count > 0 && count == peak;
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: InkWell(
          key: ValueKey('annual-month-$month'),
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SizedBox(
                height: MediaQuery.textScalerOf(context).scale(18),
                child: selected
                    ? _text(
                        '$count',
                        role: GalleryTypography.caption,
                        color: t.action,
                      )
                    : null,
              ),
              SizedBox(
                height: 66,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    width: 14,
                    height: peak == 0 ? 0 : 66 * count / peak,
                    decoration: BoxDecoration(
                      color: t.cardChart.sequence(peak == 0 ? 0 : count / peak),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(4),
                      ),
                    ),
                  ),
                ),
              ),
              Divider(height: 1, color: t.cardChart.grid),
              _gap(4),
              _text(
                '$month',
                role: GalleryTypography.caption,
                color: selected ? t.action : t.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _annualRankSections(AnnualFootprintYear year) {
    final stations = year.stations.isNotEmpty;
    final items = stations ? year.stations : year.lines;
    if (items.isEmpty) return const SizedBox.shrink();
    final limit = stations ? 3 : 4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _annualSection(
          stations ? '常去站点' : '常坐线路',
          action: stations
              ? '全部 ${items.length} 站'
              : items.length > limit
              ? '全部线路'
              : null,
          onTap: c.openAnnualRanks,
        ),
        _panel(
          Column(
            children: [
              for (final (index, item) in items.take(limit).indexed) ...[
                if (index > 0) Divider(height: 1, color: t.line),
                _annualRankRow(
                  index: index,
                  label: item.place.label,
                  subtitle: item.place.subtitle ?? '',
                  count: item.count,
                  onTap: () => _annualOpenList(
                    stations
                        ? AnnualTripFilterKind.station
                        : AnnualTripFilterKind.line,
                    item.place.label,
                    year.year,
                    item.place.id,
                  ),
                ),
              ],
            ],
          ),
          padding: EdgeInsets.zero,
        ),
      ],
    );
  }

  Widget _annualRankRow({
    required int index,
    required String label,
    required String subtitle,
    required int count,
    required VoidCallback onTap,
  }) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      child: Row(
        children: [
          Container(
            constraints: const BoxConstraints(minWidth: 29, minHeight: 29),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: index == 0 ? t.action : t.surfaceContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: _text(
              '${index + 1}',
              role: GalleryTypography.label,
              color: index == 0 ? t.onAction : t.text,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _text(label, role: GalleryTypography.card),
                if (subtitle.trim().isNotEmpty)
                  _text(
                    subtitle,
                    role: GalleryTypography.caption,
                    color: t.muted,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _text('$count 趟', role: GalleryTypography.label),
          Icon(Icons.chevron_right_rounded, size: 18, color: t.muted),
        ],
      ),
    ),
  );

  Widget _annualMilestone(
    AnnualFootprintYear year,
    DateTime date,
    String? id,
    Map<String, GalleryRecord> records,
    Map<String, GalleryCard> cards,
  ) {
    final trip = id == null ? null : records[id];
    final card = id == null
        ? null
        : year.trips
              .where((item) => item.id == id)
              .firstOrNull
              ?.cards
              .keys
              .map((key) => cards[key])
              .nonNulls
              .firstOrNull;
    return _panel(
      InkWell(
        onTap: () {
          if (trip != null) {
            c.showOverlay(GalleryOverlay.trip, trip: trip, card: card);
          } else {
            _annualOpenList(
              AnnualTripFilterKind.earliestDay,
              _annualShortDate(date),
              year.year,
              _annualDateKey(date),
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(Icons.place_outlined, color: t.action),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _text(
                      _annualShortDate(date),
                      role: GalleryTypography.caption,
                      color: t.muted,
                    ),
                    _text(
                      trip != null ? '最早记录的一趟' : '最早有记录的一天',
                      role: GalleryTypography.card,
                    ),
                    if (trip?['sub'] case final String label
                        when label.isNotEmpty)
                      _text(
                        label,
                        role: GalleryTypography.label,
                        color: t.muted,
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: t.muted),
            ],
          ),
        ),
      ),
      padding: EdgeInsets.zero,
    );
  }

  Widget _annualTripList(
    AnnualFootprintYear year,
    AnnualTripFilter filter,
    Map<String, GalleryRecord> records,
    Map<String, GalleryCard> cards,
  ) {
    Set<String> matching(List<AnnualFootprintRank> ranks) => ranks
        .where((rank) => rank.place.id == filter.key)
        .expand((rank) => rank.tripIds)
        .toSet();
    final month = int.tryParse(filter.key ?? '');
    final ids = switch (filter.kind) {
      AnnualTripFilterKind.all ||
      AnnualTripFilterKind.month ||
      AnnualTripFilterKind.earliestDay => null,
      AnnualTripFilterKind.station => matching(year.stations),
      AnnualTripFilterKind.line => matching(year.lines),
      AnnualTripFilterKind.city => matching(year.cities),
    };
    final trips = year.trips
        .where(
          (trip) =>
              (ids == null || ids.contains(trip.id)) &&
              (filter.kind != AnnualTripFilterKind.month ||
                  trip.clock.value.month == month) &&
              (filter.kind != AnnualTripFilterKind.earliestDay ||
                  _annualDateKey(trip.clock.value) == filter.key) &&
              records.containsKey(trip.id),
        )
        .toList();
    return _annualScroll(_header(filter.title, back: true), [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _text(
            '${year.year} 年 · ${trips.length} 趟',
            role: GalleryTypography.label,
            color: t.muted,
          ),
        ),
      ),
      if (trips.isEmpty)
        SliverToBoxAdapter(
          child: _panel(
            _text(
              filter.kind == AnnualTripFilterKind.month
                  ? '本月没有已保存的行程'
                  : '没有符合条件的行程',
              color: t.muted,
            ),
          ),
        )
      else
        SliverList.builder(
          itemCount: trips.length,
          itemBuilder: (_, index) {
            final trip = trips[index];
            final date = DateUtils.dateOnly(trip.clock.value);
            final showDay =
                index == 0 ||
                !DateUtils.isSameDay(date, trips[index - 1].clock.value);
            final record = records[trip.id]!;
            final card = trip.cards.keys
                .map((id) => cards[id])
                .nonNulls
                .firstOrNull;
            final labels = trip.cards.values
                .where((name) => name.trim().isNotEmpty)
                .toSet();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showDay)
                  Padding(
                    padding: EdgeInsets.only(
                      top: index == 0 ? 0 : 10,
                      bottom: 7,
                    ),
                    child: _text(
                      _annualShortDate(date),
                      role: GalleryTypography.section,
                    ),
                  ),
                _panel(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _trip(record, card: card, transitionId: trip.id),
                      if (labels.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 11),
                          child: _text(
                            labels.join('、'),
                            role: GalleryTypography.caption,
                            color: t.muted,
                          ),
                        ),
                    ],
                  ),
                  padding: EdgeInsets.zero,
                ),
                _gap(8),
              ],
            );
          },
        ),
    ]);
  }

  void _annualOpenList(
    AnnualTripFilterKind kind,
    String title,
    int year, [
    String? key,
  ]) => c.openAnnualList((kind: kind, title: title, year: year, key: key));
}

String _annualShortDate(DateTime value) => '${value.month} 月 ${value.day} 日';

String _annualDateKey(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

class _AnnualTicketDivider extends CustomPainter {
  const _AnnualTicketDivider(this.tokens);

  final GalleryTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final ink = Paint()..color = tokens.outline;
    for (double x = 9; x < size.width - 9; x += 8) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + 4, size.width - 9), y),
        ink,
      );
    }
    for (final x in [0.0, size.width]) {
      canvas.drawCircle(Offset(x, y), 5, Paint()..color = tokens.canvas);
      canvas.drawCircle(Offset(x, y), 5, ink..style = PaintingStyle.stroke);
    }
  }

  @override
  bool shouldRepaint(_AnnualTicketDivider oldDelegate) =>
      oldDelegate.tokens != tokens;
}

/// An original, decorative skyline and transit silhouette; all colors follow
/// Gallery tokens rather than the fixed palette used by the HTML mock-up.
class _AnnualScenePainter extends CustomPainter {
  const _AnnualScenePainter(this.tokens, {required this.bus});

  final GalleryTokens tokens;
  final bool bus;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final scale = math.min(size.width / 350, size.height / 92);
    canvas.translate((size.width - 350 * scale) / 2, size.height - 92 * scale);
    canvas.scale(scale);
    final paint = Paint();
    void paintColor(Color value) => paint.color = value;
    void block(double x, double y, double w, double h, [double radius = 0]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          Radius.circular(radius),
        ),
        paint,
      );
    }

    paintColor(Color.lerp(tokens.tone, tokens.action, .17)!);
    canvas.drawCircle(const Offset(279, 31), 27, paint);
    const skyline = [
      (4.0, 34.0, 18.0),
      (19.0, 30.0, 30.0),
      (43.0, 19.0, 21.0),
      (60.0, 31.0, 42.0),
      (86.0, 30.0, 33.0),
      (111.0, 34.0, 45.0),
      (140.0, 20.0, 32.0),
      (156.0, 27.0, 17.0),
      (178.0, 19.0, 31.0),
      (197.0, 36.0, 47.0),
      (228.0, 37.0, 29.0),
      (258.0, 24.0, 24.0),
      (282.0, 24.0, 47.0),
      (303.0, 29.0, 35.0),
      (326.0, 24.0, 23.0),
    ];
    for (final (index, (x, width, height)) in skyline.indexed) {
      paintColor(
        Color.lerp(tokens.tone, tokens.action, index.isEven ? .26 : .18)!,
      );
      block(x, 74 - height, width, height, 2);
    }
    paintColor(Color.lerp(tokens.tone, tokens.action, .48)!);
    block(-500, 74, 1350, 5);
    if (!bus) {
      block(-500, 84, 1350, 3);
      for (double x = 6; x < 350; x += 27) {
        block(x, 78, 4, 6, 1);
      }
    }
    final x = bus ? 158.0 : 93.0;
    final width = bus ? 108.0 : 195.0;
    paintColor(tokens.surface);
    block(x, 39, width, 34, bus ? 8 : 13);
    paintColor(tokens.action);
    block(x + 4, 63, width - 8, 3, 1.5);
    paintColor(tokens.onTone);
    for (double left = x + 12; left <= x + width - 24; left += 24) {
      block(left, 45, 17, 12, 3);
    }
    if (bus) {
      for (final left in [x + 22, x + width - 22]) {
        canvas.drawCircle(Offset(left, 73), 6, paint);
        paintColor(tokens.surfaceContainerHigh);
        canvas.drawCircle(Offset(left, 73), 2, paint);
        paintColor(tokens.onTone);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AnnualScenePainter oldDelegate) =>
      oldDelegate.tokens != tokens || oldDelegate.bus != bus;
}
