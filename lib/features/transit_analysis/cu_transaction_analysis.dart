import '../../protocols/bytes.dart' show formatHexByte;
import '../../protocols/transit/city_union/city_union_codec.dart';
import '../../protocols/transit/city_union/city_union_models.dart';
import '../../protocols/transit/city_union/qingdao_metro_tap.dart';
import '../reference_data/data/city_union_lookup_rules.dart';
import '../reference_data/data/tunion_knowledge_base.dart';
import '../reference_data/domain/reference_match.dart';
import '../reference_data/domain/station_codes.dart';
import 'legacy_cu_terminal.dart';
import 'src/transaction_order.dart';

typedef CuMetroLink = ({String id, bool isEntry});
typedef QingdaoMetroLink = CuMetroLink;

Set<String> completeQingdaoMetroLinks(Iterable<CuTransactionView> views) =>
    _completeLinks(views.map((view) => view.qingdaoMetro));

Set<String> completeCuMetroLinks(Iterable<CuTransactionView> views) =>
    _completeLinks(views.map((view) => view.metroLink));

Set<String> _completeLinks(Iterable<CuMetroLink?> links) {
  final roles = <String, List<bool>>{};
  for (final link in links.nonNulls) {
    roles.putIfAbsent(link.id, () => []).add(link.isEntry);
  }
  return {
    for (final group in roles.entries)
      if (group.value.length == 2 && group.value.first != group.value.last)
        group.key,
  };
}

/// CU keeps its own records and namespace; no TU transaction or fare decoder
/// participates. Unknown amount units and missing classifications remain raw.
class CuTransactionView {
  const CuTransactionView({
    required this.record,
    required this.location,
    this.transactionTime,
    this.regionCode,
    this.regionName,
    this.carrier,
    this.qingdaoMetro,
    this.inferredMetro,
  });

  final CityUnionWalletTransaction record;
  final DateTime? transactionTime;
  final String? regionCode;
  final String? regionName;
  final int? carrier;
  final QingdaoMetroLink? qingdaoMetro;

  /// Inferred only from two independently classified local rail operations.
  /// Never treat this as a clock read from Qingdao's 0x19 file.
  final CuMetroLink? inferredMetro;
  CuMetroLink? get metroLink => qingdaoMetro ?? inferredMetro;
  final ReferenceMatch<StationCodeEntry> location;

  CuTransactionView withQingdaoMetro(QingdaoMetroLink? evidence) =>
      withMetro(qingdao: evidence);

  CuTransactionView withMetro({CuMetroLink? qingdao, CuMetroLink? inferred}) =>
      CuTransactionView(
        record: record,
        location: location,
        transactionTime: transactionTime,
        regionCode: regionCode,
        regionName: regionName,
        carrier: carrier,
        qingdaoMetro: qingdao,
        inferredMetro: inferred,
      );

  String get kindLabel => switch (record.kind) {
    CityUnionTransactionKind.consumption => '消费',
    CityUnionTransactionKind.recharge => '充值',
    CityUnionTransactionKind.foreignConsumption => '异地消费',
  };

  String get sourceLabel =>
      'CU 0x${formatHexByte(record.sfi)}'
      '${record.recordNumber == null ? '' : ' #${record.recordNumber}'}';

  String get timeLabel => transactionTime == null
      ? '交易时间未知'
      : '${record.transactionDate} ${record.transactionTime}';

  /// CU encodes the calendar date independently of the clock. Invalid BCD
  /// diagnostics can also appear here, so only use a verified ISO day.
  String? get recordedDay {
    final date = record.transactionDate;
    if (date == null || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date)) {
      return null;
    }
    return CityUnionCodec.isValidDateDigits(date.replaceAll('-', ''))
        ? date
        : null;
  }

  String get locationLabel =>
      location.value?.displayLabel ??
      switch (location.status) {
        ReferenceMatchStatus.ambiguous => '地点存在歧义',
        ReferenceMatchStatus.unavailable => '参考数据不可用',
        _ => '地点未匹配',
      };

  int? get interpretedAmountFen => record.interpretedAmountFen;

  String? amountText() {
    final fen = interpretedAmountFen;
    if (fen == null) return null;
    final sign = record.kind == CityUnionTransactionKind.recharge ? '+' : '-';
    return '$sign¥${(fen.abs() / 100).toStringAsFixed(2)}';
  }
}

DateTime? _transactionTime(CityUnionWalletTransaction record) =>
    CityUnionLookupRules.transactionTime(
      record.transactionDate,
      record.transactionTime,
    );

