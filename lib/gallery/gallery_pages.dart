part of 'gallery_app.dart';

extension _GalleryPages on _GalleryViewState {
  Widget _home() => _list([
    _GalleryReadFlow(
      state: c.readState,
      hasRead: c.hasRead,
      builder: _homeContent,
    ),
  ]);

  Widget _homeContent(GalleryReadState state, bool hasRead) {
    final live = _GalleryLiveScope.of(context);
    live?._walletPreload.homeBuilt();
    late final card = c.current;
    final recovery = live?.app.recoveredCapture;
    late final disposition = recovery != null
        ? recovery.saveDisposition
        : live?.app.archive.saveDisposition;
    late final incompleteAic =
        card.amusementIc != null &&
        card.amusementIc!.formattedAccessCode == null;
    late final canSave =
        !incompleteAic &&
        (live == null ||
            (recovery?.canSave ?? (live.app.pendingCardSave != null)));
    // Closing a later wait can fail without replacing the completed capture.
    // Only that capture may be saved, never a retained summary after a new tap.
    late final canSavePrevious =
        recovery?.canSave ??
        (live != null &&
            live._liveResult &&
            live._hasCompletedCurrentRead &&
            canSave);
    late final saveBadge = switch (disposition) {
      CaptureSaveDisposition.skipped => '已跳过',
      CaptureSaveDisposition.discarded => '已放弃',
      _ when !card.saved => '未保存',
      CaptureSaveDisposition.autoSaved => '已自动保存',
      CaptureSaveDisposition.saved => '已保存',
      _ => '已保存',
    };
    final noNfc = live?.app.nfcHardwareUnavailable == true;
    final nfcMessage = noNfc ? '该手机不支持NFC识别' : live?.app.nfcUnavailableMessage;
    final readAction =
        nfcMessage != null ||
            live?.closing == true ||
            live?._deciding == true ||
            live?.app.qrAcquiring == true
        ? null
        : c.read;
    // The adapter can switch off while the next card is being prepared.
    // Keep its save action hidden until its face and balance are published.
    final reading = state == GalleryReadState.reading;
    final failed =
        state == GalleryReadState.failed ||
        (!reading &&
            nfcMessage != null &&
            hasRead &&
            live?.hasFreshCurrent == false);
    final showResult = hasRead && !reading && !failed;
    if (hasRead && !reading) _restorePageFace(card, GalleryPage.home);
    final applications =
        showResult &&
            live != null &&
            live.hasFreshCurrent &&
            live.currentCard.id == card.id
        ? live.currentApplications
        : const <ApplicationEvidence>[];
    final missingWallet =
        applications.any((app) => app.listedWalletRejected) &&
        applications.any((app) => app.appId == 'tuCash' && app.confirmed);
    final partial =
        (showResult && incompleteAic) ||
        missingWallet ||
        applications.any(
          (app) => app.confirmed && app.state == ApplicationProbeState.partial,
        );
    final recent = c.trips.where((r) => r['kind'] != 'event').firstOrNull;
    return _stretchColumn([
      SizedBox(
        height: showResult
            ? 0
            : _compactHeight
            ? 8
            : 32,
      ),
      SizedBox(
        key: const ValueKey('home-card-expansion'),
        child: !showResult
            ? _GalleryReadPrompt(
                reading: reading,
                preparing: c.readState == GalleryReadState.reading,
                ready:
                    !failed &&
                    !reading &&
                    nfcMessage == null &&
                    live?.promptStage == _ReadPromptStage.waiting,
                failed: failed && nfcMessage == null,
                compact: _compactHeight,
                nfcMessage: nfcMessage,
                noNfc: noNfc,
                felicaSupported: live == null
                    ? true
                    : live.app.felicaReaderSupported,
                failureMessage: live?.error,
                stage: live?.promptStage ?? _ReadPromptStage.reading,
                progress: live?.readProgress,
              )
            : _face(card),
      ),
      if (live?.app.unreadRecoveryNotice case final notice?) ...[
        _gap(12),
        Semantics(
          liveRegion: true,
          child: _text(
            notice,
            role: GalleryTypography.label,
            color: t.warn,
            align: TextAlign.center,
          ),
        ),
      ],
      if (showResult) ...[
        _gap(10),
        _CanvasLabel(
          Row(
            children: [
              Icon(
                partial
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline,
                size: 16,
                color: partial ? t.warn : t.ok,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: _caption(
                    live == null
                        ? '今天 09:41 读取成功'
                        : partial
                        ? '${card.when} 部分读取'
                        : '${card.when} 读取完成',
                    color: partial ? t.warn : t.onTone,
                  ),
                ),
              ),
              _chip(saveBadge),
            ],
          ),
        ),
      ],
      _gap(
        showResult
            ? 16
            : _compactHeight
            ? 12
            : 28,
      ),
      if (!reading)
        if (!hasRead || (failed && !canSavePrevious))
          Center(
            child: SizedBox(
              width: 240,
              child: _button(
                failed ? '重新读取' : '开始读取',
                readAction,
                primary: true,
                icon: Icons.contactless_outlined,
              ),
            ),
          )
        else if ((!canSave || live?._deciding == true) && !card.saved)
          _button(
            '再次读取',
            readAction,
            primary: true,
            icon: Icons.refresh_rounded,
          )
        else
          Row(
            children: [
              Expanded(
                child: _button(
                  card.saved
                      ? '再次读取'
                      : live == null || recovery != null
                      ? '保存卡片'
                      : '保存到卡包',
                  card.saved
                      ? readAction
                      : live == null
                      ? () => c.showOverlay(GalleryOverlay.save)
                      : () => _requestLiveSave(live),
                  primary: true,
                  icon: card.saved
                      ? Icons.refresh_rounded
                      : Icons.save_outlined,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _button(
                  card.saved ? '更换卡面' : (failed ? '重新读取' : '再次读取'),
                  card.saved
                      ? () => c.showOverlay(GalleryOverlay.face, card: card)
                      : readAction,
                  icon: card.saved
                      ? Icons.palette_outlined
                      : Icons.refresh_rounded,
                ),
              ),
            ],
          ),
      if (showResult && (nfcMessage != null || missingWallet)) ...[
        _gap(8),
        Semantics(
          liveRegion: true,
          child: _text(
            nfcMessage ?? '未能读取电子钱包，请保持贴卡并点「再次读取」。',
            role: GalleryTypography.label,
            color: t.warn,
          ),
        ),
      ],
      if (failed && hasRead) ...[
        _gap(20),
        _text('读取失败，保留上次结果', role: GalleryTypography.label, color: t.warn),
        _gap(12),
        _face(card),
      ],
      if (showResult && card.amusementIc != null) ...[
        _gap(12),
        if (card.amusementIc!.accessCode case final code?)
          _copyAccessCode(code)
        else
          _caption('未读到 Access Code，请保持贴卡后再次读取。', color: t.warn),
      ] else if (showResult) ...[
        _gap(16),
        if (recent != null)
          _panel(
            _stretchColumn([
              Row(
                children: [
                  Expanded(
                    child: _caption(
                      recent['kind'] == 'rail' || recent['kind'] == 'bus'
                          ? '最近一次行程'
                          : '最近一笔记录',
                    ),
                  ),
                  _caption(
                    live != null && galleryRecordedDate(recent) != null
                        ? live.tripDayLabel(galleryRecordedDate(recent)!)
                        : recent['date'] as String? ?? '今天',
                  ),
                ],
              ),
              _gap(8),
              _trip(recent, card: card, transitionId: 'recent'),
              if (_isBusinessTicket(recent)) _gap(12),
            ]),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
          )
        else if (c.hasCashPurchases)
          _empty(
            '已读到电子现金消费',
            '可在「行程」中查看消费时间与金额',
            icon: Icons.receipt_long_outlined,
          )
        else if (partial)
          _empty('本次未读到交易记录', '可在「专家」中查看本次读取详情', icon: Icons.route_outlined)
        else
          _empty('暂无行程记录', '这张卡片没有可展示的行程', icon: Icons.route_outlined),
        Padding(
          padding: const EdgeInsets.only(top: 20),
          child: _stretchColumn([
            const Divider(),
            TextButton(
              onPressed: () => c.navigate(GalleryPage.trips),
              style: TextButton.styleFrom(
                alignment: Alignment.centerLeft,
                padding: EdgeInsets.zero,
                foregroundColor: t.onTone,
              ),
              child: const _CanvasLabel(
                Text('查看全部行程  ›', style: GalleryTypography.caption),
              ),
            ),
          ]),
        ),
      ],
    ]);
  }

