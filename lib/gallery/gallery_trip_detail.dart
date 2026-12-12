part of 'gallery_app.dart';

extension _GalleryTripDetail on _GalleryViewState {
  Widget _adaptiveTripDetail() {
    final trip = _entry.trip;
    if (trip == null) return _text('暂无可用行程信息', color: t.muted);

    final drawer = _GalleryModalLayout.resolve(
      context,
      GalleryOverlay.trip,
    ).isDrawer;
    final ticket = drawer ? _drawerTripTicket(trip) : null;
    // Field exports contain only the requested keys, not a full capture.
    if (trip['fieldJson'] case final Map<String, dynamic> fields) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?ticket,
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

    final kind = trip['kind'];
    final sources = (trip['sources'] as List?)?.whereType<String>();
    final amount = _recordedTripValue(trip['amount']);
    final terminals =
        trip['terminalNumbers'] as List<_GalleryTripTerminal>? ?? const [];
    final attributeTerminals =
        (sources?.length ?? 0) > 1 ||
        terminals.length > 1 ||
        trip['oneWay'] == false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?ticket,
        _tripDetailFields([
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
          ('受理城市', _recordedTripValue(trip['city']) ?? '未记录'),
          ('交易金额', amount == null ? null : galleryDisplayAmount(amount)),
          if (kind != 'event')
            ('交易后余额', _recordedTripValue(trip['balanceAfter'])),
        ]),
        // Keep terminal evidence selectable without expanding expert fields.
        SelectionArea(
          child: _tripDetailFields([
            if (terminals.isEmpty)
              ('终端编号', '未记录')
            else if (!attributeTerminals)
              ('终端编号', terminals.single.$3)
            else ...[
              ('终端编号', ''),
              for (final (source, operation, number) in terminals)
                ([source, ?operation].join(' · '), number),
            ],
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

  // Keep the existing wide-screen summary and route, including partial
  // imported paths. The bottom sheet starts directly with its fields.
  Widget _drawerTripTicket(GalleryRecord trip) {
    final kind = trip['kind'];
    final fields = trip['fieldJson'] as Map<String, dynamic>?;
    final city = _recordedTripValue(trip['city'] ?? fields?['city']);
    final mode =
        (trip['facility'] as TuTransitFacility?)?.modeLabel ??
        _recordedTripValue(trip['mode']) ??
        switch (kind) {
          'rail' => '城市轨道交通',
          'bus' => '公共汽电车',
          _ => null,
        };
    final amount = _recordedTripValue(trip['amount']);
    final displayAmount = amount == null ? null : galleryDisplayAmount(amount);
    final cardType = _recordedTripValue(
      c.cards.where((card) => card.id == _entry.cardId).firstOrNull?.type,
    );
    final ride = kind == 'rail' || kind == 'bus';
    final path = ride ? trip : _importedTripPath(fields);
    final operation = switch (kind) {
      'recharge' || 'event' || 'other' => _recordedTripValue(trip['title']),
      _ => null,
    };
    final summaryTitle = operation ?? mode ?? city;
    final metadata = [
      if (city != null && city != summaryTitle) city,
      ?cardType,
    ];
    final subtitle = fields == null ? _recordedTripValue(trip['sub']) : null;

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
              child: _trip(path, interactive: false),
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

GalleryRecord? _importedTripPath(Map<String, dynamic>? fields) {
  if (fields == null) return null;
  final entryTime = _recordedTripValue(fields['entry_time']);
  final entryLine = _recordedTripValue(fields['entry_line']);
  final entryStation = _recordedTripValue(fields['entry_station']);
  final exitTime = _recordedTripValue(fields['exit_time']);
  final exitLine = _recordedTripValue(fields['exit_line']);
  final exitStation = _recordedTripValue(fields['exit_station']);
  final hasEntry =
      entryTime != null || entryLine != null || entryStation != null;
  final hasExit = exitTime != null || exitLine != null || exitStation != null;
  if (!hasEntry && !hasExit) return null;
  return {
    'oneWay': !hasEntry || !hasExit,
    'entryTime': entryTime,
    'entryLine': entryLine,
    'entryStation': entryStation,
    'exitTime': exitTime,
    'exitLine': exitLine,
    'exitStation': exitStation,
  };
}

String? _recordedTripValue(Object? value) {
  final text = value?.toString();
  return text == null ||
          const {'', '—', '未知', '未记录', '日期未记录', '未知日期'}.contains(text.trim())
      ? null
      : text;
}