List<CuTransactionView> analyzeCuTransactions(
  Iterable<CityUnionFileView> files,
  KnowledgeBase knowledge,
) {
  final results = <CuTransactionView>[];
  final metro = _matchLatestQingdaoMetro(files);
  final public = files.whereType<CjT331PublicInfo>().singleOrNull;
  final legacy = public?.walletProfile == CuWalletProfile.chongqingLegacy;
  for (final record in files.whereType<CityUnionWalletTransaction>()) {
    final time = _transactionTime(record);
    if (legacy && record.kind != CityUnionTransactionKind.recharge) {
      final terminal = resolveLegacyCuTerminal(
        knowledge,
        public!,
        record,
        time,
      );
      results.add(
        CuTransactionView(
          record: record,
          transactionTime: time,
          regionCode: terminal.region,
          regionName: terminal.region == null
              ? null
              : knowledge.cuCities?.lookup(terminal.region!)?.name,
          carrier: terminal.carrier,
          location: terminal.location,
        ),
      );
      continue;
    }
    // Issuer city is not proof of the transaction's accepting region. Only an
    // independently recognized terminal classification can establish it here.
    final link = metro[record];
    final identity = CityUnionLookupRules.identifyTerminal(record.terminalHex);
    final region = identity?.regionCode;
    final isRecharge = record.kind == CityUnionTransactionKind.recharge;
    final match = isRecharge || identity == null || region == null
        ? ReferenceMatch<StationCodeEntry>(
            ReferenceMatchStatus.unknown,
            const [],
            issue: isRecharge ? null : '缺少已核实的交易地区分类',
          )
        : knowledge.cuTerminals.resolve(
            identity.terminal,
            CuLookupContext(
              regionCode: region,
              decodedCarrierType: identity.carrier,
              transactionTime: time,
              busLookupEnabled: true,
            ),
          );
    results.add(
      CuTransactionView(
        record: record,
        location: match,
        transactionTime: time,
        regionCode: region,
        carrier: identity?.carrier,
        qingdaoMetro: link,
      ),
    );
  }
  final ordered = newestTransactions(results, (view) => view.transactionTime);
  if (!legacy) return ordered;
  final links = inferCuMetroPairs(ordered);
  return List.unmodifiable([
    for (final row in ordered)
      if (links[row] case final link?) row.withMetro(inferred: link) else row,
  ]);
}

/// L0.d.e distinguishes zero-value boarding and paid alighting only after
/// establishing rail. L0.d.b bounds a ride by 12 hours. Require chronological,
/// physical AND counter adjacency within this capture before combining sides.
Map<CuTransactionView, CuMetroLink> inferCuMetroPairs(
  List<CuTransactionView> newestFirst,
) {
  final links = <CuTransactionView, CuMetroLink>{};
  final sequences = <int, int>{};
  final slots = <int, int>{};
  final clocks = <DateTime, int>{};
  for (final row in newestFirst) {
    if (row.record.sfi == 0x18) {
      sequences.update(row.record.sequence, (v) => v + 1, ifAbsent: () => 1);
      if (row.record.recordNumber case final slot?) {
        slots.update(slot, (v) => v + 1, ifAbsent: () => 1);
      }
    }
    if (row.transactionTime case final time?) {
      clocks.update(time, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  bool rail(CuTransactionView row) =>
      row.record.sfi == 0x18 &&
      row.record.kind == CityUnionTransactionKind.consumption &&
      row.carrier == 2 &&
      row.regionCode != null &&
      row.location.value?.kind == 'metro' &&
      (row.record.recordNumber ?? 0) >= 1 &&
      row.record.recordNumber! <= 31 &&
      slots[row.record.recordNumber] == 1 &&
      sequences[row.record.sequence] == 1 &&
      clocks[row.transactionTime] == 1;
  String raw(CuTransactionView row) =>
      row.record.rawHex.replaceAll(' ', '').toUpperCase();
  for (var i = 1; i < newestFirst.length; i++) {
    final entry = newestFirst[i];
    final exit = newestFirst[i - 1];
    if (!rail(entry) ||
        !rail(exit) ||
        entry.regionCode != exit.regionCode ||
        entry.record.terminalHex == exit.record.terminalHex ||
        entry.interpretedAmountFen != 0 ||
        (exit.interpretedAmountFen ?? 0) >= 0 ||
        exit.record.sequence != (entry.record.sequence + 1) % 0x10000 ||
        entry.record.recordNumber != exit.record.recordNumber! + 1) {
      continue;
    }
    final elapsed = exit.transactionTime!.difference(entry.transactionTime!);
    if (elapsed <= Duration.zero || elapsed > const Duration(hours: 12)) {
      continue;
    }
    final id = '${raw(entry)}/${raw(exit)}';
    links[entry] = (id: id, isEntry: true);
    links[exit] = (id: id, isEntry: false);
  }
  return links;
}

/// Only the vendor-specific latest in/out clocks can establish direction.
/// Require unique matches and adjacent original wallet positions and sequence.
Map<CityUnionWalletTransaction, QingdaoMetroLink> _matchLatestQingdaoMetro(
  Iterable<CityUnionFileView> files,
) {
  final taps = files.whereType<QingdaoMetroTap>();
  final inClock = taps.where((tap) => tap.isEntry).singleOrNull?.clock;
  final outClock = taps.where((tap) => !tap.isEntry).singleOrNull?.clock;
  if (inClock == null || outClock == null || inClock.compareTo(outClock) >= 0) {
    return const {};
  }
  final rows = files.whereType<CityUnionWalletTransaction>().where(
    (record) => record.sfi == CityUnionFileIds.walletLocalConsumption,
  );
  String raw(CityUnionWalletTransaction record) =>
      record.rawHex.replaceAll(' ', '');
  CityUnionWalletTransaction? match(String clock) => rows.where((record) {
    final hex = raw(record);
    return hex.length == 46 && hex.endsWith(clock);
  }).singleOrNull;
  final entry = match(inClock);
  final exit = match(outClock);
  if (entry == null ||
      exit == null ||
      entry.kind != CityUnionTransactionKind.consumption ||
      exit.kind != CityUnionTransactionKind.consumption ||
      entry.amountRaw != 0 ||
      exit.amountRaw <= 0 ||
      exit.sequence != (entry.sequence + 1) % 0x10000 ||
      exit.recordNumber == null ||
      entry.recordNumber != exit.recordNumber! + 1) {
    return const {};
  }
  final from = _transactionTime(entry);
  final to = _transactionTime(exit);
  if (from == null ||
      to == null ||
      to.difference(from) > const Duration(hours: 24)) {
    return const {};
  }
  final id = '${raw(entry)}/${raw(exit)}';
  return {entry: (id: id, isEntry: true), exit: (id: id, isEntry: false)};
}
