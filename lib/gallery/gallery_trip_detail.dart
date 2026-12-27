part of 'gallery_app.dart';

extension _GalleryTripDetail on _GalleryViewState {
  Widget _adaptiveTripDetail() {
    final trip = _entry.trip;
    if (trip == null) return _text('暂无可用行程信息', color: t.muted);

    // Field exports contain only the requested keys, not a full capture.
    if (trip['fieldJson'] case final Map<String, dynamic> fields) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _tripDetailFields([('导入来源', 'TrafArch 字段 JSON')]),
          SelectionArea(
            child: _tripDetailFields([
              for (final field in fields.entries)
                (
                  ArchiveExportField.fromKey(field.key)?.label ?? field.key,
                  field.value?.toString(),
                ),
            ], technical: true),
          ),
        ],
      );
    }

    final ticket = _tripSummary(trip);
    final kind = trip['kind'];
    final sources = (trip['sources'] as List?)?.whereType<String>();
    final amount = _recordedTripValue(trip['amount']);
    final terminals =
        trip['terminalNumbers'] as List<_GalleryTripTerminal>? ?? const [];
    final processEvidence =
        trip['processEvidence'] as List<_GalleryTripProcessSide>? ?? const [];
    final applicationEvidence =
        trip['applicationEvidence'] as List<(String, String)>? ?? const [];
    // Process and rail application records omit terminal fields by design.
    // A wallet paired with them can still have a genuinely missing terminal.
    const omittedTerminals = {'0x1E 过程记录', '0x1A 轨道记录'};
    final expectsTerminal = sources != null && sources.isNotEmpty
        ? sources.any((source) => !omittedTerminals.contains(source))
        : !omittedTerminals.contains(trip['source']);
    final visibleTerminals = [
      for (final terminal in terminals)
        if (!omittedTerminals.contains(terminal.$1)) terminal,
    ];
    final attributeTerminals =
        (sources?.length ?? 0) > 1 ||
        visibleTerminals.length > 1 ||
        trip['oneWay'] == false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ticket,
        _tripDetailFields([
          if (trip['dateRange'] case final String range)
            ('起止日期', range)
          else
            ('日期', _recordedTripValue(trip['isoDate'] ?? trip['date'])),
          (
            '记录来源',
            _recordedTripValue(sources?.join(' / ')) ??
                _recordedTripValue(trip['source']) ??
                '未记录',
          ),
          if (kind == 'recharge')
            ('交易类型', '充值')
          else
            (
              '交通方式',
              (trip['facility'] as TuTransitFacility?)?.modeLabel ??
                  _recordedTripValue(trip['mode']) ??
                  switch (kind) {
                    'rail' => '城市轨道交通',
                    'bus' => '公共汽电车',
                    _ => '其他',
                  },
            ),
          if (kind == 'recharge' || kind == 'other')
            ('交易时间', _recordedTripValue(trip['time'])),
          (
            '受理城市',
            trip['isCrossCity'] == true
                ? _recordedTripValue(trip['acceptingCities']) ?? '跨城'
                : _recordedTripValue(trip['city']) ?? '未记录',
          ),
          if (trip['entryOnly'] == true)
            ('记录类型', kind == 'rail' ? '进站记录' : '上车记录')
          else ...[
            if (trip.containsKey('fareAdjustmentAmount'))
              ('补票金额', _recordedTripValue(trip['fareAdjustmentAmount'])),
            (
              trip['amountLabel'] as String? ?? '交易金额',
              amount == null ? null : galleryDisplayAmount(amount),
            ),
            if (kind != 'event')
              ('交易后余额', _recordedTripValue(trip['balanceAfter'])),
          ],
          if (trip['balanceChangeNote'] case final String note) ('余额差说明', note),
        ]),
        // Keep terminal evidence selectable without expanding expert fields.
        SelectionArea(
          child: _tripDetailFields([
            if (visibleTerminals.isEmpty && expectsTerminal)
              ('终端编号', '未记录')
            else if (visibleTerminals.isNotEmpty && !attributeTerminals)
              ('终端编号', visibleTerminals.single.$3)
            else if (visibleTerminals.isNotEmpty) ...[
              ('终端编号', ''),
              for (final (source, operation, number) in visibleTerminals)
                ([source, ?operation].join(' · '), number),
            ],
            if (processEvidence.isNotEmpty) ...[
              ('0x1E 过程记录', ''),
              // Merged reads retain all witnesses. Collapse only identical
              // display groups here, not the underlying journey events.
              for (final (source, operation, type, line, station)
                  in processEvidence.toSet()) ...[
                ([source, ?operation, '类型'].join(' · '), type),
                if (line != null && line.trim().isNotEmpty)
                  ([source, ?operation, '线路'].join(' · '), line),
                if (station != null && station.trim().isNotEmpty)
                  ([source, ?operation, '站点'].join(' · '), station),
              ],
            ],
            for (final (label, value) in applicationEvidence) (label, value),
            if (trip['tuReaderDetails']
                case final List<(String, String)> fields) ...[
              ...fields,
              if (trip['tuReaderRaw'] case final String raw) ('交易原码', raw),
            ],
          ], technical: true),
        ),
      ],
    );
  }

  // Keep the trip summary and route above transaction fields.
  Widget _tripSummary(GalleryRecord trip) {
    final kind = trip['kind'];
    final city = _recordedTripValue(trip['city']);
    final mode =
        (trip['facility'] as TuTransitFacility?)?.modeLabel ??
        _recordedTripValue(trip['mode']) ??
        switch (kind) {
          'rail' => '城市轨道交通',
          'bus' => '公共汽电车',
          _ => null,
        };
    final amount = _recordedTripValue(trip['amount']);
    final displayAmount = amount == null || trip['entryOnly'] == true
        ? null
        : galleryDisplayAmount(amount);
    final cardType = _recordedTripValue(
      c.cards.where((card) => card.id == _entry.cardId).firstOrNull?.type,
    );
    final ride = kind == 'rail' || kind == 'bus';
    final path = ride ? trip : null;
    final operation = switch (kind) {
      'recharge' || 'event' || 'other' => _recordedTripValue(trip['title']),
      _ => null,
    };
    final summaryTitle = operation ?? mode ?? city;
    final metadata = [
      if (city != null && city != summaryTitle) city,
      ?cardType,
    ];
    final subtitle = _recordedTripValue(trip['sub']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (ride)
              _tripTransportIcon(trip)
            else
              Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(
                  switch (kind) {
                    'recharge' => Icons.account_balance_wallet_outlined,
                    'event' => Icons.login_rounded,
                    _ => Icons.receipt_long_outlined,
                  },
                  size: 24,
                  color: t.onTone,
                ),
              ),
            const SizedBox(width: 8),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                runSpacing: 8,
                children: [
                  if (summaryTitle != null || metadata.isNotEmpty)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (summaryTitle != null)
                          _text(summaryTitle, role: GalleryTypography.card),
                        if (metadata.isNotEmpty)
                          Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            children: [
                              for (final item in metadata)
                                _text(
                                  item,
                                  role: GalleryTypography.caption,
                                  color: t.muted,
                                ),
                            ],
                          ),
                      ],
                    ),
                  if (displayAmount != null)
                    _text(displayAmount, role: GalleryTypography.balance),
                ],
              ),
            ),
          ],
        ),
        if (path != null) ...[
          _gap(16),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: t.line),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: _tripSummaryPath(path),
            ),
          ),
          if (trip['foreign'] == true) ...[
            _gap(8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _chip('异地用卡'),
            ),
          ],
        ] else if (subtitle != null && subtitle != operation) ...[
          _gap(8),
          _text(subtitle, color: t.muted),
        ],
        _gap(16),
      ],
    );
  }

  Widget _tripSummaryPath(GalleryRecord trip) => _trip(trip, summaryOnly: true);

  Widget _tripDetailFields(
    List<(String, String?)> fields, {
    bool technical = false,
  }) => LayoutBuilder(
    builder: (_, constraints) {
      final labelWidth = math.min(
        constraints.maxWidth * .45,
        112 + 44 * _extraTextScale,
      );
      return Column(
        children: [
          for (final (index, (label, value)) in fields.indexed)
            Container(
              key: technical ? null : ValueKey('trip-detail-field-$label'),
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: technical || index > 0
                  ? BoxDecoration(
                      border: Border(top: BorderSide(color: t.line)),
                    )
                  : null,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: labelWidth,
                    child: _text(
                      label,
                      role: GalleryTypography.label,
                      color: t.muted,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _text(
                      value ?? '未知',
                      role: technical
                          ? GalleryTypography.caption
                          : GalleryTypography.field,
                      align: TextAlign.right,
                      mono: technical,
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

String? _recordedTripValue(Object? value) {
  final text = value?.toString();
  return text == null ||
          const {'', '—', '未知', '未记录', '日期未记录', '未知日期'}.contains(text.trim())
      ? null
      : text;
}
