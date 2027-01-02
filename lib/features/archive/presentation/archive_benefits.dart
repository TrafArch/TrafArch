import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/local/local_card_models.dart';
import '../../../protocols/transit/tunion/tunion_codec.dart';
import '../../transit_analysis/cu_transaction_analysis.dart';
import '../../transit_analysis/monthly_benefits.dart';
import '../../transit_analysis/nanjing_transfers.dart';
import '../../transit_analysis/transaction_scene.dart';
import '../../transit_analysis/transfer_benefits.dart';
import '../../trips/cu_trip_presenter.dart';
import '../../trips/journey_presentation.dart';
import '../../trips/local_card_trip_presenter.dart';
import '../../trips/trip_card_presentation.dart';
import '../../trips/trip_entry_presenter.dart';
import '../application/archive_history.dart';
import '../application/cu_archive_projection.dart';
import 'archive_discount_evidence.dart';
import 'archive_journey_merge.dart';
import 'archive_record_presenter.dart';
import 'archive_trip_presenter.dart';

/// One instance per card projection. Only explanatory strings reach the index;
/// neither card evidence nor the ledger is mutated or reconstructed from text.
class ArchiveBenefits {
  ArchiveBenefits(this.batches);
  final List<ArchiveBatchEvidence> batches;
  late final _cuCities = CuArchiveProjection.issuerCities(batches);
  late final _aux = {
    for (final b in batches)
      if (b.decoded.snapshot case final snapshot?)
        b.id: ArchiveDiscountEvidence(snapshot),
  };
  final _rows = <BenefitRide, Map<String, dynamic>>{};
  final _suxin = <String, Map<int, BenefitRide>>{};

  void tunion(
    Map<String, dynamic> row,
    ArchiveJourney journey,
    Map<ArchiveJourneyEntry, ArchiveJourneyObservation> observations,
  ) {
    if (journey.isCrossCity ||
        journey.startsWithFareAdjustment ||
        row['facility'] != null) {
      return;
    }
    // One ticket can retain distinct captures, including a later read with
    // additional witnesses. Select one settlement per original batch, not
    // one for the whole ticket or one for every folded 18/1E/1A alias.
    final batches = <String, List<JourneyEvent<ArchiveJourneyEntry>>>{};
    for (final event in journey.events) {
      for (final id in event.sourceIds) {
        (batches[id] ??= []).add(event);
      }
    }
    final subtypes = <int>{};
    for (final batch in batches.entries) {
      _tuBatch(row, journey, observations, batch.key, batch.value, subtypes);
    }
    _resolvedScene(row, subtypes);
  }

