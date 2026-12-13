part of 'gallery_app.dart';

extension _GalleryTripDetail on _GalleryViewState {
  Widget _adaptiveTripDetail() {
    final trip = _entry.trip;
    if (trip == null) return _text('暂无可用行程信息', color: t.muted);

    final kind = trip['kind'];
    final fields = trip['fieldJson'] as Map<String, dynamic>?;
    final sources =
        (trip['sources'] as List?)?.whereType<String>() ??
        [if (trip['source'] case final String source) source];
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
    final balance = _recordedTripValue(
      trip['balanceAfter'] ?? fields?['balance'],
    );
    final basic = <(String, String?)>[
      ('日期', _recordedTripValue(trip['isoDate'] ?? trip['date'])),
      ('记录来源', _recordedTripValue(sources.join(' / '))),
      if (fields != null) ('导入来源', 'TrafArch 字段 JSON'),
      if (mode != null && mode != '充值' && mode != '其他') ('交通方式', mode),
      if (!ride) ('交易时间', _recordedTripValue(trip['time'])),
      ('受理城市', city),
      if (kind != 'event' || displayAmount != null) ('交易金额', displayAmount),
      if (kind != 'event') ('交易后余额', balance),
    ];
    final subtitle = fields == null ? _recordedTripValue(trip['sub']) : null;
    final technical = _tripTechnicalFields(trip, fields);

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
              child: _trip(path, interactive: false, detailPath: true),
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
        _text('交易信息', role: GalleryTypography.section),
        _gap(4),
        _tripDetailFields(basic),
        if (technical.isNotEmpty) ...[
          _gap(16),
          _text('技术信息', role: GalleryTypography.label, color: t.muted),
          _gap(4),
          SelectionArea(child: _tripDetailFields(technical, technical: true)),
        ],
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
          for (final (label, value) in fields)
            Container(
              key: technical ? null : ValueKey('trip-detail-field-$label'),
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.line)),
              ),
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

List<(String, String?)> _tripTechnicalFields(
  GalleryRecord trip,
  Map<String, dynamic>? imported,
) {
  final sources = trip['sources'] as List?;
  final terminals =
      trip['terminalNumbers'] as List<_GalleryTripTerminal>? ?? const [];
  final attributeTerminals =
      (sources?.length ?? 0) > 1 ||
      terminals.length > 1 ||
      trip['oneWay'] == false;
  final evidence = <(String, String?)>{
    if (terminals.isNotEmpty && !attributeTerminals)
      ('终端编号', terminals.single.$3)
    else if (terminals.isNotEmpty) ...[
      ('终端编号', ''),
      for (final (source, operation, number) in terminals)
        ([source, ?operation].join(' · '), number),
    ],
  };

  void addFields(Object? fields, {String? source}) {
    if (fields is! List) return;
    for (final field in fields) {
      if (field is! List || field.length != 2 || field.first is! String) {
        continue;
      }
      final label = field.first as String;
      final value = _recordedTripValue(field.last);
      if (value == null) continue;
      final displayedValue = switch (label) {
        '金额' || '交易金额' => trip['amount'],
        '交易后余额' => trip['balanceAfter'],
        '城市' => trip['city'],
        '交易时间' => trip['time'],
        _ => null,
      };
      if (displayedValue == value) continue;
      if (const {
            '终端编号', '终端原始编码', '终端 HEX', '进入终端', '离开终端',
          }.contains(label) &&
          (!_isRecordedTripTerminal(value) ||
              terminals.any((item) => item.$3 == value))) {
        continue;
      }
      if (source != null && label == '交易序号') {
        final operations = {
          for (final (label, operation, _) in terminals)
            if (label == source && operation != null) operation,
        };
        final operation = operations.length == 1 ? operations.single : null;
        final sequenceLabel = switch (operation) {
          '进站' || '上车' || '出站' || '下车' => '$operation交易编号',
          _ => label,
        };
        evidence.add(('$source · $sequenceLabel', value));
      } else {
        evidence.add((label, value));
      }
    }
  }

  final events = (trip['events'] as List?)?.whereType<Map>();
  if (events == null || events.isEmpty) {
    addFields(trip['infoFields']);
  } else {
    for (final event in events) {
      addFields(event['fields'], source: event['source'] as String?);
    }
  }
  if (trip['tuReaderDetails'] case final List<(String, String)> fields) {
    evidence.addAll(fields);
  }
  if (_recordedTripValue(trip['tuReaderRaw'] ?? trip['rawHex'])
      case final raw?) {
    evidence.add(('交易原码', raw));
  }
  if (imported != null) {
    for (final field in imported.entries) {
      evidence.add((
        ArchiveExportField.fromKey(field.key)?.label ?? field.key,
        field.value?.toString(),
      ));
    }
  }
  if (imported == null &&
      terminals.isEmpty &&
      !evidence.any((field) => field.$1 == '终端编号')) {
    return [('终端编号', '未记录'), ...evidence];
  }
  return evidence.toList(growable: false);
}
