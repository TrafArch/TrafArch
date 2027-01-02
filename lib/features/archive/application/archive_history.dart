import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;

import '../../../protocols/bytes.dart' show bytesEqual;
import '../../../protocols/transit/card_parser.dart' show CardParserIds;
import '../../../protocols/transit/local/card_aid.dart' show CardAid;
import '../../../protocols/transit/local/cards/lingnan_tong.dart';
import '../../../protocols/transit/local/cards/tft_local_card.dart';
import '../../../protocols/transit/local/local_card_models.dart'
    show currentLocalCardLabel, suzhouCitizenCardName, tuIdentityDigits;
import '../../../protocols/transit/local/local_hex.dart';
import '../../../protocols/transit/tunion/tunion_models.dart'
    show TUnionTripRecord;
import '../../../protocols/transit/tunion/tunion_process_parser.dart';
import '../../../protocols/transit/tunion/tunion_trip_matcher.dart';
import '../domain/captured_archive_time.dart';
import '../data/app_database.dart';
import '../data/src/archive_queries.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_session_snapshot.dart';
import '../data/card_repository.dart';
import '../domain/archive_balance.dart';
import '../domain/card_types.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../domain/captured_transaction_balance.dart';
import 'archive_card_expiry.dart';
import 'macau_pass_archive_record.dart';
import 'tft_archive_mirrors.dart';

enum ArchiveRecordKind { transaction, rail, bus, process }

class ArchiveBatchEvidence {
  final String id;
  final int readAt;
  final int storedParseVersion;
  final String origin;
  final String timeSource;
  final SnapshotDecodeResult decoded;
  final List<SnapshotIssue> issues;

  const ArchiveBatchEvidence({
    required this.id,
    required this.readAt,
    required this.storedParseVersion,
    required this.origin,
    required this.timeSource,
    required this.decoded,
    required this.issues,
  });
}

class ArchiveRecordSource {
  final String batchId;
  final String path;
  final int capturedParseVersion;
  final Object? provenance;
  final Object? busDisplay;
  const ArchiveRecordSource(
    this.batchId,
    this.path,
    this.capturedParseVersion,
    this.provenance, {
    this.busDisplay,
  });
}

/// A display record keeps its captured context and every batch attribution.
/// The immutable batch JSON remains authoritative; this is projection v1.
class ArchiveHistoryRecord {
  final ArchiveRecordKind kind;
  final Map<String, dynamic> fields;
  final ArchiveContext context;
  final String? cardCityCode;
  final List<ArchiveRecordSource> sources;
  const ArchiveHistoryRecord({
    required this.kind,
    required this.fields,
    required this.context,
    this.cardCityCode,
    required this.sources,
  });

  /// Count identical slots in one capture, but not a second observation of
  /// the same slot. A journey can also prove repeats across distinct rows.
  int occurrenceCount({Set<(String, String)>? excluding}) {
    if (sources.isEmpty) return 1;
    if (sources.length == 1) {
      final source = sources.single;
      return excluding?.contains((source.batchId, source.path)) == true ? 0 : 1;
    }
    final byBatch = <String, int>{};
    var count = 0;
    for (final source in sources) {
      if (excluding?.contains((source.batchId, source.path)) == true) continue;
      final n = (byBatch[source.batchId] ?? 0) + 1;
      byBatch[source.batchId] = n;
      if (n > count) count = n;
    }
    return count;
  }

  int? get _timeMillis {
    final millis = fields['time'] ?? fields['exitTime'] ?? fields['entryTime'];
    return millis is int ? millis : null;
  }