  void _tuBatch(
    Map<String, dynamic> row,
    ArchiveJourney journey,
    Map<ArchiveJourneyEntry, ArchiveJourneyObservation> observations,
    String id,
    List<JourneyEvent<ArchiveJourneyEntry>> events,
    Set<int> subtypes,
  ) {
    final exit = journey.end != null;
    final event = exit
        ? events.where((e) => e.role == JourneyEventRole.exit).firstOrNull
        : events.first;
    if (event == null ||
        event.isWalletRecharge ||
        event.role == JourneyEventRole.fareAdjustment) {
      return;
    }
    final time = event.endpoint.time;
    final scope = event.scopeKey;
    final observation = observations[event.payload];
    if (time == null ||
        scope == null ||
        observation == null ||
        event.sourceIds.isEmpty) {
      return;
    }
    final record = observation.record;
    final fields = record.fields;
    if (record.isTunionRecharge ||
        record.context.currencyCode != 'CNY' ||
        record.context.minorUnitDigits != 2) {
      return;
    }
    // A verified display link may survive even when there is no balance
    // match in matchedProcess. Only reuse the presenter's unique 1E alias.
    final linkedCycle = events
        .where(
          (e) =>
              e.payload.source == ArchiveRecordKind.process &&
              e.scopeKey == scope &&
              e.cityCode == event.cityCode &&
              e.role == event.role &&
              e.endpoint.time == time,
        )
        .singleOrNull;
    final cycle = switch (record.kind) {
      ArchiveRecordKind.process => fields,
      ArchiveRecordKind.transaction =>
        fields['matchedProcess'] ??
            observations[linkedCycle?.payload]?.record.fields,
      _ => null,
    };
    String? field(String key) =>
        cycle is Map && cycle[key] is String ? cycle[key] as String : null;
    final side = observation.side;
    final terminal = fields[side == null ? 'terminalId' : '${side}TerminalId'];
    final amount = archiveRecordAmount(
      record,
      record.kind == ArchiveRecordKind.rail ? '${side}AmountFen' : 'amountFen',
    );
    final finished =
        event.role != JourneyEventRole.entry &&
        (exit ||
            event.role == JourneyEventRole.single ||
            (record.kind == ArchiveRecordKind.transaction &&
                fields['consume'] == true &&
                amount != null &&
                amount > 0) ||
            (cycle is Map && const {2, 4, 5, 6}.contains(cycle['typeCode'])));
    final raw = field('rawHex')?.replaceAll(RegExp(r'\s+'), '');
    // Do not use a stale paired cycle for single-record city markers.
    final stamp = civilStamp(time);
    final sameCycle =
        raw != null &&
        raw.length == 96 &&
        RegExp(r'^[0-9a-fA-F]+$').hasMatch(raw) &&
        raw.substring(2, 18).toUpperCase() ==
            field('terminalId')?.toUpperCase() &&
        raw.substring(50, 64) == stamp &&
        raw.substring(64, 68) == event.cityCode;
    final wallet =
        record.kind == ArchiveRecordKind.transaction &&
            fields['consume'] == true
        ? fields['rawHex']
        : null;
    final aux = _aux[id];
    final issuer = aux?.issuer;
    final shanghai =
        issuer == '2900' &&
        (event.cityCode == null || event.cityCode == '2900');
    final subtype = shanghai ? aux?.subtype(false, wallet, time) : null;
    if (subtype != null) subtypes.add(subtype);
    final scene = _rideScene(row['scene'], subtype);
    if (scene == null) return;
    final boarding =
        exit &&
            events.any(
              (e) =>
                  e.role == JourneyEventRole.entry &&
                  e.scopeKey == scope &&
                  e.endpoint.time == journey.start?.time,
            )
        ? journey.start?.time
        : null;
    // The start may be on the entry half of this ride. Preserve that
    // observation without submitting the entry as another paid journey.
    if (event.cityCode == '3040' && boarding != null) {
      for (final entry in events.where(
        (e) => e.role == JourneyEventRole.entry,
      )) {
        final source = observations[entry.payload]?.record;
        final data = source?.kind == ArchiveRecordKind.process
            ? source?.fields
            : source?.fields['matchedProcess'];
        if (data is! Map ||
            data['rawHex'] is! String ||
            entry.scopeKey != scope ||
            entry.cityCode != '3040') {
          continue;
        }
        final startRaw = (data['rawHex'] as String).replaceAll(
          RegExp(r'\s+'),
          '',
        );
        final start = boarding;
        final printed = start
            .toIso8601String()
            .substring(0, 19)
            .replaceAll(RegExp('[^0-9]'), '');
        if (startRaw.length != 96 ||
            startRaw.substring(50, 68) != '${printed}3040' ||
            startRaw.substring(84) != printed.substring(2)) {
          continue;
        }
        _rows[BenefitRide(
              scope: 'tu:$scope',
              batches: {id},
              time: start,
              scene: scene,
              city: '3040',
              issuer: record.cardCityCode,
              terminal: null,
              amountFen: null,
              isCu: false,
              rawHex: startRaw,
              finished: false,
            )] =
            row;
        break;
      }
    }
    final management = aux?.management;
    final type = issuer != null && sameCycle ? management?.$2 : null;
    final sideEvidence = shanghai
        ? aux?.shanghaiSide(false, wallet, time)
        : null;
    DateTime? start;
    if (issuer == event.cityCode &&
        (issuer == '2900' && type == 1 ||
            issuer == '3010' && const {1, 2}.contains(type))) {
      if (aux!.matchesStart(false, raw, time)) {
        start = time;
      } else if (boarding != null) {
        for (final entry in events.where(
          (e) =>
              e.role == JourneyEventRole.entry &&
              e.sourceIds.contains(id) &&
              e.scopeKey == scope &&
              e.cityCode == issuer,
        )) {
          final src = observations[entry.payload]?.record;
          final data = src?.kind == ArchiveRecordKind.process
              ? src?.fields
              : src?.fields['matchedProcess'];
          if (data is Map &&
              aux.matchesStart(false, data['rawHex'], boarding)) {
            start = boarding;
          }
        }
      }
    }
    _rows[BenefitRide(
          scope: 'tu:$scope',
          batches: {id},
          time: time,
          scene: scene,
          city: event.cityCode ?? (subtype != null ? '2900' : null),
          issuer: issuer ?? record.cardCityCode,
          managementCity: management?.$1,
          cardType: type,
          cuSubtype: subtype,
          transferStart: start,
          terminal:
              field('terminalId') ?? (terminal is String ? terminal : null),
          amountFen: amount,
          isCu: false,
          boarding: boarding,
          isExit: exit || sideEvidence?.exit == true,
          line: field('lineStationCode'),
          rawHex: sameCycle ? raw : null,
          sequence: event.sequence,
          finished:
              sideEvidence?.entry != true &&
              (finished ||
                  sideEvidence?.exit == true &&
                      amount == 0 &&
                      event.role != JourneyEventRole.entry),
        )] =
        row;
  }