  (double, double) _summaryHeights(
    BuildContext context,
    BoxConstraints constraints, {
    required bool wallet,
  }) {
    final width = constraints.maxWidth - 32;
    double titleHeight(TextStyle style, double available) {
      final painter = TextPainter(
        text: TextSpan(
          text: wallet ? '我的卡片' : c.current.name,
          style: style.copyWith(fontWeight: FontWeight.w400),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(1, available));
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final scaler = MediaQuery.textScalerOf(context);
    final expandedHeight =
        32.0 +
        math.max(
          wallet ? 26.0 : 28.0,
          math.max(
            titleHeight(GalleryTypography.card, (width - 97) * .6),
            wallet
                ? math.max(
                    titleHeight(GalleryTypography.section, (width - 97) * .4),
                    scaler.scale(24) * 1.2,
                  )
                : scaler.scale(24) * 1.2,
          ),
        );
    final compactHeight =
        18.0 +
        math.max(
          titleHeight(GalleryTypography.caption, (width - 44) * .6),
          scaler.scale(18) * 1.2,
        );
    return (expandedHeight, compactHeight);
  }

  Widget _summaryHeader(
    double expandedHeight,
    double compactHeight,
    Widget Function(double) builder,
  ) => SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    sliver: SliverPersistentHeader(
      pinned: true,
      delegate: _GalleryCollapsingHeaderDelegate(
        expandedHeight: _reduceMotion
            ? compactHeight
            : math.max(expandedHeight, compactHeight),
        compactHeight: compactHeight,
        builder: builder,
      ),
    ),
  );

  Widget _trips() {
    final live = _GalleryLiveScope.of(context);
    final hasResult = live?.hasTripResult ?? c.hasRead;
    if (hasResult && c.current.amusementIc != null) {
      return _list([
        _empty(
          c.current.name,
          'Amusement IC 不提供交通行程',
          icon: Icons.sports_esports_outlined,
          action: _goHomeButton(),
        ),
      ]);
    }
    final trips = c.filteredTrips;
    final counters = hasResult ? live?.countersFor(c.current.id) : null;
    final rows = _tripGroupRows(trips);
    final empty = c.tripPageRecords.isEmpty;
    return LayoutBuilder(
      builder: (context, constraints) {
        final (expandedHeight, compactHeight) = _summaryHeights(
          context,
          constraints,
          wallet: false,
        );
        return CustomScrollView(
          key: PageStorageKey('gallery-${c.generation}-trips-${_entry.qrView}'),
          slivers: [
            if (hasResult)
              _summaryHeader(expandedHeight, compactHeight, _tripsSummary),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                6,
                16,
                rows.isEmpty ? _navLayout.listBottom : 0,
              ),
              sliver: SliverList.list(
                children: [
                  _gap(14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _filterButton(c.source, GalleryOverlay.source),
                      _filterButton(c.mode, GalleryOverlay.mode),
                    ],
                  ),
                  if (counters != null)
                    for (final field in counters.entries) ...[
                      _gap(10),
                      _caption('${field.key} · ${field.value}'),
                    ],
                  if (live != null &&
                      hasResult &&
                      c.current.applications.contains('suica')) ...[
                    _gap(12),
                    _caption('Suica 履历仅含日期时不会补造进出站时刻。'),
                  ],
                  if (trips.isEmpty && live?._tripRecordsPending == true)
                    _ArchiveLoadFeedback(
                      key: const ValueKey('pending-trip-records'),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Semantics(
                          liveRegion: true,
                          child: _mutedLabel('正在整理行程', align: TextAlign.center),
                        ),
                      ),
                    )
                  else if (!c.hasRead)
                    _empty(
                      '尚未读取卡片',
                      '请先在首页读取一张交通卡',
                      icon: Icons.route_outlined,
                      action: _goHomeButton(),
                    )
                  else if (trips.isEmpty)
                    _empty(
                      !hasResult
                          ? '暂无本次读取结果'
                          : empty
                          ? '暂无行程记录'
                          : '当前筛选下没有记录',
                      !hasResult
                          ? '请在首页重新读取卡片'
                          : empty
                          ? '卡内记录可能不完整'
                          : '试试其他来源或交通方式',
                      icon: Icons.route_outlined,
                    ),
                ],
              ),
            ),
            if (rows.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, _navLayout.listBottom),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) => _tripGroupItem(rows[index]),
                ),
              ),
          ],
        );
      },
    );
  }

  List<_GroupedTripRow> _tripGroupRows(Iterable<GalleryRecord> trips) => [
    for (final (dayIndex, day) in _tripsByDate(trips).entries.indexed)
      for (final (index, trip) in day.value.indexed)
        (
          heading: index == 0 ? day.key : null,
          trip: trip,
          previous: index == 0 ? null : day.value[index - 1],
          next: index + 1 == day.value.length ? null : day.value[index + 1],
          transitionId: '$dayIndex-$index',
        ),
  ];

  Widget _tripGroupItem(
    _GroupedTripRow row, {
    GalleryCard? card,
    Widget? footer,
  }) {
    // The date heading and the rounded panel have different boundaries.
    // A standalone ticket ends the previous panel and starts a new one.
    final business = _isBusinessTicket(row.trip);
    final previous = row.previous;
    final next = row.next;
    final first = business || previous == null || _isBusinessTicket(previous);
    final last = business || next == null || _isBusinessTicket(next);
    final ticket = _trip(row.trip, card: card, transitionId: row.transitionId);
    return _stretchColumn([
      if (row.heading case final heading?)
        _tripDateHeading(heading)
      else if (first)
        _gap(12),
      if (business) ...[
        ticket,
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: footer,
          ),
      ] else
        _tripGroupPanel(
          footer == null ? ticket : _stretchColumn([ticket, footer]),
          first: first,
          last: last,
        ),
    ]);
  }

  Widget _tripGroupPanel(
    Widget content, {
    required bool first,
    required bool last,
  }) {
    const padding = EdgeInsets.symmetric(horizontal: 14);
    if (first && last) {
      return _panel(content, padding: padding, radius: 24);
    }
    const radius = Radius.circular(24);
    // The background extends past adjoining rows so only the ends of the
    // panel paint a rounded edge and an end shadow.
    return ClipRect(
      clipper: _TripGroupClip(first: first, last: last),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            top: first ? 0 : -_TripGroupClip.outset,
            bottom: last ? 0 : -_TripGroupClip.outset,
            child: _panel(
              const SizedBox.expand(),
              padding: EdgeInsets.zero,
              radius: 24,
            ),
          ),
          Material(
            type: MaterialType.transparency,
            borderRadius: BorderRadius.vertical(
              top: first ? radius : Radius.zero,
              bottom: last ? radius : Radius.zero,
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: padding,
              child: _stretchColumn([
                if (!first) Divider(height: 1, color: t.line),
                content,
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Map<String, List<GalleryRecord>> _tripsByDate(Iterable<GalleryRecord> trips) {
    final parsed = <String, DateTime?>{};
    DateTime? dayOf(GalleryRecord trip) {
      final iso = trip['isoDate'];
      return iso is String
          ? parsed.putIfAbsent(iso, () => galleryRecordedDate(trip))
          : null;
    }

    final live = _GalleryLiveScope.of(context);
    final labelsByDay = <DateTime, String>{};
    final daysByLabel = <String, Set<DateTime>>{};
    for (final trip in trips) {
      final day = dayOf(trip);
      if (day == null) continue;
      labelsByDay.putIfAbsent(day, () {
        final label =
            live?.tripDayLabel(day) ??
            trip['date'] as String? ??
            _dateLabel(day);
        daysByLabel.putIfAbsent(label, () => {}).add(day);
        return label;
      });
    }
    final grouped = <String, List<GalleryRecord>>{};
    for (final trip in trips) {
      final day = dayOf(trip);
      final label = labelsByDay[day] ?? trip['date'] as String? ?? '日期未记录';
      // Keep undated legacy rows under their recorded label if the year is ambiguous.
      final title = day != null && daysByLabel[label]!.length > 1
          ? '${day.year}年${day.month}月${day.day}日'
          : label;
      grouped.putIfAbsent(title, () => []).add(trip);
    }
    return grouped;
  }

  Widget _tripDateHeading(String label) => Padding(
    key: ValueKey('trip-date-$label'),
    padding: const EdgeInsets.fromLTRB(2, 18, 2, 10),
    child: Semantics(
      header: true,
      child: Align(
        alignment: Alignment.centerLeft,
        child: _CanvasLabel(_text(label, role: GalleryJourneyTypography.date)),
      ),
    ),
  );

  /// One pinned surface contracts with scrolling, without overlapping copies.
  Widget _tripsSummary(double progress) =>
      _summaryContent(progress, wallet: false);

  Widget _summaryContent(double progress, {required bool wallet, int? count}) {
    final width = wallet ? 26.0 : 40.0;
    final size = wallet ? 26.0 : 28.0;
    return Container(
      key: wallet
          ? const ValueKey('wallet-summary')
          : const ValueKey('trips-summary'),
      padding: EdgeInsets.symmetric(
        horizontal: 16 + 2 * progress,
        vertical: 16 - 7 * progress,
      ),
      decoration: BoxDecoration(
        color: t.tone,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        children: [
          SizedBox(
            width: width * (1 - progress),
            child: Opacity(
              opacity: 1 - progress,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: width,
                  height: size,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Icon(
                      wallet
                          ? Icons.wallet_outlined
                          : Icons.credit_card_rounded,
                      size: size,
                      color: t.onTone,
                    ),
                  ),
                ),
              ),
            ),
          ),

          if (wallet) ...[
            SizedBox(width: 12 * (1 - progress)),
            Expanded(
              child: _text(
                '我的卡片',
                role: TextStyle.lerp(
                  GalleryTypography.card,
                  GalleryTypography.caption,
                  progress,
                )!,
                color: t.onTone,
              ),
            ),
            if (count != null)
              _text(
                '$count 张',
                role: TextStyle.lerp(
                  GalleryTypography.section,
                  GalleryTypography.caption,
                  progress,
                )!,
                color: t.onTone,
              ),
          ] else ...[
            Expanded(
              flex: 3,
              child: _text(
                c.current.name,
                role: TextStyle.lerp(
                  GalleryTypography.card,
                  GalleryTypography.caption,
                  progress,
                )!,
                weight: FontWeight.w400,
                color: t.onTone,
              ),
            ),
            SizedBox(width: 12 - 8 * progress),
            SizedBox(
              height: 24,
              width: 1 - progress,
              child: VerticalDivider(
                width: 1,
                color: t.onTone.withValues(alpha: .2 * (1 - progress)),
              ),
            ),
            SizedBox(width: 12 - 8 * progress),
            Expanded(
              flex: 2,
              child: Semantics(
                label: '当前余额',
                child: _amount(c.current, size: 24 - 6 * progress),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _filterButton(String label, GalleryOverlay overlay) => _menuAnchor(
    'filter-${overlay.name}',
    Semantics(
      button: true,
      expanded: c.overlay == overlay,
      child: Tooltip(
        message: overlay == GalleryOverlay.source ? '选择记录来源' : '选择交通方式',
        child: TextButton(
          key: ValueKey('filter-${overlay.name}'),
          onPressed: () => _openDropdown(overlay, 'filter-${overlay.name}'),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            backgroundColor: label.startsWith('全部') ? t.surface : t.tone,
            foregroundColor: label.startsWith('全部') ? t.muted : t.onTone,
            shape: StadiumBorder(side: BorderSide(color: t.line)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(label, style: GalleryTypography.caption)),
              const SizedBox(width: 7),
              const Icon(Icons.expand_more_rounded, size: 16),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _trip(
    GalleryRecord trip, {
    GalleryCard? card,
    bool summaryOnly = false,
    String? transitionId,
  }) {
    final rail = trip['kind'] == 'rail';
    final business = _isBusinessTicket(trip);
    final clockInk = business ? _BusinessInk.gold : null;
    final stationInk = business ? _BusinessInk.station : null;
    final bus = trip['kind'] == 'bus';
    final facility = trip['facility'] as TuTransitFacility?;
    final event = trip['kind'] == 'event';
    final oneWay = trip['oneWay'] == true;
    final amount = galleryDisplayAmount(trip['amount'] as String? ?? '—');
    final entryOnly = trip['entryOnly'] == true;
    final adjustment = trip['fareAdjustment'] == true;
    final pairedAdjustment = adjustment && !oneWay;
    final adjustmentAmount = pairedAdjustment
        ? galleryDisplayAmount(trip['fareAdjustmentAmount'] as String? ?? '—')
        : null;
    final summary = entryOnly ? (rail ? '进站记录' : '上车记录') : amount;
    final dateRange = trip['dateRange'] as String?;
    final days = dateRange == null ? '' : '，$dateRange';
    final boarding = trip['entryTime'] as String? ?? '未记录';
    final sub = (trip['sub'] as String? ?? '未记录 → 未记录').split(' → ');
    String stationFallback(String label) {
      // A one-sided ride may have only a balance in its subtitle.
      if ((bus || rail) &&
          (label.startsWith('记录余额 ') ||
              label.startsWith('交易后余额 ') ||
              label.startsWith('余额 '))) {
        return '未记录';
      }
      return label;
    }

    final entry =
        facility?.nameLabel ??
        trip['entryStation'] as String? ??
        stationFallback(sub.first);
    final exit =
        trip['exitStation'] as String? ??
        (sub.length > 1 ? stationFallback(sub.last) : '未记录');
    final entryLine =
        facility?.routeNumber ??
        trip['entryLine'] as String? ??
        (rail
            ? (trip['title'] as String).replaceFirst('地铁 ', '')
            : (trip['title'] as String).replaceFirst('公交 ', ''));
    final exitLine =
        trip['exitLine'] as String? ??
        (rail && trip['isCrossCity'] == true ? '' : entryLine);
    final city = trip['city'] as String? ?? '';
    Widget lineBadge(String line, {required bool isEntry}) {
      Widget busLabel() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: t.tripBadgeBus,
          borderRadius: BorderRadius.circular(8),
        ),
        child: _text(
          line,
          role: GalleryJourneyTypography.line,
          color: t.tripBadgeOnBus,
        ),
      );
      if (!rail && !_isBrtLine(line)) return busLabel();

      final key = isEntry ? 'entryLineCity' : 'exitLineCity';
      final location = trip[key];
      return _GalleryRailLineBadge(
        key: ValueKey(
          isEntry ? 'trip-entry-line-badge' : 'trip-exit-line-badge',
        ),
        line: line,
        cityCode: location is Map ? location['code'] as String? : null,
        citySystem: location is Map ? location['system'] as String? : null,
        cityName: location is Map
            ? location['name'] as String?
            : !trip.containsKey(key) && trip['isCrossCity'] != true
            ? city
            : null,
        labelFallback: rail ? null : busLabel(),
        darkTicket: business,
      );
    }

    Widget stationLabel(String name, {required bool isEntry}) {
      final text = _text(
        name,
        role: GalleryJourneyTypography.station,
        color: stationInk,
      );
      if (!adjustment || !isEntry) return text;
      return Wrap(
        spacing: 4,
        children: [
          text,
          _caption('补票', color: clockInk ?? t.onTone),
        ],
      );
    }

    Widget endpoint(
      String line,
      String time,
      String station, {
      required bool isEntry,
    }) {
      final clock = _text(
        _tripClock(time),
        role: GalleryJourneyTypography.time,
        color: clockInk,
        lines: 1,
      );
      final badge = line.trim().isEmpty
          ? null
          : lineBadge(line, isEntry: isEntry);
      final label = adjustment && isEntry
          ? '补票'
          : rail
          ? (isEntry ? '进站' : '出站')
          : (isEntry ? '上车' : '下车');
      final content = _leadingColumn([
        if (summaryOnly) ...[
          _caption(label, color: business ? _BusinessInk.secondary : null),
          _gap(6),
        ] else if (business)
          _BusinessStopReveal(
            child: _caption(label, color: _BusinessInk.secondary),
          ),
        if (rail)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FittedBox(fit: BoxFit.scaleDown, child: clock),
              ?badge,
            ],
          )
        else
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                clock,
                if (badge != null) ...[const SizedBox(width: 8), badge],
              ],
            ),
          ),
        _gap(6),
        stationLabel(station, isEntry: isEntry),
      ]);
      return Semantics(label: label, child: content);
    }

    Widget endpoints() {
      if (oneWay) {
        return Wrap(
          key: const ValueKey('trip-one-way'),
          spacing: rail ? 8 : 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: _text(
                _tripClock(boarding),
                role: GalleryJourneyTypography.oneWayTime,
                color: clockInk,
                lines: 1,
              ),
            ),
            if (entryLine.trim().isNotEmpty)
              lineBadge(entryLine, isEntry: true),
            stationLabel(entry, isEntry: true),
          ],
        );
      }
      return Row(
        key: const ValueKey('trip-endpoints'),
        children: [
          Expanded(child: endpoint(entryLine, boarding, entry, isEntry: true)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Container(
              key: const ValueKey('trip-direction-arrow'),
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: business
                    ? _BusinessInk.smoke
                    : t.tone.withValues(alpha: .5),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.arrow_forward_rounded,
                size: 20,
                color: business ? _BusinessInk.gold : t.muted,
              ),
            ),
          ),
          Expanded(
            child: endpoint(
              exitLine,
              trip['exitTime'] as String? ?? trip['time'] as String? ?? '未记录',
              exit,
              isEntry: false,
            ),
          ),
        ],
      );
    }

    // Keep evidence badges below the route, away from the fare. This path is
    // also used by the expanded ticket and the business-seat transition.
    Widget journeyPath() {
      final path = endpoints();
      final badges = _benefitBadges(trip);
      if (badges == null) return path;
      return _stretchColumn([path, _gap(8), badges]);
    }

    final anchorId =
        'trip-${_entry.id}-${identityHashCode(trip)}-${transitionId ?? 'single'}';
    void openTrip() => c.showOverlay(
      GalleryOverlay.trip,
      trip: trip,
      tripVisual: widget.anchors.tripSources[anchorId]?.visual,
      anchorId: anchorId,
      anchor: widget.anchors.boundsOf(anchorId),
      card:
          card ??
          (_entry.kind == GalleryRouteKind.page &&
                  _entry.page == GalleryPage.detail
              ? _selectedCard
              : c.current),
    );

    final foreign = trip['foreign'] == true;
    Widget identity({Widget? inlineFare}) {
      final transport = [
        _tripTransportIcon(trip),
        _text(
          facility?.modeLabel ??
              _specificScene(trip)?.label ??
              (trip['mode'] == '快速公交（BRT）'
                  ? '快速公交（BRT）'
                  : rail
                  ? '轨道交通'
                  : '公交'),
          role: GalleryJourneyTypography.mode,
          color: stationInk,
        ),
      ];
      final foreignMark = foreign
          ? _chip('异地用卡', weight: FontWeight.w400)
          : null;
      final badges = business
          ? _BusinessMarks(foreignMark: foreignMark)
          : foreignMark;
      final location = [
        if (city.isNotEmpty) ...[
          SizedBox(
            height: 14,
            child: VerticalDivider(
              width: 1,
              color: business ? _BusinessInk.secondary : t.muted,
            ),
          ),
          _text(
            city,
            role: GalleryJourneyTypography.city,
            color: business ? _BusinessInk.secondary : t.muted,
          ),
        ],
        ?badges,
        if (trip['timePeriod'] case final String period)
          _caption(period, color: business ? _BusinessInk.secondary : t.muted),
      ];
      final crossDay = dateRange != null
          ? _caption('跨日', color: clockInk)
          : null;
      Widget line(double spacing, List<Widget> labels) => Wrap(
        spacing: spacing,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: labels,
      );
      if (!business) return line(8, [...transport, ...location, ?crossDay]);

      // Keep the city with its badges when the header needs to wrap.
      return LayoutBuilder(
        builder: (_, bounds) {
          // The ticket changes width as it moves into the trip summary.
          // Interpolate the compact gaps so the badges don't jump at 320dp.
          final gap = ((bounds.maxWidth - 296) / 4).clamp(4.0, 8.0);
          final labels = [line(gap, transport), line(gap, location), ?crossDay];
          if (inlineFare == null) return line(gap, labels);
          return _BusinessFareLine(
            spacing: gap,
            children: [...labels, inlineFare],
          );
        },
      );
    }

    Widget fare() {
      if (entryOnly) return _mutedLabel(summary);
      if (adjustmentAmount != null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _text(
              '出站 $amount',
              role: GalleryJourneyTypography.amount,
              color: clockInk,
            ),
            business
                ? _caption(
                    '补票 $adjustmentAmount',
                    color: _BusinessInk.secondary,
                  )
                : _mutedLabel('补票 $adjustmentAmount'),
          ],
        );
      }
      return _text(
        amount,
        role: GalleryJourneyTypography.amount,
        color: clockInk,
      );
    }

    Widget heading() => Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [identity(), fare()],
    );

    if (business) {
      final ticket = _BusinessFoilViewport(
        child: _BusinessTicket(
          key: ValueKey(summaryOnly ? 'trip-vip-summary' : 'trip-vip-ticket'),
          highContrast: t.highContrast,
          onTap: summaryOnly ? null : openTrip,
          heading: identity(inlineFare: foreign ? null : fare()),
          fareBelow: foreign ? fare() : null,
          route: journeyPath(),
        ),
      );
      if (summaryOnly) return _BusinessTicketTarget(child: ticket);
      return _GalleryTripSource(
        key: ValueKey('trip-source-$anchorId'),
        registry: widget.anchors,
        controller: c,
        id: anchorId,
        business: true,
        child: Semantics(
          button: true,
          label:
              '轨道交通，${trip['title']}，$entry${oneWay ? '' : ' → $exit'}，$summary$days',
          child: ticket,
        ),
      );
    }

    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: event
          ? Wrap(
              spacing: 12,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.login_rounded, size: 18, color: t.onTone),
                const SizedBox(width: 12),
                _caption(trip['time'] as String, mono: true),
                const SizedBox(width: 12),
                _text(
                  trip['title'] as String,
                  role: GalleryTypography.label,
                  weight: FontWeight.w400,
                ),
                _caption('过程记录'),
              ],
            )
          : !rail && !bus
          ? _transactionRow(trip, amount)
          : _stretchColumn([
              if (!summaryOnly) heading(),
              if (!summaryOnly) _gap(12),
              journeyPath(),
            ]),
    );
    if (summaryOnly) return body;
    return _GalleryTripSource(
      key: ValueKey('trip-source-$anchorId'),
      registry: widget.anchors,
      controller: c,
      id: anchorId,
      trip: _usesRailOperatorVisual(trip) ? trip : null,
      child: Semantics(
        button: true,
        label: facility != null
            ? '${facility.modeLabel}，${facility.routeNumber}，${facility.nameLabel}，${_tripClock(boarding)}，$amount'
            : pairedAdjustment
            ? '$entry 补票 $adjustmentAmount，$exit 出站 $amount$days'
            : adjustment
            ? '$entry 补票 $amount'
            : bus || rail
            ? '${trip['title']}，$entry${oneWay ? '' : ' → $exit'}，$summary$days'
            : '${trip['title']}，${trip['sub']}，$summary',
        child: InkWell(onTap: openTrip, child: body),
      ),
    );
  }

  Iterable<String> _benefitLabels(GalleryRecord trip) sync* {
    for (final (key, label) in const [
      ('transferEvidence', '换乘'),
      ('discountStartEvidence', '起算'),
      ('monthlyEvidence', '月累计'),
    ]) {
      final value = trip[key];
      if (value is String && _recordedTripValue(value) != null) {
        yield label;
      }
    }
  }

  Widget? _benefitBadges(GalleryRecord trip) {
    final business = _isBusinessTicket(trip);
    final badges = [
      for (final label in _benefitLabels(trip))
        if (business)
          _caption(label, color: _BusinessInk.gold)
        else
          _chip(label, weight: FontWeight.w400),
    ];
    if (badges.isEmpty) return null;
    return Wrap(spacing: 8, runSpacing: 4, children: badges);
  }

  TransactionScene? _specificScene(GalleryRecord trip) {
    final name = trip['scene'];
    if (name == null || trip['facility'] != null) return null;
    final scene = TransactionScene.values
        .where((s) => s.name == name)
        .firstOrNull;
    if (trip['kind'] == 'bus' || trip['kind'] == 'rail') {
      if (scene == TransactionScene.metro || scene == TransactionScene.bus) {
        return null;
      }
    }
    return scene;
  }

  Widget _operationIcon(GalleryRecord record, double size) {
    if (_specificScene(record) case final scene?) {
      return TransactionSceneIcon(scene: scene, color: t.onTone, size: size);
    }
    return Icon(
      switch (record['kind']) {
        'recharge' => Icons.account_balance_wallet_outlined,
        'event' => Icons.login_rounded,
        _ => Icons.receipt_long_outlined,
      },
      color: t.onTone,
      size: size,
    );
  }

  Widget _tripTransportIcon(
    GalleryRecord trip, {
    JourneyTransportVisual? snapshot,
  }) {
    final rail = trip['kind'] == 'rail';
    final business = _isBusinessTicket(trip);
    final facility = trip['facility'] as TuTransitFacility?;
    Widget badge(BuildContext context, JourneyTransportVisual? visual) {
      final dual = (visual?.operators.length ?? 0) > 1;
      final narrow = dual && MediaQuery.sizeOf(context).width < 360;
      final size = narrow ? 20.0 : 23.0;
      final gap = narrow ? 3.0 : 4.0;
      return Container(
        width: dual ? size * 2 + gap : 34,
        height: 34,
        decoration: BoxDecoration(
          color: rail ? Colors.transparent : t.secondaryContainer,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Center(
          child: JourneyTransportIcon(
            scene: _specificScene(trip),
            mode: rail ? TripModeFilter.rail : TripModeFilter.bus,
            cityLabel: trip['city'] as String? ?? '',
            isCrossCity: trip['isCrossCity'] == true,
            size: size,
            operatorGap: gap,
            visual: visual,
            logoFilter: business
                ? const ColorFilter.mode(_BusinessInk.gold, BlendMode.srcIn)
                : null,
            fallbackIcon: rail
                ? Icons.train_outlined
                : switch (facility) {
                    TuTransitFacility.yangtzeCableway => Icons.tram_outlined,
                    TuTransitFacility.kaixuanRoadElevator =>
                      Icons.elevator_outlined,
                    TuTransitFacility.crownEscalator =>
                      Icons.escalator_outlined,
                    null => Icons.directions_bus_outlined,
                  },
            fallbackColor: business
                ? _BusinessInk.gold
                : rail
                ? t.text
                : t.onSecondaryContainer,
          ),
        ),
      );
    }

    if (!_usesRailOperatorVisual(trip)) return badge(context, null);
    return Builder(
      builder: (context) {
        final visual = snapshot ?? _GalleryTripVisualScope.maybeOf(context);
        if (visual != null) return badge(context, visual);
        // A direct open (e.g. an annual milestone) need not have an original
        // ticket to supply the snapshot.
        return ValueListenableBuilder<DownloadedVisualPack?>(
          valueListenable: downloadedVisualSnapshot,
          builder: (context, pack, _) =>
              badge(context, _tripVisual(trip, pack)),
        );
      },
    );
  }

  Widget _transactionRow(GalleryRecord record, String amount) => Column(
    key: const ValueKey('gallery-transaction'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 12,
        runSpacing: 6,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _operationIcon(record, 23),
              _text(
                record['title'] as String,
                role: GalleryJourneyTypography.mode,
              ),
            ],
          ),
          _text(amount, role: GalleryJourneyTypography.amount),
        ],
      ),
      _gap(6),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _text(
            _tripClock(record['time'] as String? ?? '时间未记录'),
            role: GalleryJourneyTypography.time,
            color: t.muted,
          ),
          if (_specificScene(record) case final scene?
              when scene.label != record['title'])
            _caption(
              scene == TransactionScene.cardIssuance ? '新卡发行（推断）' : scene.label,
            ),
          if (record['timePeriod'] case final String period) _caption(period),
          if (record['foreign'] == true) _chip('异地用卡'),
          ?_benefitBadges(record),
        ],
      ),
      if (record['tuReaderDetails'] != null) ...[
        _gap(4),
        _caption(
          [record['city'], record['sub']].whereType<String>().join(' · '),
        ),
      ],
      if (record['fieldJson'] != null && record['sub'] != '') ...[
        _gap(4),
        _caption(record['sub'] as String),
      ],
    ],
  );

  Widget _cards() {
    final live = c.live;
    if (live is _GalleryLiveRead && live._walletLoading) {
      return _list([
        _walletSummary(0, null),
        const _ArchiveLoadFeedback(
          key: ValueKey('pending-wallet-index'),
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: CircularProgressIndicator(semanticsLabel: '正在加载卡包'),
            ),
          ),
        ),
      ]);
    }
    if (live is _GalleryLiveRead &&
        live._watchingWallet &&
        live._walletIssue != null) {
      return _list([
        _header('我的卡片'),
        _empty('卡包加载失败', '请重新打开卡包。', icon: Icons.error_outline),
      ]);
    }
    final cards = c.savedCards;
    final host = context.findAncestorStateOfType<_GalleryNavigatorState>();
    final previous = _previousWalletCards;
    _previousWalletCards = cards;
    final rows = _walletRows(cards, previous);
    // SliverReorderableList can ask for every mounted child's position in a
    // single rebuild. Build the lookup only when the first request arrives.
    late final positions = {
      for (final (index, card) in rows.indexed) ValueKey(card.id): index,
    };
    final canReorder = _walletDepartures.isEmpty;
    // Animate individual saves/undo. Zero-height rows for an entire import
    // would make the sliver build every card to try to fill the viewport.
    if (previous != null && cards.length == previous.length + 1) {
      final existing = {for (final card in previous) card.id};
      _walletArrival = cards
          .where((card) => !existing.contains(card.id))
          .singleOrNull
          ?.id;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _walletArrival = null,
      );
    }
    Widget handle(GalleryCard card, int index, Color color) => Semantics(
      container: true,
      excludeSemantics: true,
      label: '${_aicTitle(card)}，长按拖动排序',
      customSemanticsActions: {
        if (canReorder && index > 0)
          CustomSemanticsAction(label: '上移'): () =>
              c.reorderSavedCards(index, index - 1),
        if (canReorder && index < cards.length - 1)
          CustomSemanticsAction(label: '下移'): () =>
              c.reorderSavedCards(index, index + 1),
      },
      child: ReorderableDelayedDragStartListener(
        index: index,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: Tooltip(
            message: '长按拖动${card.name}',
            triggerMode: TooltipTriggerMode.manual,
            child: SizedBox(
              key: ValueKey('wallet-drag-${card.id}'),
              width: 44,
              height: 48,
              child: Icon(Icons.drag_indicator_rounded, color: color),
            ),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final (expandedHeight, compactHeight) = _summaryHeights(
          context,
          constraints,
          wallet: true,
        );
        return CustomScrollView(
          key: PageStorageKey('gallery-${c.generation}-cards'),
          slivers: [
            if (rows.isNotEmpty)
              _summaryHeader(
                expandedHeight,
                compactHeight,
                (progress) => _walletSummary(
                  progress,
                  cards.length,
                  key: _walletHeaderKey,
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                rows.isEmpty ? 6 : 20,
                16,
                _navLayout.listBottom,
              ),
              sliver: rows.isEmpty
                  ? SliverToBoxAdapter(
                      child: _empty(
                        '还没有保存的卡片',
                        '读取一张交通卡并保存到卡包',
                        action: _goHomeButton(),
                      ),
                    )
                  : SliverReorderableList(
                      itemCount: rows.length,
                      findChildIndexCallback: (key) => positions[key],
                      onReorderItem: (from, to) {
                        if (canReorder) c.reorderSavedCards(from, to);
                      },
                      proxyDecorator: (child, index, animation) =>
                          AnimatedBuilder(
                            animation: animation,
                            child: child,
                            builder: (context, child) => Transform.scale(
                              scale: _reduceMotion
                                  ? 1
                                  : 1 +
                                        .02 *
                                            _GalleryMotion.decelerate.transform(
                                              animation.value,
                                            ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(24),
                                  boxShadow: t.shadows(
                                    GalleryElevation.floating,
                                  ),
                                ),
                                child: child,
                              ),
                            ),
                          ),
                      itemBuilder: (context, index) {
                        final card = rows[index];
                        final departure = _walletDepartures[card.id];
                        if (departure != null) {
                          return KeyedSubtree(
                            key: ValueKey(card.id),
                            child: _departingWalletCard(departure),
                          );
                        }
                        // Move the loaded preview into the drag overlay and
                        // back without restarting the async wallet lookup.
                        final preview = _WalletCardPreview(
                          key: GlobalObjectKey<_WalletCardPreviewState>(card),
                          card: card,
                          pinnedHeight: compactHeight,
                          builder: (card) {
                            _restorePageFace(card, GalleryPage.cards);
                            return _GalleryWalletItem(
                              key: ValueKey('wallet-item-${card.id}'),
                              id: card.id,
                              name: _aicTitle(card),
                              reduceMotion: _reduceMotion,
                              inserted: _walletArrival == card.id,
                              onFace: () => c.showOverlay(
                                GalleryOverlay.face,
                                card: card,
                              ),
                              onDelete: () => c.showOverlay(
                                GalleryOverlay.delete,
                                card: card,
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(24),
                                  boxShadow: t.shadows(GalleryElevation.card),
                                ),
                                child: Builder(
                                  builder: (source) {
                                    if (host != null) {
                                      for (final origin
                                          in host._cardFlightEntries.values) {
                                        origin.attachRow(card.id, source);
                                      }
                                    }
                                    final surface = _walletCardSurface(
                                      card,
                                      id: 'wallet',
                                      trailing: (color) => canReorder
                                          ? handle(card, index, color)
                                          : const SizedBox(
                                              width: 44,
                                              height: 48,
                                            ),
                                      onTap: () {
                                        if (live is _GalleryLiveRead) {
                                          // The first tappable frame may still be
                                          // showing the wallet index and artwork.
                                          // Keep exactly that card during the check.
                                          live._detailPreview =
                                              card.id != live._current?.card.id
                                              ? card
                                              : null;
                                        }
                                        if (host == null) {
                                          c.openCard(card);
                                          return;
                                        }
                                        host._openWalletCard(
                                          card,
                                          source,
                                          (preview) => _walletCardSurface(
                                            preview,
                                            id: 'transition',
                                            trailing: (color) => SizedBox(
                                              width: 44,
                                              height: 48,
                                              child: Icon(
                                                Icons.drag_indicator_rounded,
                                                color: color,
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    );
                                    return _ArchivePressTarget(
                                      cardId: card.id,
                                      child: surface,
                                    );
                                  },
                                ),
                              ),
                            );
                          },
                        );
                        return KeyedSubtree(
                          key: ValueKey(card.id),
                          child: preview,
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  List<GalleryCard> _walletRows(
    List<GalleryCard> cards,
    List<GalleryCard>? previous,
  ) {
    if (_reduceMotion) {
      if (_walletDepartures.isNotEmpty) _clearWalletDepartures();
      return cards;
    }
    if (previous == null) return cards;
    final singleRemoval = previous.length == cards.length + 1;
    if (!singleRemoval && _walletDepartures.isEmpty) return cards;
    final ids = {for (final card in cards) card.id};
    for (final id in _walletDepartures.keys.where(ids.contains).toList()) {
      _walletDepartures.remove(id)!.dispose();
    }
    // Single removals animate without retaining a whole wallet during reloads.
    if (singleRemoval) {
      final index = previous.indexWhere((card) => !ids.contains(card.id));
      if (index != -1) {
        final card = previous[index];
        final departure = _WalletDeparture(card, index, this);
        _walletDepartures[card.id] = departure;
        departure.controller.reverse().whenCompleteOrCancel(
          () => _finishWalletDeparture(departure),
        );
      }
    }
    if (_walletDepartures.isEmpty) return cards;
    final rows = [...cards];
    for (final departure in _walletDepartures.values.toList().reversed) {
      rows.insert(math.min(departure.index, rows.length), departure.card);
    }
    return rows;
  }

  void _clearWalletDepartures() {
    final departures = _walletDepartures.values.toList();
    _walletDepartures.clear();
    for (final departure in departures) {
      departure.dispose();
    }
  }

  Widget _departingWalletCard(_WalletDeparture departure) => SizeTransition(
    key: ValueKey('wallet-departure-${departure.card.id}'),
    sizeFactor: departure.progress,
    alignment: Alignment.topCenter,
    child: FadeTransition(
      opacity: departure.progress,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: t.shadows(GalleryElevation.card),
                ),
                child: _walletCardSurface(
                  departure.card,
                  id: 'wallet',
                  trailing: (_) => const SizedBox(width: 44, height: 48),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// The wallet summary contracts into a pinned capsule while scrolling,
  /// mirroring the trips summary animation.
  Widget _walletSummary(double progress, int? count, {Key? key}) =>
      KeyedSubtree(
        key: key,
        child: _summaryContent(progress, wallet: true, count: count),
      );

  Future<void> _confirmDeleteWalletCard(String cardId) async {
    if (_confirmingCardDeletion ||
        c.overlay != GalleryOverlay.delete ||
        c.selectedCardId != cardId) {
      return;
    }
    final card = c.savedCards.where((card) => card.id == cardId).firstOrNull;
    if (card == null) return;
    final feedback = GalleryFeedbackHost.messengerOf(context);
    final live = _GalleryLiveScope.of(context);
    if (live == null) {
      final removal = c.deleteCard(card);
      if (removal != null) {
        feedback(
          '已删除“${card.name}”',
          actionLabel: '撤回',
          prioritizeAction: true,
          onAction: () => c.restoreCard(removal),
        );
      }
      return;
    }
    final controller = c;
    final position = controller.manualWalletPosition(cardId);
    final repository = live.app.cardRepository;
    final preferences = _preferences;
    final faceRevision = preferences.faceRevision(cardId);
    var deleting = false;
    final detailRouteId = controller.navigationStack
        .where(
          (route) =>
              route.kind == GalleryRouteKind.page &&
              route.page == GalleryPage.detail,
        )
        .lastOrNull
        ?.id;
    _confirmingCardDeletion = true;
    live._holds++;
    // The confirmation closes only after the user commits. The window-level
    // feedback survives the overlay and the deleted detail route.
    controller.back();
    try {
      final target = await repository.deletionTarget(cardId);
      if (target == null) {
        feedback('卡片不存在或已删除');
        return;
      }
      final GalleryFaceBackup? deletedFace;
      try {
        deletedFace = await preferences.snapshotForUndo(cardId);
      } catch (_) {
        feedback('未能备份卡面，卡片未删除。请重试。', type: GalleryFeedbackType.error);
        return;
      }
      // Artwork lives outside the archive transaction. A new edit during the
      // backup supersedes this confirmation, even while its write is pending.
      if (preferences.faceRevision(cardId) != faceRevision) {
        throw const ArchiveDeletionChanged();
      }
      deleting = live._deletingCards.add(cardId);
      if (!deleting) return;
      final deletion = await repository.deleteCardWithUndo(
        cardId,
        expected: target,
      );
      if (deletion == null) {
        feedback('卡片不存在或已删除');
        return;
      }
      final faceCleared = await preferences.clearFaceImage(cardId);
      live._forgetSavedFace(cardId);
      if (!live._disposed &&
          detailRouteId != null &&
          controller.navigationStack.lastOrNull?.id == detailRouteId) {
        controller.back();
      }
      Future<void> undoDeletion({bool keepBothSources = false}) async {
        try {
          if (!await repository.undoCardDeletion(
            deletion,
            keepBothSources: keepBothSources,
          )) {
            feedback('卡片已重新加入，未覆盖现有记录');
            return;
          }
        } on ArchiveUndoSourceConflict {
          feedback(
            '行旅录记录已关联其他卡片，恢复原卡会保留两份记录。',
            type: GalleryFeedbackType.error,
            actionLabel: '仍要恢复',
            prioritizeAction: true,
            onAction: () => undoDeletion(keepBothSources: true),
          );
          return;
        } catch (_) {
          feedback(
            '未能撤回删除“${card.name}”',
            type: GalleryFeedbackType.error,
            actionLabel: '重试撤回',
            prioritizeAction: true,
            onAction: undoDeletion,
          );
          return;
        }
        controller.restoreWalletPosition(cardId, position);
        if (deletedFace == null) return;
        try {
          if (await preferences.restoreFaceBackup(cardId, deletedFace)) return;
        } catch (_) {
          // The archive has already been restored. Do not repeat its insert.
        }
        feedback('已撤回删除，卡面图片未能恢复', type: GalleryFeedbackType.error);
      }

      feedback(
        faceCleared ? '已删除“${card.name}”' : '已删除“${card.name}”，卡面文件未能清理',
        actionLabel: '撤回',
        prioritizeAction: true,
        onAction: undoDeletion,
      );
    } on ArchiveDeletionChanged {
      feedback('卡片已有更新，未删除。请重新确认。', type: GalleryFeedbackType.error);
    } catch (_) {
      feedback('删除失败，请重试。', type: GalleryFeedbackType.error);
    } finally {
      if (deleting) live._deletingCards.remove(cardId);
      _confirmingCardDeletion = false;
      live._holds--;
      live._scheduleListening();
    }
  }

  Widget _footprints() => _list([
    IntrinsicHeight(
      child: Row(
        key: const ValueKey('footprint-summary'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, pair) in [
            ('${c.footprints.length}', '去过站点'),
            ('16', '累计到访'),
            ('3', '本月新站点'),
          ].indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: _panel(
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: MediaQuery.textScalerOf(context).scale(30),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: _text(pair.$1, role: GalleryTypography.stat),
                      ),
                    ),
                    _gap(4),
                    _caption(pair.$2, align: TextAlign.center),
                  ],
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 13,
                ),
              ),
            ),
          ],
        ],
      ),
    ),
    _gap(18),
    ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AspectRatio(
        aspectRatio: 372 / 286,
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              Positioned.fill(
                child: SvgPicture.asset(
                  'assets/gallery/footprints-map.svg',
                  fit: BoxFit.fill,
                  semanticsLabel: '站点地图示意，完整信息见下方站点列表',
                ),
              ),
              ...c.footprints.indexed.map(
                (item) => Positioned(
                  left: (item.$2['x'] as num) / 100 * box.maxWidth - 5,
                  top: (item.$2['y'] as num) / 100 * box.maxHeight - 5,
                  child: Semantics(
                    label: '${item.$2['name']}，${item.$2['visits']}次到访',
                    child: Container(
                      width: item.$1 == 0 ? 14 : 10,
                      height: item.$1 == 0 ? 14 : 10,
                      decoration: BoxDecoration(
                        color: item.$1 == 0 ? t.action : t.onTone,
                        shape: BoxShape.circle,
                        border: Border.all(color: t.bg, width: 2),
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
    _sectionTitle('全部站点'),
    _panel(
      Column(
        children: [
          for (final station in c.footprints)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: _stretchColumn([
                Row(
                  children: [
                    Icon(
                      station['kind'] == 'rail'
                          ? Icons.train_outlined
                          : Icons.directions_bus_outlined,
                      color: t.onTone,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _leadingColumn([
                        _text(
                          station['name'] as String,
                          role: GalleryTypography.body,
                          weight: FontWeight.w600,
                        ),
                        _gap(3),
                        _caption(station['line'] as String),
                      ]),
                    ),
                  ],
                ),
                _gap(6),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    _text(
                      '${station['visits']} 次到访',
                      role: GalleryTypography.caption,
                    ),
                    _caption(station['last'] as String),
                  ],
                ),
              ]),
            ),
        ],
      ),
    ),
  ]);

  Widget _overdraftSettings() => _list([
    _header('余额与透支额度', back: true),
    _panelRows([
      _switch(
        '上海交通卡可透支余额',
        c.includeOverdraft,
        c.setIncludeOverdraft,
        subtitle: '总余额${c.includeOverdraft ? '包含' : '扣除'}固定 8 元额度，CU 余额不重复扣除',
      ),
      const Divider(),
      _switch(
        '八达通可透支余额',
        c.includeOctopusOverdraft,
        c.setIncludeOctopusOverdraft,
        subtitle: '港币余额${c.includeOctopusOverdraft ? '包含' : '扣除'}该卡的可透支额度',
      ),
    ]),
    _sectionTitle('天府通余额展示'),
    _panelRows([
      _tftBalanceRow(GalleryOverlay.tftTunionBalance),
      const Divider(),
      _tftBalanceRow(GalleryOverlay.tftStandaloneBalance),
    ]),
    _gap(8),
    _caption('公交次卡显示读卡当月的剩余次数。'),
  ]);

  Widget _tftBalanceRow(GalleryOverlay overlay) {
    final kind = overlay.tftKind!;
    final label = c.tftBalanceSource(kind).label;
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            _text(kind.label, size: 14),
            _selectorButton(
              overlay,
              anchor: 'tft-${kind.name}-balance-selector',
              label: label,
              tooltip: '选择${kind.label}余额，当前$label',
            ),
          ],
        ),
      ),
    );
  }

  Widget _settings() {
    final live = _GalleryLiveScope.of(context);
    final body = _list([
      _header('设置', back: true),
      _sectionTitle('读卡与数据'),
      _panelRows([
        _switch(
          '自动保存',
          c.autoSaveEnabled,
          c.setAutoSaveEnabled,
          subtitle: '开启后各页面新卡自动入包，旧卡行程始终按已有记录策略处理',
        ),
        if (live != null) ...[
          const Divider(),
          _settingRow(
            '已存在的记录',
            () => _selectLiveConflictPolicy(live.app),
            subtitle: live.app.settings.configuredArchiveConflictPolicy == null
                ? '未能读取原设置，暂时每次询问'
                : '${live.app.archiveConflictPolicy.label} · 仅影响与当前档案相同的卡片',
            icon: Icons.fact_check_outlined,
          ),
        ],
        const Divider(),
        _settingRow(
          '余额与透支额度',
          () => c.navigate(GalleryPage.overdraftSettings),
          subtitle: '选择天府通显示的余额，设置上海交通卡和八达通是否包含透支额度',
          icon: Icons.account_balance_wallet_outlined,
        ),
        const Divider(),
        _settingRow(
          '知识库',
          () => c.navigate(GalleryPage.knowledge),
          subtitle: live == null
              ? 'TU 41 个地区 / CU 7 个地区'
              : '使用已安装并校验的本地 TU／CU 参考数据包',
          icon: Icons.menu_book_outlined,
        ),
      ]),
      _sectionTitle('数据与备份'),
      _panelRows([
        _settingRow(
          '导出卡片记录',
          () {
            if (live == null) {
              c.export(all: true);
            } else {
              unawaited(
                exportArchiveJson(
                  context,
                  live.app,
                  navigationRevision: widget.navigationRevision,
                  onNotice: _archiveNotice,
                ),
              );
            }
          },
          subtitle: live == null ? '预览全部已保存卡片的记录，不保存文件' : '选择字段或完整备份，保存到手机本地',
          icon: Icons.download_outlined,
        ),
        const Divider(),
        _settingRow(
          '导入卡片记录',
          () => unawaited(
            live == null
                ? _importCardRecords()
                : live.protect(() => _importLiveArchive(live)),
          ),
          subtitle: live == null
              ? '选择备份文件预览内容，不修改当前样例'
              : '支持 TrafArch JSON 及 TU-Reader 行旅录数据库',
          icon: Icons.upload_outlined,
        ),
      ]),
      _sectionTitle('界面与外观'),
      Builder(
        builder: (_) => _panel(
          _stretchColumn([
            Padding(
              padding: const EdgeInsets.all(14),
              child: _leadingColumn([
                _text('外观主题', size: 14),
                _gap(10),
                _tabs(
                  ['跟随系统', '浅色', '深色'],
                  ThemeMode.values.indexOf(c.themeMode),
                  (i) => c.setThemeMode(ThemeMode.values[i]),
                ),
              ]),
            ),
            const Divider(),
            _switch(
              '莫奈取色',
              c.monet,
              c.setMonet,
              subtitle: c.monet
                  ? (t.dynamic ? '跟随 Android 系统动态配色' : '系统动态配色不可用，使用默认靛蓝')
                  : '使用手动选择的主题配色',
            ),
            _collapse(
              !c.monet,
              (_) => Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
                child: Row(
                  children: GalleryPalette.values.map((palette) {
                    final roles = GalleryColorEngine.generate(
                      palette.spec,
                      dark: t.dark,
                      highContrast: t.highContrast,
                    ).roles;
                    final swatch = roles.primary;
                    return Expanded(
                      child: Semantics(
                        selected: c.palette == palette.id,
                        child: TextButton(
                          onPressed: () {
                            if (c.palette != palette.id) _selectionClick();
                            c.setManualPalette(palette.id);
                          },
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            minimumSize: Size.zero,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: BorderSide(
                                color: c.palette == palette.id
                                    ? t.onTone
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Column(
                            children: [
                              Container(
                                width: 30,
                                height: 30,
                                decoration: BoxDecoration(
                                  color: swatch,
                                  shape: BoxShape.circle,
                                ),
                                child: c.palette == palette.id
                                    ? Icon(
                                        Icons.check_rounded,
                                        color: roles.onPrimary,
                                        size: 18,
                                      )
                                    : null,
                              ),
                              _gap(7),
                              _caption(palette.name),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
            const Divider(),
            _switch(
              '震动',
              c.hapticEnabled,
              c.setHaptic,
              subtitle: '控制开关点击、底栏切换、选择器、滑到页面末尾与上拉来信的系统触感反馈',
            ),
            const Divider(),
            _switch('预测性返回手势', _preferences.enabled, _preferences.setEnabled),
            _collapse(
              _preferences.error != null,
              (_) => Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: _caption(_preferences.error!, color: t.warn),
                    ),
                    TextButton(
                      onPressed: _preferences.loading
                          ? null
                          : _preferences.retry,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(14),
              child: _leadingColumn([
                _text('底栏样式', size: 14),
                _gap(10),
                _tabs(
                  ['悬浮', '下沉'],
                  c.docked ? 1 : 0,
                  (i) => c.setDockedNavigation(i == 1),
                ),
              ]),
            ),
          ]),
          padding: EdgeInsets.zero,
        ),
      ),
      _gap(12),
      _panel(_appearanceSettings()),
      _sectionTitle('隐私'),
      _panel(const FirebaseAnalyticsTile(), padding: EdgeInsets.zero),
      _sectionTitle('日志'),
      _panelRows([
        _switch(
          live == null ? '启用运行日志' : '记录运行日志',
          c.logsEnabled,
          c.setLogs,
          subtitle: live == null ? '仅记录本次会话中的界面操作' : '读卡会话仅保存在本机，可在下方手动导出',
        ),
        _collapse(
          c.logsEnabled || live != null,
          (_) => Column(
            children: [
              const Divider(),
              _settingRow(
                live == null ? '导出日志' : '诊断日志',
                () {
                  if (live == null) {
                    c.export(log: true);
                  } else {
                    final revision = widget.navigationRevision();
                    unawaited(
                      showDiagnosticExportDialog(
                        context,
                        live.app,
                        canPresent: () =>
                            mounted &&
                            c.navigationStack.last.id == _entry.id &&
                            widget.navigationRevision() == revision,
                      ),
                    );
                  }
                },
                subtitle: live == null ? '预览模拟日志，不保存文件' : '选择读取会话并导出到本机',
                icon: Icons.download_outlined,
              ),
            ],
          ),
        ),
      ]),
      _sectionTitle('帮助与支持'),
      _panel(
        _settingRow(
          '问题反馈',
          () => _openInformationPage(GalleryPage.feedback),
          subtitle: 'QQ 群、邮箱与问卷反馈渠道',
          icon: Icons.feedback_outlined,
        ),
        padding: EdgeInsets.zero,
      ),
      _sectionTitle('关于 TrafArch'),
      Builder(
        builder: (context) => _panelRows([
          _aboutHero(live),
          const Divider(),
          if (live != null &&
              (live.app.updates.isConfigured || live.app.updateChannel != null))
            ListenableBuilder(
              listenable: live.app.updateChannel ?? kAlwaysDismissedAnimation,
              builder: (context, child) {
                if (!live.app.updates.isConfigured &&
                    live.app.updateChannel?.device?.canUpdateApk == true) {
                  return const SizedBox.shrink();
                }
                return Column(children: [child!, const Divider()]);
              },
              child: UpdateCheckButton(
                service: live.app.updates,
                resolver: live.app.updateChannel,
                controller: live.app.appUpdate,
                presenter: live.presentUpdate,
                navigationRevision: widget.navigationRevision,
                canPresent: () =>
                    mounted && c.navigationStack.last.id == _entry.id,
                onFeedback: (message, isError) => _toast(
                  message,
                  type: isError
                      ? GalleryFeedbackType.error
                      : message == latestVersionMessage
                      ? GalleryFeedbackType.updateSuccess
                      : GalleryFeedbackType.info,
                ),
              ),
            ),
          if (live != null &&
              !kIsWeb &&
              defaultTargetPlatform == TargetPlatform.android) ...[
            ListTileTheme.merge(
              titleTextStyle: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(fontSize: 14, color: t.text),
              subtitleTextStyle: GalleryTypography.caption.copyWith(
                color: t.muted,
              ),
              iconColor: t.onTone,
              child: ReferenceUpdateTile(
                updates: live.app.referenceUpdates,
                hostVisible: live._hostVisible,
                onCopyDiagnostics: (text) => _copyText(text, '交通资料更新诊断'),
              ),
            ),
            const Divider(),
          ],
          _settingRow(
            '致谢',
            () => _openInformationPage(GalleryPage.acknowledgements),
            subtitle: '感谢读卡识途及数据贡献者',
            icon: Icons.volunteer_activism_outlined,
          ),
          const Divider(),
          _settingRow(
            '开放源代码许可',
            () => _openInformationPage(GalleryPage.licenses),
            subtitle: '查看本应用使用的开源软件与许可',
            icon: Icons.code_rounded,
          ),
          const Divider(),
          _contactRow(
            '隐私政策',
            '了解数据与隐私保护',
            Icons.privacy_tip_outlined,
            link: AppSupport.privacy,
          ),
          const Divider(),
          _contactRow(
            AppSupport.eulaLabel,
            '查看 TrafArch 的使用条款',
            Icons.description_outlined,
            link: AppSupport.eula,
          ),
          const Divider(),
          _contributorRow(),
        ]),
      ),
      _gap(24),
      Center(
        child: _CanvasLabel(
          _caption(AppInfo.copyright, align: TextAlign.center),
        ),
      ),
      TextButton.icon(
        onPressed: _openingLink == null
            ? () => _openContact(AppSupport.icpFiling)
            : null,
        style: TextButton.styleFrom(
          foregroundColor: t.muted,
          textStyle: GalleryTypography.caption,
          iconAlignment: IconAlignment.end,
        ),
        icon: const Icon(Icons.chevron_right_rounded, size: 16),
        label: const _CanvasLabel(
          Text(AppSupport.icpFilingLabel, textAlign: TextAlign.center),
        ),
      ),
      ..._contactError(),
    ]);
    final settings = live?.app.settings;
    return Column(
      children: [
        Expanded(child: body),
        if (settings != null && settings.hasUnsavedSettings)
          SafeArea(
            top: false,
            child: MaterialBanner(
              content: const Text('部分设置尚未保存到本机'),
              actions: [
                TextButton(
                  onPressed: settings.retryUnsavedSettings,
                  child: const Text('重试保存'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _importLiveArchive(_GalleryLiveRead live) async {
    if (!mounted || c.navigationStack.last.id != _entry.id) return;
    final transfer = live.app.archiveTransfer;
    ArchiveImportPreview? preview;
    var revision = widget.navigationRevision();
    var submitting = false;
    try {
      preview = await transfer.pickImportWithSelection((selection) async {
        if (!_ownsPageAction(revision)) return null;
        final configured = await showTuReaderCardSelection(context, selection);
        if (!mounted || configured == null) return null;
        // The chooser changes only the root stack. Keep the page revision.
        revision = (widget.navigationRevision().$1, revision.$2);
        return _ownsPageAction(revision) ? configured : null;
      });
      if (!mounted || preview == null || !_ownsPageAction(revision)) return;
      final ready = preview;
      ready.prepareDisplays(_ArchiveDisplayCodec.project);
      final confirmed = await showGalleryDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(ready.tuReaderPlan == null ? '导入卡片 JSON' : '导入行旅录数据库'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ready.name),
                const SizedBox(height: 12),
                Text(ready.summary),
                if (ready.tuReaderPlan == null) const SizedBox(height: 12),
                if (ready.tuReaderPlan == null)
                  Text(
                    ready.isPartial
                        ? '字段导入会作为独立记录保存，缺失内容保持未知。'
                        : '相同卡片的历史记录将合并，本机自定义名称保留。',
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(ready.importLabel),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      submitting = true;
      final result = await transfer.confirmImport(
        ready,
        keepBothSources: ready.hasSourceConflicts,
      );
      if (!mounted) return;
      _toast('导入完成：新增 ${result.insertedCards} 张，合并 ${result.mergedCards} 张');
    } catch (error) {
      if (mounted && (submitting || _ownsPageAction(revision))) {
        final message = switch (error) {
          FormatException() => error.message,
          StateError() => error.message,
          PlatformException() => error.message ?? '无法读取备份文件',
          _ => '导入失败，请重试。',
        };
        _toast(message, type: GalleryFeedbackType.error);
      }
    } finally {
      transfer.discardPreview(preview);
    }
  }

  Widget _switch(
    String label,
    bool value,
    ValueChanged<bool>? onChanged, {
    String? subtitle,
  }) => SwitchListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    title: _text(label, size: 14),
    subtitle: subtitle == null ? null : _caption(subtitle),
    value: value,
    onChanged: onChanged == null
        ? null
        : (next) {
            // 在点击时读取当前偏好：关闭震动的那一次点击仍然会振动，
            // 重新开启的那一次不会，所有开关共用同一规则。
            if (c.hapticEnabled) HapticFeedback.selectionClick();
            onChanged(next);
          },
  );
  Widget _settingRow(
    String label,
    VoidCallback onTap, {
    String? subtitle,
    IconData? icon,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    leading: icon == null ? null : Icon(icon, size: 21, color: t.onTone),
    title: _text(label, size: 14),
    subtitle: subtitle == null ? null : _caption(subtitle),
    trailing: const Icon(Icons.chevron_right_rounded, size: 18),
    onTap: onTap,
  );

  Widget _aboutHero(_GalleryLiveRead? live) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
    child: Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Image.asset('assets/icon/app_icon.png', width: 72, height: 72),
        ),
        _gap(12),
        _text(
          AppInfo.appName,
          role: GalleryTypography.section,
          weight: FontWeight.w600,
        ),
        _gap(4),
        ListenableBuilder(
          listenable:
              live?.app.updateChannel ??
              live?.app.appUpdate ??
              kAlwaysDismissedAnimation,
          builder: (context, _) {
            final resolver = live?.app.updateChannel;
            final installed = resolver == null
                ? live?.app.appUpdate?.device
                : resolver.device;
            final version = _caption(
              '版本 ${installed?.version ?? AppInfo.version} (${installed?.build ?? AppInfo.displayBuildNumber})',
            );
            if (resolver == null || installed == null) return version;
            return Column(
              children: [
                version,
                _caption(
                  installed.isGooglePlay
                      ? 'Google Play 发行版'
                      : installed.canUpdateApk
                      ? '独立发行版'
                      : '未识别发行渠道',
                ),
              ],
            );
          },
        ),
      ],
    ),
  );

  Widget _contributorAvatar(
    GalleryContributor contributor,
    int index, {
    double size = 34,
  }) {
    final (background, foreground) = switch (index % 3) {
      0 => (t.tone, t.onTone),
      1 => (t.secondaryContainer, t.onSecondaryContainer),
      _ => (t.accentContainer, t.onAccentContainer),
    };
    Widget fallback() => Container(
      color: background,
      alignment: Alignment.center,
      child: _text(
        contributor.initial,
        size: size * .42,
        weight: FontWeight.w600,
        color: foreground,
      ),
    );
    final asset = contributor.asset;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: t.raised, width: 2),
      ),
      child: ClipOval(
        child: asset == null
            ? fallback()
            : Image.asset(
                asset,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => fallback(),
              ),
      ),
    );
  }

  Widget _contributorRow() {
    const size = 34.0;
    const overlap = 8.0;
    final shown = galleryContributors.take(3).toList();
    final extra = galleryContributors.length - shown.length;
    final avatarWidth = size + math.max(0, shown.length - 1) * (size - overlap);
    return InkWell(
      key: const ValueKey('settings-contributors'),
      onTap: () => c.showOverlay(GalleryOverlay.contributors),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          children: [
            Expanded(child: _text('贡献者', size: 14)),
            SizedBox(
              width: avatarWidth + (extra > 0 ? size - overlap : 0),
              height: size,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (var i = 0; i < shown.length; i++)
                    Positioned(
                      left: i * (size - overlap),
                      child: _contributorAvatar(shown[i], i),
                    ),
                  if (extra > 0)
                    Positioned(
                      left: shown.length * (size - overlap),
                      child: Container(
                        width: size,
                        height: size,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: t.surface2,
                          shape: BoxShape.circle,
                          border: Border.all(color: t.surface, width: 2),
                        ),
                        child: _caption('+$extra'),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _caption('${galleryContributors.length} 位'),
            const SizedBox(width: 2),
            const Icon(Icons.chevron_right_rounded, size: 18),
          ],
        ),
      ),
    );
  }
}

typedef TuReaderCardChoices = TuReaderImportChoices;

Future<TuReaderCardChoices?> showTuReaderCardSelection(
  BuildContext context,
  TuReaderImport selection,
) {
  final excluded = selection.blockedReasons.keys.toSet();
  final targets = <String, String>{};
  late final destinations = selection.cardNames.entries.toList(growable: false);

  Future<String?> pickTarget(BuildContext context, String? selected) =>
      showGalleryDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('导入到'),
          content: _importChoiceList(destinations.length + 1, (context, index) {
            final entry = index == 0 ? null : destinations[index - 1];
            return ListTile(
              title: Text(entry?.value ?? '新建行旅录档案'),
              selected: entry?.key == selected,
              onTap: () => Navigator.pop(context, entry?.key ?? ''),
            );
          }),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ],
        ),
      );

  return showGalleryDialog<TuReaderCardChoices>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('选择行旅录卡片'),
        content: _importChoiceList(selection.cards.length, (_, index) {
          final card = selection.cards[index];
          final included = !excluded.contains(card.id);
          final reason = selection.blockedReasons[card.id];
          return Column(
            children: [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(card.name),
                subtitle: Text(reason ?? '${card.records.length} 条交易'),
                value: included,
                onChanged: reason != null
                    ? null
                    : (enabled) => update(() {
                        if (enabled == true) {
                          excluded.remove(card.id);
                        } else {
                          excluded.add(card.id);
                        }
                      }),
              ),
              if (included &&
                  selection.cardNames.isNotEmpty &&
                  selection.existingTarget(card.id) == null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('导入到'),
                  subtitle: Text(
                    selection.cardNames[targets[card.id]] ?? '新建行旅录档案',
                  ),
                  trailing: const Icon(Icons.arrow_drop_down),
                  onTap: () async {
                    final id = await pickTarget(context, targets[card.id]);
                    if (id == null || !context.mounted) return;
                    update(() {
                      if (id.isEmpty) {
                        targets.remove(card.id);
                      } else {
                        targets[card.id] = id;
                      }
                    });
                  },
                ),
            ],
          );
        }),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: excluded.length == selection.sourceCount
                ? null
                : () => Navigator.pop(context, (
                    excluded: excluded,
                    targets: targets,
                  )),
            child: const Text('匹配并预览'),
          ),
        ],
      ),
    ),
  );
}

Widget _importChoiceList(int count, IndexedWidgetBuilder builder) => SizedBox(
  width: 440,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 480),
    child: ListView.builder(
      shrinkWrap: true,
      itemCount: count,
      itemBuilder: builder,
    ),
  ),
);

class _TripGroupClip extends CustomClipper<Rect> {
  const _TripGroupClip({required this.first, required this.last});

  final bool first, last;
  // Leave room for the 24dp corner and the card's soft shadow.
  static const outset = 48.0;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -outset,
    first ? -outset : 0,
    size.width + outset,
    size.height + (last ? outset : 0),
  );

  @override
  bool shouldReclip(_TripGroupClip old) =>
      first != old.first || last != old.last;
}

class _GalleryCollapsingHeaderDelegate extends SliverPersistentHeaderDelegate {
  _GalleryCollapsingHeaderDelegate({
    required this.expandedHeight,
    required this.compactHeight,
    required this.builder,
  });

  final double expandedHeight, compactHeight;
  final Widget Function(double) builder;

  @override
  double get maxExtent => expandedHeight;
  @override
  double get minExtent => compactHeight;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final distance = maxExtent - minExtent;
    final progress = distance <= 0
        ? 1.0
        : (shrinkOffset / distance).clamp(0.0, 1.0);
    return RepaintBoundary(child: SizedBox.expand(child: builder(progress)));
  }

  @override
  bool shouldRebuild(_GalleryCollapsingHeaderDelegate oldDelegate) => true;
}

/// Journey rows read as clock times; seconds only widen the row and add noise.
String _tripClock(String value) => value.replaceFirstMapped(
  RegExp(r'(\d{1,2}:\d{2}):\d{2}(?:\.\d+)?'),
  (match) => match[1]!,
);
