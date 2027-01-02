import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/local/local_card_models.dart';
import '../../../protocols/transit/tunion/tunion_codec.dart';
import '../../transit_analysis/cu_transaction_analysis.dart';
import '../../transit_analysis/transaction_scene.dart';
import '../../transit_analysis/transfer_benefits.dart';
import '../../trips/cu_trip_presenter.dart';
import '../../trips/journey_presentation.dart';
import '../../trips/local_card_trip_presenter.dart';
import '../../trips/trip_card_presentation.dart';
import '../../trips/trip_entry_presenter.dart';
import '../application/archive_history.dart';
import '../application/cu_archive_projection.dart';
import 'archive_journey_merge.dart';
import 'archive_record_presenter.dart';
import 'archive_trip_presenter.dart';

/// One instance per card projection. Only explanatory strings reach the index;
/// neither card evidence nor the ledger is mutated or reconstructed from text.
class ArchiveBenefits {
  ArchiveBenefits(this.batches);
  final List<ArchiveBatchEvidence> batches;
  late final _cuCities = CuArchiveProjection.issuerCities(batches);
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
    // Select the charged side once, not each of the folded 18/1E/1A witnesses.
    final exit = journey.end != null;
    final event = exit
        ? journey.events
              .where((e) => e.role == JourneyEventRole.exit)
              .firstOrNull
        : journey.events.first;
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
    final scene = _scene(row);
    if (scene == null ||
        record.isTunionRecharge ||
        record.context.currencyCode != 'CNY' ||
        record.context.minorUnitDigits != 2) {
      return;
    }
    final cycle = switch (record.kind) {
      ArchiveRecordKind.process => fields,
      ArchiveRecordKind.transaction => fields['matchedProcess'],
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
    final stamp = time
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(RegExp('[^0-9]'), '');
    final sameCycle =
        raw != null &&
        raw.length == 96 &&
        raw.substring(2, 18).toUpperCase() ==
            field('terminalId')?.toUpperCase() &&
        raw.substring(50, 64) == stamp &&
        raw.substring(64, 68) == event.cityCode;
    // The start may be on the entry half of this ride. Preserve that
    // observation without submitting the entry as another paid journey.
    if (exit && event.cityCode == '3040' && journey.start?.time != null) {
      for (final entry in journey.events.where(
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
        final start = journey.start!.time!;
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
              batches: entry.sourceIds.intersection(event.sourceIds),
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
    _rows[BenefitRide(
          scope: 'tu:$scope',
          batches: event.sourceIds,
          time: time,
          scene: scene,
          city: event.cityCode,
          issuer: record.cardCityCode,
          terminal:
              field('terminalId') ?? (terminal is String ? terminal : null),
          amountFen: amount,
          isCu: false,
          boarding: exit ? journey.start?.time : null,
          isExit: exit,
          line: field('lineStationCode'),
          rawHex: sameCycle ? raw : null,
          sequence: event.sequence,
          finished: finished,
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
    final scene = _scene(row);
    if (source == null ||
        time == null ||
        scene == null ||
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
    final issuer = ids.map((id) => _cuCities[id]).toSet().singleOrNull;
    final amount = source.interpretedAmountFen?.abs();
    _rows[BenefitRide(
          scope: 'cu',
          batches: ids,
          time: time,
          scene: scene,
          city: source.qingdaoMetro == null
              ? source.regionCode
              : event.cityCode,
          issuer: issuer,
          terminal: source.record.terminalHex,
          amountFen: amount,
          isCu: true,
          sequence: source.record.sequence,
          boarding: journey.end == null ? null : journey.start?.time,
          isExit: event.role == JourneyEventRole.exit,
          finished:
              event.role != JourneyEventRole.entry &&
              amount != null &&
              amount > 0,
        )] =
        row;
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

TransactionScene? _scene(Map<String, dynamic> row) {
  final name = row['scene'];
  return name == null
      ? null
      : TransactionScene.values
            .where((s) => s.name == name && s.carrierCode < 20)
            .firstOrNull;
}