  void cityUnion(
    Map<String, dynamic> row,
    JourneyPresentation<TripCardPresentation<CuTripSourceFilter>> journey,
    CuArchiveProjection projection,
    Map<TripCardPresentation<CuTripSourceFilter>, CuTransactionView> sources,
    Set<CuTransactionView> cny,
  ) {
    final event = journey.events.last;
    final source = sources[event.payload];
    final time = event.endpoint.time;
    if (source == null ||
        time == null ||
        !cny.contains(source) ||
        event.payload.info.isRecharge ||
        journey.isCrossCity) {
      return;
    }
    final ids = {
      for (final s
          in projection.sources[source] ?? const <ArchiveRecordSource>[])
        s.batchId,
    };
    final wallet =
        source.record.sfi == 0x18 &&
            source.record.kind == CityUnionTransactionKind.consumption
        ? source.record.rawHex
        : null;
    final types = <String, int>{};
    for (final id in ids) {
      if (_cuCities[id] != '2000' ||
          source.regionCode != null && source.regionCode != '2000') {
        continue;
      }
      final subtype = _aux[id]?.subtype(true, wallet, time);
      if (subtype != null) types[id] = subtype;
    }
    final originalScene = row['scene'];
    _resolvedScene(row, types.values);
    final amount = source.interpretedAmountFen?.abs();
    for (final id in ids) {
      final scene = _rideScene(originalScene, types[id]);
      if (scene == null) continue;
      final issuer = _cuCities[id];
      final sideEvidence = issuer == '2000'
          ? _aux[id]?.shanghaiSide(true, wallet, time)
          : null;
      final region = source.regionCode ?? (types[id] != null ? '2000' : null);
      final boarding =
          journey.end != null &&
              journey.events.any(
                (e) =>
                    e.role == JourneyEventRole.entry &&
                    e.endpoint.time == journey.start?.time &&
                    projection.sources[sources[e.payload]]?.any(
                          (s) => s.batchId == id,
                        ) ==
                        true,
              )
          ? journey.start?.time
          : null;
      final start =
          issuer == '2000' &&
          region == '2000' &&
          _aux[id]?.matchesStart(true, wallet, time) == true;
      _rows[BenefitRide(
            scope: 'cu',
            batches: {id},
            time: time,
            scene: scene,
            city: source.qingdaoMetro == null ? region : event.cityCode,
            issuer: issuer,
            transferStart: start ? time : null,
            cuSubtype: types[id],
            terminal: source.record.terminalHex,
            amountFen: amount,
            isCu: true,
            sequence: source.record.sequence,
            boarding: boarding,
            isExit:
                event.role == JourneyEventRole.exit ||
                sideEvidence?.exit == true,
            finished:
                sideEvidence?.entry != true &&
                event.role != JourneyEventRole.entry &&
                amount != null &&
                (amount > 0 ||
                    sideEvidence?.exit == true ||
                    event.role == JourneyEventRole.exit),
          )] =
          row;
    }
  }