  DateTime? get time {
    final millis = _timeMillis;
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  String? capturedDisplay(String key, {String? side}) =>
      _displayLabel(fields['capturedDisplay'], key, side) ??
      agreedBusLabel(key, side: side);

  String? agreedBusLabel(String key, {required String? side}) {
    if (kind != ArchiveRecordKind.bus || side == null || sources.length < 2) {
      return null;
    }
    final code = switch (key) {
      'station' ||
      'locationCityCode' ||
      'locationCityName' => fields['${side}StationCode'],
      'line' => fields['${side}LineCode'],
      _ => null,
    };
    if (code is! String || code.trim().isEmpty) return null;
    // Aggregate sources already agree on the raw endpoint, context and record.
    // Compare names per field so a disputed station does not hide a known line.
    if (key == 'locationCityName' &&
        agreedBusLabel('locationCityCode', side: side) == null) {
      return null;
    }
    return {
      for (final source in sources) ?_displayLabel(source.busDisplay, key, side),
    }.singleOrNull;
  }

  static String? _displayLabel(Object? display, String key, String? side) {
    final endpoint = display is Map
        ? (side == null ? display : display[side])
        : null;
    if (endpoint is! Map) return null;
    final cityCode = endpoint['locationCityCode'];
    if (key == 'locationCityName' &&
        (cityCode is! String || cityCode.trim().isEmpty)) {
      return null;
    }
    final value = endpoint[key];
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  bool get isTunionRecharge => switch (kind) {
    ArchiveRecordKind.transaction => fields['typeName'] == '充值',
    ArchiveRecordKind.process => switch (fields['typeCode']) {
      final int code => TUnionTripRecord.isRechargeType(code),
      _ => false,
    },
    _ => false,
  };

  bool get isShanghaiWalletRecharge {
    if (kind != ArchiveRecordKind.transaction ||
        !isTunionRecharge ||
        !context.isShanghaiTunionWallet) {
      return false;
    }
    final raw = _evidenceHex(fields['rawHex']);
    return raw != null && raw.length == 46 && raw.substring(18, 20) == '02';
  }
}

const _localSections = [
  'lingnanTong',
  'shenzhenTong',
  'macauPass',
  'localCardTrips',
];

const _legacyProfiles = {
  suzhouCitizenCardName: 'suzhou_suxin',
  '苏州·计次卡': 'suzhou_cika',
  '深圳通': 'shenzhen',
  '武汉通': 'wuhan',
  '北京互通卡': 'beijing',
  '天府通': 'tft',
};

class LocalCardHistoryRecord {
  bool get isLocalTrip => _localSections.contains(cardType);

  final String cardType;
  final Map<String, dynamic> fields;
  final String batchId;
  final String? walletCurrencyCode;

  const LocalCardHistoryRecord({
    required this.cardType,
    required this.fields,
    required this.batchId,
    this.walletCurrencyCode,
  });
}

class ArchiveHistoryResult {
  static const projectionVersion = 1;
  final SavedCard? card;
  final List<ArchiveBatchEvidence> batches;
  final List<ArchiveHistoryRecord> records;
  final List<LocalCardHistoryRecord> localCardRecords;
  final List<Map<String, dynamic>> importedRecords;
  // A linked TU-Reader archive may itself be a field import. Its records
  // follow the native archive's rows in the combined, in-memory ledger.
  final int? linkedFieldOffset;
  final Map<String, dynamic> cardExtensions;
  final SnapshotDecodeResult? latestCapture;
  final int? balanceObservedAt;
  final Object? documentReadIssue;

  const ArchiveHistoryResult({
    required this.card,
    this.batches = const [],
    this.records = const [],
    this.localCardRecords = const [],
    this.importedRecords = const [],
    this.linkedFieldOffset,
    this.cardExtensions = const {},
    this.latestCapture,
    this.balanceObservedAt,
    this.documentReadIssue,
  });

  bool get missing => card == null;

  int? get fieldOffset =>
      card?.cardType == CardTypes.importedJson ? 0 : linkedFieldOffset;

  bool isFieldRecord(int index) {
    final first = fieldOffset;
    if (first == null || index < first) return false;
    final row = importedRecords[index];
    return !row.containsKey('tu_reader_originals') &&
        !row.containsKey('tu_reader_wallet_transaction');
  }

  /// An empty projection is conclusive only when every retained Macau Pass
  /// capture observed the history file, including initialized legacy slots.
  bool get hasUnobservedMacauPassHistory {
    final type =
        card?.cardType ?? latestCapture?.snapshot?.context.displayCardType;
    if (type != CardTypes.macauPass) return false;
    if (batches.isEmpty) return card?.transactionCount != 0;
    return batches.any(
      (batch) => !macauPassHistoryObserved(batch.decoded.snapshot),
    );
  }

  DateTime? get expiryDate {
    // Batches include the saved summary and are ordered newest first.
    final primary =
        latestCapture?.snapshot ?? batches.firstOrNull?.decoded.snapshot;
    if (primary == null) return null;
    final date = capturedCardExpiryDate(primary);
    if (date != null) return date;
    final context = primary.context;
    DateTime? lastDate;
    int? lastObservedAt;
    for (final batch in batches) {
      final snapshot = batch.decoded.snapshot;
      if (snapshot == null) continue;
      final candidate = snapshot.context;
      if (context.applicationId != candidate.applicationId) continue;
      if (context.applicationId?.isNotEmpty != true &&
          (context.systemId == null ||
              context.systemId != candidate.systemId ||
              context.displayCardType != candidate.displayCardType)) {
        continue;
      }
      final observed = capturedCardExpiryDate(snapshot);
      if (observed == null) continue;
      // Equivalent reads replace a batch's payload but keep its original readAt.
      final capturedAt = tryParseArchiveReadTime(
        snapshot.extensions['capturedAt'],
      );
      final at = capturedAt?.millisecondsSinceEpoch ?? batch.readAt;
      if (lastObservedAt == null || at > lastObservedAt) {
        lastObservedAt = at;
        lastDate = observed;
      }
    }
    return lastDate;
  }

  /// Select by capture identity and observation time, never by equal amounts.
  /// A scalar match only validates a source already selected independently.
  ArchiveBalanceSource? get balanceSource {
    final saved = card;
    if (saved == null || saved.balanceFen == null) return null;
    // Retained summaries expose records but do not invent capture identities or
    // establish the original batch that observed a balance.
    final balanceBatches = batches.where((b) => b.origin != 'imported_summary');
    final latest = latestCapture?.snapshot;
    if (snapshotObservesBalance(latest)) {
      final at = saved.lastReadAt ?? saved.updatedAt;
      if (!snapshotBalanceMatches(saved, latest) ||
          (balanceObservedAt != null && at != balanceObservedAt)) {
        return null;
      }
      final payload = latestCapture!.rawJson;
      String? id;
      for (final batch in balanceBatches) {
        if (batch.decoded.rawJson == payload) {
          id = batch.id;
          break;
        }
      }
      return ArchiveBalanceSource(
        payloadJson: payload,
        observedAt: at,
        batchId: id,
      );
    }
    final retained = ArchiveBalanceSource.fromJson(
      latest?.extensions['retainedBalanceSource'],
    );
    if (retained != null &&
        (balanceObservedAt == null ||
            retained.observedAt == balanceObservedAt) &&
        retained.observedAt <= (saved.lastReadAt ?? saved.updatedAt) &&
        snapshotBalanceMatches(saved, retained.snapshot) &&
        balanceBatches.any(
          (b) =>
              b.decoded.rawJson == retained.payloadJson &&
              (retained.batchId == null || b.id == retained.batchId),
        )) {
      return retained;
    }
    final observed = balanceBatches.where(
      (b) => snapshotObservesBalance(b.decoded.snapshot),
    );
    final at =
        balanceObservedAt ??
        (observed.isEmpty
            ? null
            : observed.map((b) => b.readAt).reduce((a, b) => a > b ? a : b));
    final candidates = {
      for (final b in observed)
        if (b.readAt == at) b.decoded.rawJson: b,
    };
    // Replayed payloads may have an observation time with no surviving batch.
    // Without an explicit link, retain the scalar as unverified history.
    if (candidates.length != 1) return null;
    final source = candidates.values.single;
    if (!snapshotBalanceMatches(saved, source.decoded.snapshot)) return null;
    return ArchiveBalanceSource(
      payloadJson: source.decoded.rawJson,
      observedAt: source.readAt,
      batchId: source.id,
    );
  }

  /// Reuse a decoded capture only after the normal evidence checks selected
  /// the source. A matching amount alone says nothing about wallet or units.
  CardSessionSnapshot? get balanceSnapshot {
    final source = balanceSource;
    if (source == null) return null;
    final latest = latestCapture?.snapshot;
    if (latest?.originalJson == source.payloadJson) return latest;
    for (final batch in batches) {
      if (source.batchId != null && source.batchId != batch.id) continue;
      final captured = batch.decoded.snapshot;
      if (captured?.originalJson == source.payloadJson) return captured;
    }
    return source.snapshot;
  }

  BalanceInterpretation? get balanceInterpretation {
    final saved = card;
    if (saved == null) return null;
    return capturedBalanceInterpretation(
      saved,
      saved.balanceFen == null ? latestCapture?.snapshot : balanceSnapshot,
    );
  }

  /// Match the retained summary to the batch that observed it. A newer partial
  /// read may carry a different/unknown wallet context and must not relabel it.
  String? get balanceText {
    final saved = card;
    if (saved != null && saved.cardType == CardTypes.macauPass) {
      return archivedMacauBalanceText(saved, balanceSnapshot);
    }
    if (saved != null) {
      final net = archivedOctopusNetBalanceText(
        saved,
        latestCapture?.snapshot ?? balanceSnapshot,
      );
      if (net != null) return net;
    }
    if (balanceInterpretation case final interpretation?) {
      return interpretation.accountBalanceText;
    }
    if (saved != null && isOctopusArchiveCard(saved)) {
      return unknownHistoricalOctopusBalance;
    }
    if (saved == null || saved.balanceFen == null) return null;
    final source = balanceSnapshot;
    if (source?.context.minorUnitDigits != null) {
      return source!.context.formatAmount(saved.balanceFen!);
    }
    return _savedAmount(saved);
  }

  static String? _savedAmount(SavedCard saved) => ArchiveContext(
    currencyCode: saved.currencyCode,
    minorUnitDigits: 2,
  ).formatAmount(saved.balanceFen!);

  String? get balanceObservationLabel =>
      balanceInterpretation?.observationLabel ??
      (card != null && isOctopusArchiveCard(card!) ? '历史金额（口径待核验）' : null);

  /// Some old payloads never included the scalar. Keep it visible in exports
  /// even when its role cannot be verified as a real HKD account balance.
  String? get balanceObservationText {
    if (balanceInterpretation case final interpretation?) {
      return interpretation.observedBalanceText;
    }
    final saved = card;
    if (saved == null ||
        !isOctopusArchiveCard(saved) ||
        saved.balanceFen == null) {
      return null;
    }
    return _savedAmount(saved);
  }

  Map<String, bool> get latestObservedFields =>
      latestCapture?.snapshot?.context.observedFields ?? const {};
  bool get hasDiagnostics => batches.any((b) => b.issues.isNotEmpty);
}

/// Detached work for a single capture. The merge needs the original slots
/// in wire order, while pairing needs them in chronological order. Preserve
/// both views of the same slots, even for equal records in a single batch.
class ArchivePreparedBatch {
  ArchivePreparedBatch._(this._source, this._decoded, this.records, this._wire);

  final CardReadBatch _source;
  final SnapshotDecodeResult _decoded;
  final List<ArchiveHistoryRecord> records;
  final List<(String, ArchiveHistoryRecord)> _wire;

  factory ArchivePreparedBatch.decode(CardReadBatch row) {
    final decoded = CardSessionSnapshot.decodeResult(row.payloadJson);
    final evidence = ArchiveBatchEvidence(
      id: row.id,
      readAt: row.readAt,
      storedParseVersion: row.parseVersion,
      origin: 'capture',
      timeSource: 'read_at',
      decoded: decoded,
      issues: decoded.issues,
    );
    final slots = ArchiveBatchRecords();
    final wire = <(String, ArchiveHistoryRecord)>[];
    ArchiveHistory._projectRecords(
      [evidence],
      freshlyDecoded: true,
      batchRecords: slots,
      collect: wire,
    );
    return ArchivePreparedBatch._(
      row,
      decoded,
      slots[evidence] ?? const [],
      wire,
    );
  }
}

/// Optional, short-lived output for immediately pairing original captures.
/// Key by the actual batch object, never by a possibly repeated external ID.
/// This is intentionally not retained by the history returned to the UI.
class ArchiveBatchRecords {
  final _slots =
      Map<ArchiveBatchEvidence, List<ArchiveHistoryRecord>>.identity();
  final _input = Map<CardReadBatch, ArchivePreparedBatch>.identity();
  final _prepared = Map<ArchiveBatchEvidence, ArchivePreparedBatch>.identity();

  void attach(CardReadBatch source, ArchivePreparedBatch batch) {
    if (source != batch._source) {
      throw ArgumentError('读取批次与预处理结果不一致');
    }
    _input[source] = batch;
  }

  List<ArchiveHistoryRecord>? operator [](ArchiveBatchEvidence batch) =>
      _slots[batch];
}

/// One authoritative card-scoped query for detail and export. Database failures
/// propagate; a successfully loaded missing card is represented explicitly.
class ArchiveHistory {
  final CardRepository repository;
  const ArchiveHistory(this.repository);

  Stream<ArchiveHistoryResult> watch(String cardId) =>
      repository.watchArchiveRows(cardId).asyncMap((_) => load(cardId));

  Future<ArchiveHistoryResult> load(String cardId) =>
      repository.db.transaction(() async {
        final rows = await repository.getArchiveRows(cardId);
        final time = await repository.db.archiveBalanceTime(cardId);
        return project(rows, balanceObservedAt: time?.read<int>('observed_at'));
      });

  Future<List<ArchiveHistoryResult>> loadAll() =>
      repository.db.transaction(() async {
        final cards = await repository.getAllCards();
        return [for (final card in cards) await load(card.id)];
      });

  /// Public for adapters with an already-consistent card/batch capture. A
  /// surviving scalar is included unless an exact payload batch already exists.
  static ArchiveHistoryResult project(
    ArchiveRows rows, {
    int? balanceObservedAt,
    bool includeRecords = true,
    ArchiveBatchRecords? batchRecords,
  }) {
    final card = rows.card;
    if (card == null) return const ArchiveHistoryResult(card: null);
    final batches = <ArchiveBatchEvidence>[];
    final scalar = card.sessionDataJson;
    final latest = scalar == null
        ? null
        : batchRecords?._input.values
                  .where((b) => b._source.payloadJson == scalar)
                  .firstOrNull
                  ?._decoded ??
              CardSessionSnapshot.decodeResult(scalar);
    var hasScalarBatch = false;
    void add(
      String id,
      int at,
      int parser,
      SnapshotDecodeResult decoded, {
      String? origin,
      String? timeSource,
    }) {
      final legacy = id.startsWith('legacy-scalar-v6:');
      final issues = <SnapshotIssue>[...decoded.issues];
      if (decoded.snapshot case final snapshot?) {
        if (snapshot.parseVersion != parser) {
          issues.add(
            SnapshotIssue(
              'parseVersion',
              '批次列 $parser 与捕获内容 ${snapshot.parseVersion} 不一致；均已保留',
            ),
          );
        }
        if (snapshot.formatVersion < 3) {
          issues.add(
            const SnapshotIssue('context', '旧版未保存完整读取上下文；缺失币种、时区及来源保持未知'),
          );
        }
      }
      batches.add(
        ArchiveBatchEvidence(
          id: id,
          readAt: at,
          storedParseVersion: parser,
          origin:
              origin ??
              (legacy ? 'legacy_saved_cards.session_data_json' : 'capture'),
          timeSource: timeSource ?? (legacy ? id.split(':')[1] : 'read_at'),
          decoded: decoded,
          issues: List.unmodifiable(issues),
        ),
      );
    }

    final captures = <String, List<ArchiveBatchEvidence>>{};
    for (final batch in rows.batches) {
      final samePayload = latest != null && batch.payloadJson == scalar;
      final ready = batchRecords?._input[batch];
      if (samePayload) hasScalarBatch = true;
      add(
        batch.id,
        batch.readAt,
        batch.parseVersion,
        samePayload
            ? latest
            : ready?._decoded ??
                  CardSessionSnapshot.decodeResult(batch.payloadJson),
      );
      if (ready != null && ready._decoded.snapshot != null) {
        batchRecords!._prepared[batches.last] = ready;
        batchRecords._slots[batches.last] = ready.records;
      }
      if (rows.retainedSummaries.isNotEmpty) {
        (captures[batch.payloadJson] ??= []).add(batches.last);
      }
    }
    late final projectedSummaries = <(int, String)>{};
    late final capturesById = {
      for (final group in captures.values)
        for (final batch in group) batch.id: batch,
    };
    if (latest != null &&
        !hasScalarBatch &&
        !isDerivedBalanceSummary(card, rows.batches)) {
      if (card.lastReadAt case final at? when rows.retainedSummaries.isNotEmpty) {
        projectedSummaries.add((at, latest.rawJson));
      }
      add(
        'surviving-scalar:${card.id}',
        card.lastReadAt ?? card.updatedAt,
        latest.snapshot?.parseVersion ?? 1,
        latest,
        origin: 'unbackfilled_saved_cards.session_data_json',
        timeSource: card.lastReadAt == null ? 'updated_at' : 'last_read_at',
      );
    }
    // A displaced summary may copy a whole physical capture. Its metadata
    // stays in the backup, but a second projection would duplicate rows that
    // cannot be deduplicated on their own (e.g. a partial Suica block).
    for (final summary in rows.retainedSummaries) {
      final fields = summary['card'];
      if (fields is! Map<String, dynamic> ||
          fields['cardFingerprint'] != card.cardFingerprint) {
        continue;
      }
      final raw = fields['sessionDataJson'];
      if (raw is! String) continue;
      final timeField = [
        'lastReadAt',
        'updatedAt',
        'createdAt',
      ].firstWhere((key) => fields[key] is int, orElse: () => '');
      if (timeField.isEmpty) continue;
      final at = fields[timeField] as int;
      final originals = captures[raw];
      if (timeField == 'lastReadAt' &&
          originals != null &&
          (originals.any((b) => b.readAt == at) ||
              (originals.length == 1 &&
                  _isRetainedReplay(originals.single, summary, fields, at)))) {
        continue;
      }
      // Two backups can hold different reader clocks for the same batch.
      // Never infer the link from equal contents alone. Independent batches
      // can legitimately carry the same incomplete history block.
      final link = CardArchiveDocument.summarySourceBatch(summary);
      if (timeField == 'lastReadAt' && originals == null && link != null) {
        final batch = capturesById[link.id];
        if (batch != null &&
            batch.readAt == link.readAt &&
            batch.storedParseVersion == link.parseVersion &&
            batch.decoded.snapshot?.parseVersion == link.parseVersion &&
            (link.readAt == at ||
                _isRetainedReplay(
                  batch,
                  summary,
                  fields,
                  at,
                  original: CardSessionSnapshot.decodeResult(raw),
                ))) {
          final identity = CardSessionSnapshot.contentIdentity(raw);
          if (identity != null &&
              identity ==
                  CardSessionSnapshot.contentIdentity(batch.decoded.rawJson)) {
            continue;
          }
        }
      }
      // Check the displaced summary's own balance and clock. The current
      // card can already have a different balance from a later backup.
      if (summary case {
        'format': 'trafarch.card-summary',
        'version': 1,
        'card': {
          'balanceFen': final int amount,
          'currencyCode': final String? code,
        },
        'fieldObservationTimes': {'balanceFen': final int observedAt},
      } when timeField == 'lastReadAt' && raw.contains('"retainedBalanceSource"')) {
        final previous = card.copyWith(
          sessionDataJson: Value(raw),
          lastReadAt: Value(at),
          balanceFen: Value(amount),
          currencyCode: Value(code),
        );
        if (isDerivedBalanceSummary(
          previous,
          rows.batches,
          balanceObservedAt: observedAt,
        )) {
          continue;
        }
      }
      // A returned backup can carry the surviving scalar or a second copy
      // of a displaced summary under another card name. Neither is a batch.
      if (timeField == 'lastReadAt' && !projectedSummaries.add((at, raw))) {
        continue;
      }
      final identity = sha256.convert(
        utf8.encode(jsonEncode(canonicalArchiveJson(summary))),
      );
      final decoded = latest != null && raw == scalar
          ? latest
          : CardSessionSnapshot.decodeResult(raw);
      add(
        'retained-summary:$identity',
        at,
        decoded.snapshot?.parseVersion ?? 1,
        decoded,
        origin: 'imported_summary',
        timeSource: 'summary.$timeField',
      );
    }
    batches.sort((a, b) {
      final time = b.readAt.compareTo(a.readAt);
      return time != 0 ? time : b.id.compareTo(a.id);
    });
    return ArchiveHistoryResult(
      card: card,
      batches: List.unmodifiable(batches),
      records: includeRecords
          ? _projectRecords(
              batches,
              freshlyDecoded: true,
              batchRecords: batchRecords,
            )
          : const [],
      localCardRecords: includeRecords
          ? projectLocalCardRecords(batches)
          : const [],
      importedRecords: rows.importedRecords,
      cardExtensions: rows.cardExtensions,
      latestCapture: latest,
      balanceObservedAt: balanceObservedAt ?? rows.balanceObservedAt,
      documentReadIssue: rows.documentReadIssue,
    );
  }

  // Equivalent rereads replace the payload, but keep the first readAt.
  // Require the exact identified capture and its own field clocks before
  // treating a later summary as another copy of that batch.
  static bool _isRetainedReplay(
    ArchiveBatchEvidence batch,
    Map<String, dynamic> summary,
    Map<String, dynamic> fields,
    int at, {
    SnapshotDecodeResult? original,
  }) {
    final decoded = original ?? batch.decoded;
    if (batch.readAt >= at ||
        decoded.status != SnapshotDecodeStatus.supported ||
        summary['format'] != 'trafarch.card-summary' ||
        summary['version'] != 1) {
      return false;
    }
    final extensions = decoded.snapshot?.extensions;
    final attempt = extensions?['captureAttemptId'];
    final observed = extensions?['observations'];
    final times = summary['fieldObservationTimes'];
    if (attempt is! String ||
        attempt.isEmpty ||
        observed is! Map ||
        times is! Map) {
      return false;
    }
    if (observed['balanceFen'] != null &&
        fields['currencyCode'] != observed['currencyCode']) {
      return false;
    }
    var confirmed = false;
    for (final key in const ['balanceFen', 'transactionCount', 'cardNumber']) {
      if (observed[key] == null) continue;
      if (times[key] != at || fields[key] != observed[key]) return false;
      confirmed = true;
    }
    return confirmed;
  }

  // A short basic file can leave the secondary wallet number unknown while
  // its 23-byte transactions are intact. Only use an unambiguous wallet in
  // this TU archive for equality. Never fill in the captured number.
  static String? _uniqueShenzhenWallet(Iterable<ArchiveBatchEvidence> batches) {
    String? number;
    final serialBytes = <int, int>{};
    for (final batch in batches) {
      final snapshot = batch.decoded.snapshot;
      if (snapshot?.context.systemId != CardParserIds.shenzhenTunion) continue;
      final wallet = snapshot!.extensions['shenzhenTong'];
      if (wallet is! Map) continue;
      final value = wallet['cardNumber'];
      if (value != null && value != '') {
        if (value is! String || (number != null && number != value)) {
          return null;
        }
        number = value;
      }
      // Even an incomplete file may contradict a previously seen serial.
      final raw = wallet['rawInfo'];
      if (raw is! List) continue;
      for (var i = 16; i < 20 && i < raw.length; i++) {
        final byte = raw[i];
        if (byte is! int || byte < 0 || byte > 255) return null;
        if ((serialBytes[i] ??= byte) != byte) return null;
      }
    }
    return number;
  }

  // APPY holds the identity, while TICL can still return complete fares
  // after a short APPY read. Use the number only to compare those fares.
  static String? _uniqueLingnanWallet(Iterable<ArchiveBatchEvidence> batches) {
    String? tuSerial;
    String? number;
    String? issuer;
    final serialBytes = <int, int>{};
    for (final batch in batches) {
      final snapshot = batch.decoded.snapshot;
      if (snapshot?.context.systemId != CardParserIds.lingnanTunion) continue;
      final wallet = snapshot!.extensions['lingnanTong'];
      if (wallet is! Map) continue;
      final apps = snapshot.extensions['applicationEvidence'];
      if (apps is! List) return null;
      Map? app(String id) => apps
          .whereType<Map>()
          .where((a) => a['appId'] == id && a['confirmed'] == true)
          .singleOrNull;
      final tu = app('tu');
      final appy = app('lingnan_appy');
      final serial = snapshot.recordProvenance['rawApplicationSerial'];
      final aid = snapshot.context.applicationId;
      final tuPayload = tu?['payload'];
      if (serial is! String ||
          serial.length != 20 ||
          !LingnanTong.matchesTuIdentity(
            confirmed: tu != null,
            cardNumber: serial,
          ) ||
          tu?['cardNumber'] != tuIdentityDigits(serial) ||
          (tuSerial ??= serial) != serial ||
          aid != 'A000000632010105' ||
          tuPayload is! Map ||
          tuPayload['selectedAid'] != aid) {
        return null;
      }
      final payload = appy?['payload'];
      final ticl = app('lingnan');
      final observations = wallet['observations'];
      if (payload is! Map ||
          observations is! Map ||
          observations['lnt.appyConfirmed'] != true) {
        return null;
      }
      // A rejected TICL selection leaves an empty ledger. Still check the
      // APPY identity below, but require a confirmed CNY purse for any fare.
      final records = wallet['records'];
      final identityOnly =
          records is List &&
          records.isEmpty &&
          ticl == null &&
          observations['lnt.ticlConfirmed'] == false;
      final purse = ticl?['payload'];
      if (!identityOnly &&
          (purse is! Map ||
              purse['currencyCode'] != 'CNY' ||
              observations['lnt.ticlConfirmed'] != true)) {
        return null;
      }
      final raw = _evidenceBytes(payload['rawInfo']);
      final copy = _evidenceBytes(observations['lnt.infoRaw']);
      if (raw == null ||
          raw.isEmpty ||
          copy == null ||
          !bytesEqual(raw, copy)) {
        return null;
      }
      final info = LingnanTong.decodeAppyInfo(raw);
      final value = info.cardNumber;
      if (wallet['cardNumber'] != (value ?? '') ||
          appy?['cardNumber'] != value ||
          payload['cardNumber'] != value ||
          wallet['issuerCode'] != (info.issuerCode ?? '') ||
          payload['issuerCode'] != info.issuerCode ||
          (info.issuerCode != null &&
              (issuer ??= info.issuerCode) != info.issuerCode) ||
          (value == null && raw.length >= 16) ||
          (value != null && (number ??= value) != value)) {
        return null;
      }
      for (var i = 11; i < 16 && i < raw.length; i++) {
        if ((serialBytes[i] ??= raw[i]) != raw[i]) return null;
      }
    }
    return number;
  }

  // DF 1001 is also used by BMAC. A directory alone is not a wallet.
  static bool _beijingWallet(Object? id, Object? payload) =>
      switch ((id, payload)) {
        ('beijing', _) || ('df1001', {'profiles': ['beijing']}) => true,
        _ => false,
      };

  // Old primary sections have no number. Only bridge them to a single
  // unambiguous wallet when the complete record also matches.
  static String? _uniqueBeijingWallet(Iterable<ArchiveBatchEvidence> batches) {
    final numbers = <String>{};
    for (final batch in batches) {
      final data = batch.decoded.snapshot?.extensions;
      final primary = data?['localCardTrips'];
      if (primary is Map && primary['cardKindLabel'] == '北京互通卡') {
        if (primary['cardNumber'] case final String n when n.isNotEmpty) {
          numbers.add(n);
        }
      }
      final apps = data?['applicationEvidence'];
      if (apps is! List) continue;
      for (final app in apps.whereType<Map>()) {
        final payload = app['payload'];
        if (app['confirmed'] != true ||
            payload is! Map ||
            !_beijingWallet(app['appId'], payload)) {
          continue;
        }
        for (final n in [payload['cardNumber'], app['cardNumber']]) {
          if (n is String && n.isNotEmpty) numbers.add(n);
        }
      }
    }
    return numbers.singleOrNull;
  }

  static List<LocalCardHistoryRecord> projectLocalCardRecords(
    Iterable<ArchiveBatchEvidence> batches,
  ) {
    final unique = <String, LocalCardHistoryRecord>{};
    late final shenzhenWallet = _uniqueShenzhenWallet(batches);
    late final lingnanWallet = _uniqueLingnanWallet(batches);
    late final beijingWallet = _uniqueBeijingWallet(batches);
    late final tftMirrors = TftArchiveMirrors(
      batches.map((b) => b.decoded.snapshot?.extensions['applicationEvidence']),
    );
    final walletCurrencies = <String, Set<String>>{};
    for (final batch in batches) {
      final snapshot = batch.decoded.snapshot;
      if (snapshot == null) continue;
      final rotatingSlots = <String, Map<int, int>>{};
      late final wuhanEcho = _legacyWuhanEcho(snapshot);
      void add(
        String section,
        Map<String, dynamic> fields, {
        Object? walletNumber,
        Object? walletCurrency,
      }) {
        if (section == 'macauPass') {
          final restored = restoreMacauPassRecord(fields);
          if (restored == null) return;
          fields = restored;
          if (walletNumber is String && walletNumber.isNotEmpty) {
            fields['walletCardNumber'] = walletNumber;
          }
        }
        final raw = fields['rawBody'];
        // The Macau file rotates physical slots. Its complete raw body keeps the
        // on-card sequence, timestamp, terminal and evidence for other fields.
        final profile = fields['profile'];
        final cyclic = fields['fileSelector'] == 0xC4;
        final tft = profile == 'tft';
        final wuhanLog = cyclic && profile == 'wuhan';
        final lingnanLog = section == 'lingnanTong' || profile == 'lingnan';
        final shenzhenLog =
            cyclic && (section == 'shenzhenTong' || profile == 'shenzhen');
        final suzhouLog =
            cyclic && (profile == 'suzhou_suxin' || profile == 'suzhou_cika');
        final beijingLog = cyclic && profile == 'beijing';
        final rotates =
            lingnanLog || shenzhenLog || suzhouLog || beijingLog || wuhanLog;
        final hasFullLog =
            (tft || rotates) &&
            raw is List &&
            raw.length == 23 &&
            raw.every((b) => b is int && b >= 0 && b <= 255);
        if (lingnanLog &&
            hasFullLog &&
            LingnanTong.isBlankFare(raw.cast<int>())) {
          return;
        }
        final directory = fields['directory'] ??
            (tft
                ? TftLocalCard.legacyDirectory(
                    fields['label'],
                    fields['fileSelector'],
                    fields['recordNumber'],
                  )
                : null);
        final String key;
        if (section == 'macauPass') {
          key = jsonEncode([section, fields['walletCardNumber'], raw]);
        } else if (rotates && hasFullLog && fields['recordNumber'] is int) {
          if (section == 'lingnanTong' &&
              cyclic &&
              snapshot.context.systemId == CardParserIds.lingnanTunion &&
              walletNumber == '') {
            walletNumber = lingnanWallet ?? walletNumber;
          }
          if (section == 'shenzhenTong' &&
              snapshot.context.systemId == CardParserIds.shenzhenTunion &&
              (walletNumber == null || walletNumber == '')) {
            walletNumber = shenzhenWallet ?? walletNumber;
          }
          if (beijingLog && (walletNumber == null || walletNumber == '')) {
            walletNumber = beijingWallet;
          }
          // Slots rotate on reread. Keep the maximum multiplicity witnessed
          // in one scan if several physical slots contain identical bytes.
          final identity = jsonEncode([
            if (suzhouLog) ...[
              profile,
              directory,
            ] else if (wuhanLog)
              'wuhan'
            else if (beijingLog)
              'beijing'
            else
              lingnanLog ? 'lingnan' : 'shenzhen',
            // The primary WHCTC section has no separate wallet number.
            if (!wuhanLog) walletNumber,
            raw,
          ]);
          final slots = rotatingSlots[identity] ??= {};
          if (wuhanLog &&
              slots.isNotEmpty &&
              wuhanEcho != null &&
              bytesEqual(raw.cast<int>(), wuhanEcho)) {
            return;
          }
          final occurrence = slots.putIfAbsent(
            fields['recordNumber'] as int,
            () => slots.length,
          );
          key = '$identity:$occurrence';
        } else if (tft &&
            walletNumber is String &&
            walletNumber.isNotEmpty &&
            (directory == 'TFT' || directory == '1002') &&
            hasFullLog) {
          // Keep the sequence in the full body, even for otherwise identical
          // purchases in the same second. A physical slot can move on reread.
          final identity = tftMirrors.identity(
            walletNumber,
            directory as String,
            fields['fileSelector'],
            raw.cast<int>(),
          );
          key = jsonEncode(['tft', walletNumber, directory, identity]);
        } else {
          key = jsonEncode(
            canonicalArchiveJson({
              'type': section,
              'profile': ?profile,
              'directory': ?directory,
              if (directory != null || tft)
                'fileSelector': fields['fileSelector'],
              if (tft) 'walletCardNumber': walletNumber,
              if (tft && fields['directory'] == null)
                'tripDelta': ?fields['tripDelta'],
              'recordNumber': fields['recordNumber'],
              'rawBody': raw,
              if (raw == null) 'timestamp': fields['timestamp'],
            }),
          );
        }
        if ((tft || profile == 'suzhou_suxin') &&
            walletCurrency is String &&
            walletCurrency.isNotEmpty) {
          (walletCurrencies[key] ??= {}).add(walletCurrency);
        }
        final currency = walletCurrencies[key]?.singleOrNull;
        final previous = unique[key];
        if (previous == null || previous.walletCurrencyCode != currency) {
          unique[key] = LocalCardHistoryRecord(
            cardType: section,
            fields: previous?.fields ?? Map.unmodifiable(fields),
            batchId: previous?.batchId ?? batch.id,
            walletCurrencyCode: currency,
          );
        }
      }

      final evidence = snapshot.extensions['applicationEvidence'];
      final projected = <String>{};
      final legacyPrimary = snapshot.extensions['localCardTrips'];
      Object? beijingNumber;
      final primaryLabel = legacyPrimary is Map
          ? currentLocalCardLabel(legacyPrimary['cardKindLabel'])
          : null;
      if (evidence is List) {
        for (final app in evidence.whereType<Map>()) {
          final id = app['appId'];
          if (app['confirmed'] != true || id is! String) continue;
          final payload = app['payload'];
          final profile = _beijingWallet(id, payload) ? 'beijing' : id;
          if (profile == 'beijing' && payload is Map) {
            // The primary section holds the trips. Its application holds
            // the wallet ID, shared with secondary captures of this purse.
            beijingNumber = payload['cardNumber'] ?? app['cardNumber'];
          }
          // Prefer historical, application-specific projections when present.
          if (switch (id) {
            'lingnan' => snapshot.extensions['lingnanTong'] is Map,
            'shenzhen' =>
              snapshot.extensions['shenzhenTong'] is Map ||
                  primaryLabel == '深圳通',
            'wuhan' => primaryLabel == '武汉通',
            'df1001' || 'beijing' => primaryLabel == '北京互通卡',
            _ => false,
          }) {
            continue;
          }
          if (payload is! Map ||
              payload['kind'] != 'read_result' ||
              payload['records'] is! List) {
            continue;
          }
          projected.add(id);
          for (final row in (payload['records'] as List).whereType<Map>()) {
            if (id == 'macau') {
              if (row['label'] == '澳门通交易记录') {
                add(
                  'macauPass',
                  Map<String, dynamic>.from(row),
                  walletNumber: payload['cardNumber'] ?? app['cardNumber'],
                );
              }
            } else if (row['type'] == 2) {
              add(
                'localCardTrips',
                {...Map<String, dynamic>.from(row), 'profile': profile},
                walletNumber: payload['cardNumber'] ?? app['cardNumber'],
                walletCurrency: payload['currencyCode'],
              );
            }
          }
        }
      }
      final primaryProfile = _legacyProfiles[primaryLabel];
      for (final section in _localSections) {
        final payload = snapshot.extensions[section];
        if (payload is! Map) continue;
        // Captures from before per-application records use only this section.
        // New captures keep directory/file provenance in applicationEvidence.
        if (section == 'localCardTrips' &&
            const {
              'suzhou_suxin',
              'suzhou_cika',
              'tft',
            }.contains(primaryProfile) &&
            projected.contains(primaryProfile)) {
          continue;
        }
        final rows = payload['records'];
        if (rows is! List) continue;
        for (final row in rows) {
          if (row is! Map) continue;
          final fields = Map<String, dynamic>.from(row);
          // Legacy captures identify the wallet once for the whole section.
          if (section == 'localCardTrips' && primaryProfile != null) {
            fields['profile'] ??= primaryProfile;
          }
          // Older standalone TFT captures kept the monetary unit on the
          // snapshot. A different primary application cannot supply it.
          final primaryTft =
              section == 'localCardTrips' &&
              primaryLabel == '天府通' &&
              snapshot.context.systemId == CardParserIds.localCard &&
              snapshot.context.minorUnitDigits == 2;
          add(
            section,
            fields,
            walletNumber:
                payload['cardNumber'] ??
                (fields['profile'] == 'beijing' ? beijingNumber : null),
            walletCurrency: primaryTft ? snapshot.context.currencyCode : null,
          );
        }
      }
    }
    final result = unique.values.toList()
      ..sort((a, b) {
        final at = a.fields['timestamp'];
        final bt = b.fields['timestamp'];
        final time = (bt is int ? bt : 0).compareTo(at is int ? at : 0);
        return time != 0 ? time : a.batchId.compareTo(b.batchId);
      });
    return List.unmodifiable(result);
  }

  /// Project original captures without borrowing the newest capture's fields
  /// or monetary context. Journey matching uses every occurrence in one batch;
  /// repeated paths must remain visible to its ambiguity checks.
  static List<ArchiveHistoryRecord> projectRecords(
    Iterable<ArchiveBatchEvidence> batches, {
    bool preserveOccurrences = false,
  }) {
    return _projectRecords(batches, preserveOccurrences: preserveOccurrences);
  }

  static List<ArchiveHistoryRecord> _projectRecords(
    Iterable<ArchiveBatchEvidence> batches, {
    bool preserveOccurrences = false,
    bool freshlyDecoded = false,
    ArchiveBatchRecords? batchRecords,
    List<(String, ArchiveHistoryRecord)>? collect,
  }) {
    final byIdentity = <String, List<ArchiveRecordSource>>{};
    final sorted = <ArchiveHistoryRecord>[];
    // One decoded array slot has exactly one path. Multiple batches may
    // share a batch id and path, and still require the full identity check.
    final pathIsIdentity =
        preserveOccurrences &&
        batches is List<ArchiveBatchEvidence> &&
        batches.length == 1;
    for (final batch in batches) {
      final snapshot = batch.decoded.snapshot;
      if (snapshot == null) continue;
      if (batchRecords?._prepared[batch] case final prepared?) {
        // Batches have now been sorted by the original capture clock. Only
        // this pass decides which display fields win and accumulates sources.
        for (final (key, slot) in prepared._wire) {
          final sources = byIdentity[key] ??= <ArchiveRecordSource>[];
          if (sources.isEmpty) {
            sorted.add(
              ArchiveHistoryRecord(
                kind: slot.kind,
                fields: slot.fields,
                context: slot.context,
                cardCityCode: slot.cardCityCode,
                sources: UnmodifiableListView(sources),
              ),
            );
          }
          sources.add(slot.sources.single);
        }
        continue;
      }
      final slots = batchRecords == null ? null : <ArchiveHistoryRecord>[];
      // decodeResult retains the complete envelope, including unknown keys.
      // Only reuse it inside project(), before callers can access nested maps.
      final envelope = freshlyDecoded
          ? snapshot.extensions
          : jsonDecode(batch.decoded.rawJson) as Map<String, dynamic>;
      final cycle = envelope['cycle'];
      final recoveredProcessSlots = cycle is List && cycle.isNotEmpty
          ? _recoverPhysicalProcessSlots(snapshot, envelope)
          : const <String, _PhysicalProcessSlot>{};
      for (final section in const {
        'trips': ArchiveRecordKind.transaction,
        'rails': ArchiveRecordKind.rail,
        'buses': ArchiveRecordKind.bus,
        'cycle': ArchiveRecordKind.process,
      }.entries) {
        var name = section.key;
        if (snapshot.formatVersion == 1) {
          if (name == 'cycle') continue;
          if (name == 'rails') name = 'rail';
          if (name == 'buses') name = 'bus';
        }
        final raw = envelope[name];
        if (raw == null) continue;
        final singleRecord = name == 'rail' || name == 'bus';
        final items = singleRecord ? [raw] : raw;
        if (items is! List) continue;
        for (var i = 0; i < items.length; i++) {
          final original = items[i];
          final path = singleRecord ? name : '$name[$i]';
          if (original is! Map<String, dynamic> ||
              !validateSnapshotRecord(original, section.key, path, [])) {
            continue;
          }
          // 旧批次可能把空槽尾部保存成扣款。只核对原始记录体，
          // 不改写快照，也不因时间缺失而丢弃其他记录。
          if ((section.value == ArchiveRecordKind.bus ||
                  section.value == ArchiveRecordKind.rail) &&
              archiveRecordEpoch(original, 'entryTime') == null &&
              archiveRecordEpoch(original, 'exitTime') == null) {
            final empty = section.value == ArchiveRecordKind.bus
                ? _emptyApplication(
                    original['rawHex'],
                    TUnionProcessParser.isBusTailOnly,
                  )
                : isEmptyArchiveRail(original['rawHex']);
            if (empty) continue;
          }
          final fields = section.value == ArchiveRecordKind.transaction
              ? _projectWalletDirection(original, snapshot, cycle)
              : original;
          final captured = snapshot.context;
          final currency =
              fields['currency'] as String? ?? captured.currencyCode;
          final context = ArchiveContext(
            systemId: captured.systemId,
            applicationId: captured.applicationId,
            currencyCode: currency,
            // Legacy *Fen fields have a known /100 unit even when the wallet
            // currency was never captured. The latter remains unknown.
            minorUnitDigits:
                captured.minorUnitDigits ??
                (snapshot.formatVersion < 3 ? 2 : null),
            timeZoneOffsetMinutes: captured.timeZoneOffsetMinutes,
            clockBasis: captured.clockBasis,
            referencePackages: captured.referencePackages,
            extensions: captured.extensions,
          );
          // Exact complete records + context only. Incomplete historical keys
          // must not collapse distinct raw bytes/currencies/operators/cities.
          final balance =
              !pathIsIdentity && section.value == ArchiveRecordKind.transaction
              ? capturedTransactionBalance(fields, snapshot.parseVersion)
              : null;
          final key = pathIsIdentity
              ? path
              : jsonEncode(
                  canonicalArchiveJson({
                    'kind': section.key,
                    if (preserveOccurrences) 'occurrence': [batch.id, path],
                    // v8 persists a source flag that older writers omitted. Compare
                    // its interpreted meaning below, not its serialization shape.
                    // Display captures can improve between reads of the same raw
                    // record. Keep them in fields and original batches, but they do
                    // not establish a distinct record identity.
                    'fields': {
                      for (final entry in fields.entries)
                        if (entry.key != 'capturedDisplay' &&
                            !(section.value == ArchiveRecordKind.transaction &&
                                entry.key == 'balanceAfterIsRecorded'))
                          entry.key: entry.value,
                    },
                    // Equal raw fields may have different balance semantics across
                    // parser versions. Unknown balances have no displayed source.
                    if (balance != null && balance.fen != null)
                      'balanceSemantics': {
                        'fen': balance.fen,
                        'isRecorded': balance.isRecorded,
                      },
                    'context': {
                      'systemId': context.systemId,
                      'applicationId': context.applicationId,
                      'currencyCode': context.currencyCode,
                      'minorUnitDigits': context.minorUnitDigits,
                      'timeZoneOffsetMinutes': context.timeZoneOffsetMinutes,
                      'clockBasis': context.clockBasis,
                    },
                    'cardCityCode': snapshot.cardCityCode,
                  }),
                );
          final sources = byIdentity[key] ??= <ArchiveRecordSource>[];
          late final capturedFields = Map<String, dynamic>.unmodifiable(fields);
          if (sources.isEmpty) {
            // Keep the newest capture's fields and parser interpretation.
            // Grow its source list once, never copy every preceding source.
            sorted.add(
              ArchiveHistoryRecord(
                kind: section.value,
                fields: capturedFields,
                context: context,
                cardCityCode: snapshot.cardCityCode,
                sources: UnmodifiableListView(sources),
              ),
            );
          }
          final capturedProvenance =
              snapshot.recordProvenance[path] ??
              {
                'capture': snapshot.recordProvenance,
                'recordPath': path,
                'location': fields['location'],
                'stationConfidence': fields['stationConfidence'],
              };
          sources.add(
            ArchiveRecordSource(
              batch.id,
              path,
              snapshot.parseVersion,
              {
                'referencePackages': captured.referencePackages,
                'record': section.value == ArchiveRecordKind.process
                    ? _withPhysicalProcessSlot(
                        capturedProvenance,
                        fields,
                        recoveredProcessSlots[_evidenceHex(fields['rawHex'])],
                      )
                    : capturedProvenance,
              },
              busDisplay: section.value == ArchiveRecordKind.bus
                  ? fields['capturedDisplay']
                  : null,
            ),
          );
          // Use this slot's own fields, context and provenance even if the
          // aggregate already has a newer capture of the same raw record.
          slots?.add(
            ArchiveHistoryRecord(
              kind: section.value,
              fields: capturedFields,
              context: context,
              cardCityCode: snapshot.cardCityCode,
              sources: List.unmodifiable([sources.last]),
            ),
          );
          collect?.add((key, slots!.last));
        }
      }
      if (slots != null) {
        slots.sort(_recordOrder);
        batchRecords!._slots[batch] = List.unmodifiable(slots);
      }
    }
    sorted.sort(_recordOrder);
    return List.unmodifiable(sorted);
  }

  static int _recordOrder(ArchiveHistoryRecord a, ArchiveHistoryRecord b) {
    final time = (b._timeMillis ?? -8640000000000000).compareTo(
      a._timeMillis ?? -8640000000000000,
    );
    return time != 0
        ? time
        : a.sources.first.path.compareTo(b.sources.first.path);
  }
}

// Older display matching could attach yesterday's entry to a paid exit at
// the same POS. Only correct the projection, leaving the snapshot intact.
Map<String, dynamic> _projectWalletDirection(
  Map<String, dynamic> fields,
  CardSessionSnapshot snapshot,
  Object? cycles,
) {
  final amount = fields['amountFen'];
  final process = fields['displayProcessKey'];
  final application = fields['displayApplicationKey'];
  final clock = fields['capturedTimes'];
  if (fields['isEntry'] != true ||
      fields['consume'] != true ||
      fields['matchedProcess'] != null ||
      amount is! int ||
      amount <= 0 ||
      process is! String ||
      application is! String ||
      fields['terminalId'] is! String ||
      clock is! Map ||
      cycles is! List ||
      cycles.length != snapshot.processTrips.length ||
      !CardParserIds.isTUnionFamily(snapshot.context.systemId) ||
      snapshot.context.currencyCode == null ||
      fields['currency'] != snapshot.context.currencyCode) {
    return fields;
  }

  final exit = [
    for (final rail in snapshot.rails)
      TunionApplicationSide(rail: rail, isEntry: false),
    for (final bus in snapshot.buses)
      TunionApplicationSide(bus: bus, isEntry: false),
  ].where((side) => side.key == application).singleOrNull;
  if (exit == null ||
      exit.time == null ||
      exit.time!.millisecondsSinceEpoch != fields['time'] ||
      (exit.rail?.exitAmountFen ?? exit.bus?.transactionAmountFen) != amount) {
    return fields;
  }
  final entry = snapshot.processTrips.indexed
      .where((item) => item.$2.isEntry && cycleDisplayKey(item.$2) == process)
      .singleOrNull;
  if (entry == null ||
      !matchesTunionDisplay(
        basicTime: null,
        basicPos: fields['terminalId'] as String?,
        extendedTime: null,
        extendedPos: entry.$2.terminalId,
      )) {
    return fields;
  }
  final original = cycles[entry.$1];
  if (original is! Map || original['capturedTimes'] is! Map) return fields;
  final transaction = readCapturedArchiveTime(clock['time'], fields['time']);
  final boarding = readCapturedArchiveTime(
    original['capturedTimes']['time'],
    original['time'],
  );
  if (transaction == null ||
      boarding == null ||
      transaction.basis != boarding.basis ||
      transaction.text.substring(0, 10) == boarding.text.substring(0, 10)) {
    return fields;
  }
  return {
    ...fields,
    'isEntry': false,
    'displayProcessKey': null,
    'rideStatusName': fields['composite'] == true
        ? (exit.bus != null ? '下车' : '出站')
        : null,
  };
}

typedef _PhysicalProcessSlot = ({
  int number,
  String rawHex,
  String sessionId,
  int frameIndex,
});

/// A missing physical frame could hide an application switch.
List<Map<String, dynamic>> _completeFrameSequence(
  CardSessionSnapshot snapshot,
) {
  final frames = snapshot.rawEvidence
      .where((item) => item['kind'] == 'physical_frame')
      .toList();
  if (frames.isEmpty) return const [];
  final session = frames.first['sessionId'];
  final attempt = snapshot.extensions['captureAttemptId'];
  if (session is! String ||
      session.trim().isEmpty ||
      (attempt != null && attempt != session)) {
    return const [];
  }
  // ScanController records every exchange in one session, starting at index 0.
  for (var index = 0; index < frames.length; index++) {
    if (frames[index]['index'] is! int ||
        frames[index]['index'] != index ||
        frames[index]['sessionId'] != session) {
      return const [];
    }
  }
  return frames;
}

/// Older captures exposed every slot even when the card ignored P1. Only
/// collapse the exact repeated body after verifying the full WHCTC exchange.
List<int>? _legacyWuhanEcho(CardSessionSnapshot snapshot) {
  final frames = _completeFrameSequence(snapshot);
  var selected = false;
  var nextSlot = 0;
  List<int>? first;
  for (final frame in frames) {
    final command = _evidenceBytes(frame['command']);
    final reply = _evidenceBytes(frame['response']);
    if (frame['transport'] != 'iso-dep' ||
        frame['errorCode'] != null ||
        frame['error'] != null ||
        command == null ||
        command.length < 2 ||
        reply == null ||
        reply.length < 2) {
      selected = false;
      continue;
    }
    final ok = reply[reply.length - 2] == 0x90 && reply.last == 0;
    if (command[1] == 0xA4) {
      selected = ok && bytesEqual(command, CardAid.payWhctc);
      nextSlot = 0;
      first = null;
      continue;
    }
    if (!selected) continue;
    if (nextSlot == 0) {
      if (!bytesEqual(command, const [0, 0xB2, 1, 0xC5, 0])) continue;
      if (ok && reply.length >= 25) return null;
      nextSlot = 1;
      continue;
    }
    if (!ok ||
        reply.length != 25 ||
        !bytesEqual(command, [0, 0xB2, nextSlot, 0xC4, 0])) {
      return null;
    }
    first ??= reply;
    if (!bytesEqual(reply, first)) return null;
    if (nextSlot == 10) return first.sublist(0, 23);
    nextSlot++;
  }
  return null;
}

/// Old cycle[] arrays omitted physical coordinates. A complete captured SELECT
/// and single-record exchange can recover them without modifying the snapshot.
/// Decoded array positions and legacy tu_process_record indexes are not proof.
Map<String, _PhysicalProcessSlot> _recoverPhysicalProcessSlots(
  CardSessionSnapshot snapshot,
  Map<String, dynamic> envelope,
) {
  final aid = _evidenceHex(snapshot.context.applicationId);
  if (snapshot.formatVersion != 3 ||
      !CardParserIds.isTUnionFamily(snapshot.context.systemId) ||
      aid == null ||
      aid.length < 10 ||
      aid.length > 32) {
    return const {};
  }
  final frames = _completeFrameSequence(snapshot);
  if (frames.isEmpty) return const {};
  final session = frames.first['sessionId'] as String;

  var selected = false;
  final slotCounts = <int, int>{};
  final rawCounts = <String, int>{};
  final candidates = <_PhysicalProcessSlot>[];
  for (final frame in frames) {
    final command = _evidenceBytes(frame['command']);
    if (command == null || command.length < 2) return const {};
    final response = _evidenceBytes(frame['response']);
    if (frame['transport'] != 'iso-dep' ||
        frame['errorCode'] != null ||
        frame['error'] != null) {
      selected = false;
      continue;
    }
    final success =
        response != null &&
        response.length >= 2 &&
        response[response.length - 2] == 0x90 &&
        response.last == 0;
    if (command[1] == 0xA4) {
      // Any SELECT, including a failed one or an MF selection, invalidates the
      // previous application. Only an exact successful by-name SELECT restores it.
      selected = false;
      if (success &&
          command.length >= 5 &&
          (command[0] == 0 || command[0] == 0x80) &&
          command[2] == 4 &&
          command[3] == 0) {
        final length = command[4];
        if (length > 0 &&
            (command.length == 5 + length || command.length == 6 + length)) {
          selected = LocalHex.bytesToHex(command.sublist(5, 5 + length)) == aid;
        }
      }
      continue;
    }
    if (!selected ||
        command.length != 5 ||
        command[0] != 0 ||
        command[1] != 0xB2 ||
        command[2] <= 0 ||
        command[3] != 0xF4 ||
        !success) {
      continue;
    }
    final number = command[2];
    slotCounts[number] = (slotCounts[number] ?? 0) + 1;
    // 6C retries contribute only their eventual 9000 response. Bulk reads,
    // wrappers and truncated records cannot give one physical 48-byte slot.
    if (response.length != 50) continue;
    final raw = LocalHex.bytesToHex(response.sublist(0, 48));
    if (RegExp(r'^(?:00)+$|^(?:FF)+$').hasMatch(raw)) continue;
    rawCounts[raw] = (rawCounts[raw] ?? 0) + 1;
    candidates.add((
      number: number,
      rawHex: raw,
      sessionId: session,
      frameIndex: frame['index'] as int,
    ));
  }

  final cycleCounts = <String, int>{};
  final cycles = envelope['cycle'];
  if (cycles is! List) return const {};
  for (final cycle in cycles) {
    final raw = cycle is Map ? _evidenceHex(cycle['rawHex']) : null;
    if (raw != null) cycleCounts[raw] = (cycleCounts[raw] ?? 0) + 1;
  }
  return Map.unmodifiable({
    for (final candidate in candidates)
      if (slotCounts[candidate.number] == 1 &&
          rawCounts[candidate.rawHex] == 1 &&
          cycleCounts[candidate.rawHex] == 1)
        candidate.rawHex: candidate,
  });
}

Object _withPhysicalProcessSlot(
  Object original,
  Map<String, dynamic> fields,
  _PhysicalProcessSlot? slot,
) {
  if (slot == null || original is! Map<String, dynamic>) return original;
  // Preserve explicit reliability decisions and conflicting captured provenance.
  if (original.containsKey('recordNumberIsReliable') ||
      (original['sfi'] != null && original['sfi'] != 0x1E) ||
      (original['recordNumber'] != null &&
          original['recordNumber'] != slot.number) ||
      (original['rawHex'] != null &&
          _evidenceHex(original['rawHex']) != slot.rawHex)) {
    return original;
  }
  return Map<String, dynamic>.unmodifiable({
    ...original,
    'sfi': 0x1E,
    'recordNumber': slot.number,
    'recordNumberIsReliable': true,
    'rawHex': original['rawHex'] ?? fields['rawHex'],
    'slotRecovery': {
      'kind': 'physical_frame',
      'sessionId': slot.sessionId,
      'frameIndex': slot.frameIndex,
    },
  });
}

/// Full snapshots and older display rows carry the same captured 1A bytes.
bool isEmptyArchiveRail(Object? rawHex) =>
    _emptyApplication(rawHex, TUnionProcessParser.isEmptyRailApplication);

bool _emptyApplication(Object? raw, bool Function(List<int>) check) {
  final hex = _evidenceHex(raw);
  return hex != null && check(LocalHex.hexToBytes(hex));
}

String? _evidenceHex(Object? value) {
  if (value is! String) return null;
  final hex = value.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  return hex.isNotEmpty &&
          hex.length.isEven &&
          RegExp(r'^[0-9A-F]+$').hasMatch(hex)
      ? hex
      : null;
}

List<int>? _evidenceBytes(Object? value) =>
    value is List &&
        value.every((byte) => byte is int && byte >= 0 && byte <= 255)
    ? List<int>.from(value)
    : null;

/// Sorts object keys recursively before hashing archived evidence.
Object? canonicalArchiveJson(Object? value) {
  if (value is Map<String, dynamic>) {
    final keys = value.keys.toList()..sort();
    return {for (final key in keys) key: canonicalArchiveJson(value[key])};
  }
  if (value is List) return value.map(canonicalArchiveJson).toList();
  return value;
}
