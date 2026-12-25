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

    final kind = trip['kind'];
    final sources = (trip['sources'] as List?)?.whereType<String>();
    final amount = _recordedTripValue(trip['amount']);
    final terminals =
        trip['terminalNumbers'] as List<_GalleryTripTerminal>? ?? const [];
    final processEvidence =
        trip['processEvidence'] as List<_GalleryTripProcessSide>? ?? const [];
    final applicationEvidence =
        trip['applicationEvidence'] as List<(String, String)>? ?? const [];
    final attributeTerminals =
        (sources?.length ?? 0) > 1 ||
        terminals.length > 1 ||
        trip['oneWay'] == false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
            if (terminals.isEmpty)
              ('终端编号', '未记录')
            else if (!attributeTerminals)
              ('终端编号', terminals.single.$3)
            else ...[
              ('终端编号', ''),
              for (final (source, operation, number) in terminals)
                ([source, ?operation].join(' · '), number),
            ],
            if (processEvidence.isNotEmpty) ...[
              ('0x1E 过程记录', ''),
              for (final (source, operation, type, line, station)
                  in processEvidence) ...[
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