  void local(
    Map<String, dynamic> row,
    LocalCardHistoryRecord local,
    ApduRecord trip,
    LocalTripProfile profile,
    TripEntryInfo info,
  ) {
    final city = switch (profile) {
      LocalTripProfile.shenzhen => '5180',
      LocalTripProfile.suxin => '2150',
      LocalTripProfile.beijing => '1000',
      _ => null,
    };
    final scene = info.sceneResult?.scene;
    if (city == null ||
        scene == null ||
        !info.isConsume ||
        info.isRecharge ||
        !hasLocalWalletAmount(trip, profile, local.walletCurrencyCode) ||
        local.fields['hasError'] == true) {
      return;
    }
    final body = local.fields['rawBody'] ?? local.fields['response'];
    if (body is! List ||
        body.length != 23 ||
        !body.every((b) => b is int && b >= 0 && b <= 255)) {
      return;
    }
    final bytes = body.cast<int>();
    final clock = TUnionCodec.parseBcdDateTime(
      bytes.sublist(16),
      utcOffsetMinutes: 0,
    );
    final szt = profile == LocalTripProfile.shenzhen;
    final amount = TUnionCodec.beInt(bytes, szt ? 5 : 6, szt ? 4 : 3);
    final pos = bytes.sublist(10, 16).map(TUnionCodec.hexByte).join();
    if (clock == null ||
        trip.timestamp.millisecondsSinceEpoch == 0 ||
        clock.difference(trip.timestamp).abs() > const Duration(hours: 14) ||
        bytes[9] != trip.posType ||
        amount != -trip.balanceDelta ||
        pos != trip.terminalHex?.toUpperCase()) {
      return;
    }
    final ride = BenefitRide(
      scope: 'local:${profile.name}',
      batches: {local.batchId},
      time: clock,
      scene: scene,
      city: city,
      issuer: city,
      terminal: pos,
      amountFen: amount,
      isCu: true,
      shenzhenLocal: szt,
      sequence: TUnionCodec.beInt(bytes, 0, 2),
    );
    _rows[ride] = row;
    if (profile == LocalTripProfile.suxin && scene == TransactionScene.metro) {
      (_suxin[local.batchId] ??= {})[trip.recordNumber] = ride;
    }
  }

  void apply() {
    final groups = <(String, String), List<BenefitRide>>{};
    for (final ride in _rows.keys) {
      if (ride.transferStart != null && ride.scene.carrierCode < 20) {
        _rows[ride]!['discountStartEvidence'] = ride.city == '3010'
            ? '南京 · 0x07 #1 起算时间与本程记录精确匹配到秒'
            : '上海 · 0x10 #2 月日时分唯一匹配本程记录';
      }
      for (final id in ride.batches) {
        (groups[(ride.scope, id)] ??= []).add(ride);
      }
    }
    for (final entry in groups.entries) {
      final (scope, id) = entry.key;
      final aux = _aux[id];
      if (aux == null) continue;
      final rides = entry.value;
      final tu = scope.startsWith('tu:');
      if (tu && aux.issuer == '3010') {
        rides.sort((a, b) => civilStamp(a.time).compareTo(civilStamp(b.time)));
        for (final e in nanjingTransfers(rides).entries) {
          _rows[e.key]!['discountEvidence'] = e.value;
        }
      }
      final city = tu
          ? aux.issuer
          : scope == 'cu'
          ? _cuCities[id]
          : scope == 'local:beijing'
          ? '1000'
          : null;
      if (city == null) continue;
      final total = tu
          ? aux.tuTotal
          : scope == 'cu'
          ? aux.cuTotal
          : aux.localTotal;
      if (total == null) continue;
      for (final e in monthlyBenefits(rides, total, city).entries) {
        _rows[e.key]!['monthlyEvidence'] = e.value;
      }
    }
    for (final entry in analyzeBenefits(_rows.keys.toList()).entries) {
      final flags = entry.value;
      _rows[entry.key]!.addAll({
        'transferEvidence': ?flags.transfer,
        'discountEvidence': ?flags.discount,
        'discountStartEvidence': ?flags.start,
      });
    }
    if (_suxin.isEmpty) return;
    for (final batch in batches) {
      final rides = _suxin[batch.id];
      final apps = batch.decoded.snapshot?.extensions['applicationEvidence'];
      if (rides == null || apps is! List) continue;
      final app = apps
          .whereType<Map>()
          .where((a) => a['appId'] == 'suzhou_suxin' && a['confirmed'] == true)
          .singleOrNull;
      final payload = app?['payload'];
      if (payload is! Map ||
          payload['kind'] != 'read_result' ||
          payload['currencyCode'] != 'CNY') {
        continue;
      }
      final profiles = payload['profiles'];
      final stats = payload['observations'];
      if (profiles is! List ||
          !profiles.contains('suxin') ||
          profiles.contains('cika') ||
          stats is! Map) {
        continue;
      }
      final count = stats['suxin.statsCount'];
      final stamp = stats['suxin.discountTime'];
      if (count is! int ||
          count < 16 ||
          count > 255 ||
          stamp is! String ||
          !stamp.endsWith('+08:00')) {
        continue;
      }
      final clock = DateTime.tryParse(stamp)
          ?.toUtc()
          .add(const Duration(hours: 8));
      if (clock == null ||
          '${clock.toIso8601String().substring(0, 19)}+08:00' != stamp) {
        continue;
      }
      // Only contiguous, newest-first slots can be rolled back. A missing
      // record or an unknown purse must not inflate the inferred ride number.
      for (var slot = 1; slot <= count - 15; slot++) {
        final ride = rides[slot];
        if (ride == null ||
            ride.time.isAfter(clock) ||
            ride.time.year != clock.year ||
            ride.time.month != clock.month ||
            (slot > 1 && !ride.time.isBefore(rides[slot - 1]!.time))) {
          break;
        }
        if (ride.amountFen! % 95 != 0) {
          _rows[ride]!['monthlyEvidence'] =
              '苏州 · 卡内 0x19 同月累计 $count 次，按连续地铁记录回推为第 ${count - slot + 1} 次，扣款非 95 分整数倍（推测）';
        }
      }
    }
  }
}

void _resolvedScene(Map<String, dynamic> row, Iterable<int> types) {
  final subtype = types.toSet().singleOrNull;
  final extra = shanghaiScene(subtype);
  if (extra != null && (row['scene'] == null || row['scene'] == 'unknown')) {
    row['scene'] = extra.name;
    row['sceneEvidence'] =
        '上海 · 0x07 附加子型 0x${TUnionCodec.hexByte(subtype!)}，与 0x18 交易时间匹配到秒';
  }
}

TransactionScene? _rideScene(Object? name, int? subtype) {
  if (name == null || name == 'unknown') {
    final extra = shanghaiScene(subtype) ?? TransactionScene.unknown;
    return extra == TransactionScene.unknown || extra.carrierCode < 20
        ? extra
        : null;
  }
  return TransactionScene.values
      .where((s) => s.name == name && s.carrierCode < 20)
      .firstOrNull;
}
