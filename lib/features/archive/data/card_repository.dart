import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'archive_identity_index.dart';
import 'archive_display_index.dart';
import '../application/tu_reader_card_info.dart';
import 'app_database.dart';
import 'src/archive_queries.dart';
import 'archive_observation_times.dart';
import 'archive_document_store.dart';
import '../domain/archive_balance.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_archive_identity.dart';
import '../domain/card_fingerprint.dart';
import '../domain/card_session_snapshot.dart';
import '../domain/pending_card_save.dart';
import '../domain/card_types.dart';
import '../domain/suica_manual_number.dart';

/// The batch that holds the committed read, including an equivalent replay.
typedef ArchiveReadWrite = ({SavedCard card, String batchId});

typedef ArchiveDeletionTarget = ({
  SavedCard card,
  int batchCount,
  Object documentRevision,
});

class ArchiveDeletionChanged implements Exception {
  const ArchiveDeletionChanged();
}

class ArchiveUndoSourceConflict implements Exception {
  const ArchiveUndoSourceConflict();
}

/// 卡片档案仓库：写入 / 更新识别结果，维护用户自定义名称。
///
/// 核心业务规则：重复读取与识别规则升级可以更新识别结果（正式卡名 /
/// 发行方 / 城市 / 最近读取时间），但绝不覆盖用户自定义名称。
class CardRepository {
  final AppDatabase db;

  CardRepository(this.db);

  /// Import summaries have no relational rows. Read just this part of the
  /// previous JSON while the capture transaction is updating the indexes.
  Future<List<Map<String, dynamic>>> retainedSummariesForSave(String id) async {
    final rows = await db.archiveRows(
      "SELECT s.value AS summary FROM archive_documents d, "
      "json_each(d.payload_json, '\$.retainedSummaries') s "
      "WHERE d.card_id = ? AND s.type = 'object'",
      [Variable<String>(id)],
    );
    return [
      for (final row in rows)
        jsonDecode(row.read<String>('summary')) as Map<String, dynamic>,
    ];
  }

  Future<SavedCard?> cardByFingerprint(String fingerprint) => (db.select(
    db.savedCards,
  )..where((row) => row.cardFingerprint.equals(fingerprint))).getSingleOrNull();

  /// 保存识别结果与读取快照：按 [fingerprint] 命中已有档案时更新识别字段、
  /// 读取快照（余额 / 货币 / 交易条数）与最近读取时间（不触碰
  /// [SavedCards.customName]）；未命中时新建档案。
  /// [sessionDataJson] 为本次读取的原始记录快照（CardSessionSnapshot v3）；
  /// 作为**读取批次**写入 [CardReadBatches]。同卡稳定捕获内容的重读会
  /// 更新最新等价批次，不同记录、余额、应用或解析上下文仍会累积；[parseVersion]
  /// 记录产出批次的解析口径版本。
  Future<void> saveIdentity({
    required String fingerprint,
    required CardArchiveIdentity identity,
    String? cardNumber,
    int? balanceFen,
    String? currencyCode,
    int? transactionCount,
    String? sessionDataJson,
    int? parseVersion,
    DateTime? readAt,
    ArchiveContext? readContext,
  }) {
    final capture = PendingCardSave(
      fingerprint: fingerprint,
      identity: identity,
      cardNumber: cardNumber,
      balanceFen: balanceFen,
      currencyCode: currencyCode,
      transactionCount: transactionCount,
      sessionDataJson: sessionDataJson,
      readAt: readAt ?? DateTime.now(),
    );
    return db.transaction(() async {
      await writeReadInTransaction(
        capture,
        existing: await matchRead(capture),
        parseVersion: parseVersion,
        readContext: readContext,
      );
    });
  }

  /// The caller resolves the fingerprint and any conflict in this same
  /// transaction. The complete JSON is rebuilt after all index changes.
  Future<ArchiveReadWrite> writeReadInTransaction(
    PendingCardSave capture, {
    required SavedCard? existing,
    int? parseVersion,
    ArchiveContext? readContext,
    String? payloadWithRetainedBalance,
    String? initialCustomName,
    Future<void> Function(String cardId, String? equalTimeReplayId)?
    beforeDocumentRefresh,
  }) async {
    final at = (capture.readAt ?? DateTime.now()).millisecondsSinceEpoch;
    final identity = capture.identity;
    final fingerprint = capture.fingerprint;
    final cardNumber = capture.cardNumber;
    final balanceFen = capture.balanceFen;
    final currencyCode = capture.currencyCode;
    final transactionCount = capture.transactionCount;
    final hasIdentityObservation =
        identity.officialName != null ||
        identity.issuerName != null ||
        identity.cityName != null;
    final payload = _capturePayload(
      capture,
      payloadWithRetainedBalance ?? capture.sessionDataJson,
      hasIdentityObservation: hasIdentityObservation,
      readContext: readContext,
      parseVersion: parseVersion,
    );

    final trimmedName = initialCustomName?.trim();
    final name = trimmedName == null || trimmedName.isEmpty
        ? null
        : trimmedName;

    final String cardId;
    final bool refreshReplay;
    final CardReadBatch? matched;
    final store = ArchiveDocumentStore(db);
    CardArchiveDocument? previous;
    if (existing == null) {
      cardId = const Uuid().v4();
      refreshReplay = true;
      matched = null;
      await db
          .into(db.savedCards)
          .insert(
            SavedCardsCompanion.insert(
              id: cardId,
              cardFingerprint: fingerprint,
              cardType: identity.cardType,
              customName: Value(name),
              officialName: Value(identity.officialName),
              issuerName: Value(identity.issuerName),
              cityName: Value(identity.cityName),
              identificationSource: Value(identity.identificationSource),
              identificationConfidence: Value(identity.confidence),
              cardNumber: Value(cardNumber),
              balanceFen: Value(balanceFen),
              currencyCode: Value(currencyCode),
              transactionCount: Value(transactionCount),
              sessionDataJson: Value(payload),
              lastReadAt: Value(at),
              createdAt: at,
              updatedAt: at,
            ),
          );
    } else {
      cardId = existing.id;
      // Resolve dirty legacy writes first. A clean document can contain
      // batches not yet present in the indexes used for replay detection.
      previous = await store.read(cardId);
      if (previous == null || previous.card != existing) {
        throw const FormatException('卡片档案与索引摘要不一致，未覆盖已有记录');
      }
      // Retained summary fields are ordered by their own observation times.
      // A newer partial capture does not erase the last known observation;
      // a delayed intermediate capture may improve it without replacing the
      // newest capture envelope or lastReadAt.
      final previousBatches = await _prepareReadBatches(previous);
      // Preserve every original scalar before replacement. An updated
      // balance link alone does not constitute another physical capture.
      final backfill =
          existing.sessionDataJson != null &&
          !previousBatches.any(
            (b) => b.payloadJson == existing.sessionDataJson,
          ) &&
          !isDerivedBalanceSummary(existing, previousBatches);
      if (backfill) await db.backfillLegacySnapshots(cardId: cardId);
      final retainedTimes = await db.archiveObservationRows(cardId);
      final observedAt = archiveObservationTimes(
        existing,
        previousBatches,
        retainedTimes: {
          ...previous.fieldObservationTimes,
          for (final row in retainedTimes)
            row.read<String>('field_name'): row.read<int>('observed_at'),
        },
      );
      if (existing.cardFingerprint != fingerprint &&
          existing.cardType == CardTypes.importedTuReader &&
          existing.lastReadAt == null) {
        // matchImportedRead verified the first NFC binding. The imported name
        // and source are fallbacks, even if a backup merge persisted their
        // edit time. Let this read establish the first physical observations.
        observedAt.remove('officialName');
        observedAt.remove('identity');
        if (retainedTimes.isNotEmpty) {
          await db.customStatement(
            'DELETE FROM archive_field_observation_times WHERE card_id=? '
            "AND field_name IN ('officialName','identity')",
            [cardId],
          );
        }
      }
      await _rememberObservationTimes(cardId, observedAt);
      bool newer(String field) =>
          at >= (observedAt[field] ?? -8640000000000000);
      Value<T> field<T>(String key, T? value) =>
          value != null && newer(key) ? Value(value) : const Value.absent();
      final latest = existing.lastReadAt == null || at >= existing.lastReadAt!;
      final updateBalance = balanceFen != null && newer('balanceFen');
      // A delayed capture can own the newest balance even when the latest
      // read is partial. Its attempt ID must remain available for the link.
      refreshReplay = latest || updateBalance;
      matched = _newestEquivalentBatch(
        backfill
            ? await db.archiveBatchesFor(cardId, newestFirst: true)
            : previousBatches,
        payload,
        latePartialAt: !latest && balanceFen == null ? at : null,
      );
      // Equal-time retries retain the original batch envelope. Keep the same
      // envelope in the summary so it cannot be mistaken for a legacy read.
      final summaryPayload = matched != null && matched.readAt == at
          ? matched.payloadJson
          : payload;
      await (db.update(db.savedCards)..where((t) => t.id.equals(cardId))).write(
        SavedCardsCompanion(
          cardFingerprint: existing.cardFingerprint == fingerprint
              ? const Value.absent()
              : Value(fingerprint),
          customName:
              existing.cardFingerprint != fingerprint &&
                  existing.customName == null &&
                  name != null
              ? Value(name)
              : const Value.absent(),
          cardType: latest ? Value(identity.cardType) : const Value.absent(),
          officialName: field('officialName', identity.officialName),
          issuerName: field('issuerName', identity.issuerName),
          cityName: field('cityName', identity.cityName),
          identificationSource:
              !hasIdentityObservation ||
                  identity.identificationSource == 'unknown' ||
                  !newer('identity')
              ? const Value.absent()
              : Value(identity.identificationSource),
          identificationConfidence: hasIdentityObservation && newer('identity')
              ? _observed(identity.confidence)
              : const Value.absent(),
          cardNumber: field('cardNumber', cardNumber),
          balanceFen: updateBalance ? Value(balanceFen) : const Value.absent(),
          currencyCode: updateBalance
              ? Value(currencyCode)
              : const Value.absent(),
          transactionCount: field('transactionCount', transactionCount),
          sessionDataJson: latest ? Value(summaryPayload) : const Value.absent(),
          lastReadAt: latest ? Value(at) : const Value.absent(),
          updatedAt: Value(at > existing.updatedAt ? at : existing.updatedAt),
        ),
      );
    }
    await _rememberObservationTimes(cardId, {
      if (cardNumber != null) 'cardNumber': at,
      if (balanceFen != null) 'balanceFen': at,
      if (transactionCount != null) 'transactionCount': at,
      if (identity.officialName != null) 'officialName': at,
      if (identity.issuerName != null) 'issuerName': at,
      if (identity.cityName != null) 'cityName': at,
      if (hasIdentityObservation) 'identity': at,
    });
    final String batchId;
    // 完整备份可能带来内容相同、ID 不同的批次。只更新最新匹配项，
    // 其他批次仍承载各自的原始证据、扩展字段与余额来源引用。
    {
      batchId = matched?.id ?? const Uuid().v4();
      final parser =
          parseVersion ??
          CardSessionSnapshot.decodeResult(payload).snapshot?.parseVersion ??
          1;
      if (matched == null) {
        await db
            .into(db.cardReadBatches)
            .insert(
              CardReadBatchesCompanion.insert(
                id: batchId,
                cardId: cardId,
                cardFingerprint: fingerprint,
                readAt: at,
                parseVersion: Value(parser),
                payloadJson: payload,
              ),
            );
      } else if (at > matched.readAt && refreshReplay) {
        // Keep the newest existing ID and its original capture time so
        // retained balance sources and JSON batch extensions continue to
        // point at the replaced capture. The card and field timestamps carry
        // the newer observations without relabelling the batch chronology.
        await (db.update(
          db.cardReadBatches,
        )..where((t) => t.id.equals(batchId))).write(
          CardReadBatchesCompanion(
            cardFingerprint: Value(fingerprint),
            parseVersion: Value(parser),
            payloadJson: Value(payload),
          ),
        );
      }
    }
    if (beforeDocumentRefresh != null) {
      await beforeDocumentRefresh(
        cardId,
        matched?.readAt == at ? batchId : null,
      );
    }
    final document = await store.refresh(cardId, verifiedPrevious: previous);
    if (document == null) throw StateError('无法确认写入的卡片档案');
    return (card: document.card, batchId: batchId);
  }

  Future<List<CardReadBatch>> _prepareReadBatches(
    CardArchiveDocument previous,
  ) async {
    final indexed = await db.archiveBatchesFor(
      previous.card.id,
      newestFirst: true,
    );
    final byId = <String, CardReadBatch>{};
    for (final batch in indexed) {
      CardArchiveDocument.checkBatchOwner(previous.card, batch);
      byId[batch.id] = batch;
    }
    final missing = <CardReadBatch>[];
    for (final batch in previous.batches) {
      final stored = byId[batch.id];
      if (stored == null) {
        missing.add(batch);
      } else if (stored != batch) {
        throw const FormatException('档案批次与索引内容不一致，未覆盖已有记录');
      }
    }
    if (missing.isEmpty) return indexed;
    // Plain inserts keep the transaction atomic if another card owns an ID.
    await db.batch((batch) => batch.insertAll(db.cardReadBatches, missing));
    return db.archiveBatchesFor(previous.card.id, newestFirst: true);
  }

  // Resolve before claiming the save so that skip/ask apply to imported
  // cards too. Only the eventual writer attaches the NFC fingerprint.
  Future<SavedCard?> matchRead(PendingCardSave capture) async {
    final direct = await cardByFingerprint(capture.fingerprint);
    if (direct != null) return direct;
    return matchImportedRead(capture);
  }

  /// Called only after a direct fingerprint miss. Only one unbound archive
  /// with matching captured application evidence can stand in for the card.
  Future<SavedCard?> matchImportedRead(PendingCardSave capture) async {
    final fingerprint = capture.fingerprint;
    if (!fingerprint.startsWith('tunion:') &&
        !fingerprint.startsWith('city_union:') &&
        !fingerprint.startsWith('lingnan_tong:')) {
      return null;
    }
    final fingerprints = {
      fingerprint,
      ...storedCuFingerprints(capture.sessionDataJson),
    };
    final ids = await _matchingTuReaderIds(
      fingerprints.where(_tuReaderIdentity.hasMatch).toSet(),
    );
    if (ids.isEmpty) return null;
    final payloads = await db.archiveRows(
      'SELECT d.card_id, d.payload_json, s.card_fingerprint '
      'FROM saved_cards s JOIN archive_documents d ON d.card_id=s.id '
      'WHERE s.id IN (SELECT value FROM json_each(?)) AND s.card_type=? '
      "AND s.card_fingerprint LIKE 'tu-reader-%' AND s.last_read_at IS NULL",
      [
        Variable(jsonEncode(ids.toList())),
        Variable(CardTypes.importedTuReader),
      ],
    );
    CardArchiveDocument? matched;
    for (final row in payloads) {
      final CardArchiveDocument document;
      try {
        document = CardArchiveDocument.decode(row.read<String>('payload_json'));
      } on FormatException {
        continue;
      }
      final id = row.read<String>('card_id');
      if (document.card.id != id ||
          document.card.cardFingerprint !=
              row.read<String>('card_fingerprint') ||
          document.batches.isNotEmpty ||
          document.card.sessionDataJson != null ||
          !tuReaderCardFingerprints(document.cardExtensions)
              .any(fingerprints.contains)) {
        continue;
      }
      if (matched != null) return null;
      matched = document;
    }
    return matched?.card;
  }

  CardReadBatch? _newestEquivalentBatch(
    List<CardReadBatch> batches,
    String payload, {
    int? latePartialAt,
  }) {
    // The ownership check already fetched these rows in replay priority.
    // A byte-identical latest batch needs no extra snapshot decoding.
    late final incoming = CardSessionSnapshot.contentIdentity(payload);
    for (final batch in batches) {
      late final stored = CardSessionSnapshot.contentIdentity(batch.payloadJson);
      if (batch.payloadJson == payload ||
          incoming != null && stored == incoming) {
        return batch;
      }
      // Retrying a partial read after another balance arrived must not
      // attach that future balance or duplicate the original observation.
      // This path cannot refresh a batch or replace its original link.
      if (batch.readAt == latePartialAt &&
          batch.payloadJson.contains('"retainedBalanceSource"') &&
          !payload.contains('"retainedBalanceSource"') &&
          incoming != null &&
          stored != null) {
        final previous = CardSessionSnapshot.decode(batch.payloadJson);
        final link = ArchiveBalanceSource.fromJson(
          previous?.extensions['retainedBalanceSource'],
        );
        if (link != null &&
            link.observedAt <= batch.readAt &&
            CardSessionSnapshot.contentIdentity(
                  withRetainedBalanceSource(payload, link),
                ) ==
                stored) {
          return batch;
        }
      }
    }
    return null;
  }

  Future<void> _rememberObservationTimes(
    String cardId,
    Map<String, int> times,
  ) async {
    for (final entry in times.entries) {
      await db.customStatement(
        'INSERT INTO archive_field_observation_times(card_id,field_name,observed_at) VALUES(?,?,?) '
        'ON CONFLICT(card_id,field_name) DO UPDATE SET observed_at='
        'MAX(archive_field_observation_times.observed_at,excluded.observed_at)',
        [cardId, entry.key, entry.value],
      );
    }
  }

  /// 设置用户自定义名称（trim 后为空视为清除，恢复展示正式卡名）。
  Future<void> renameCard(String id, String? customName) async {
    final name = customName?.trim();

    await db.transaction(() async {
      // Rename the complete document. Rebuilding it from the legacy indexes
      // can discard a capture (and its extensions) that exists only in JSON.
      final store = ArchiveDocumentStore(db);
      final document = await store.read(id);
      if (document == null) throw StateError('卡片档案已不存在，无法保存名称');
      final updated = document.card.copyWith(
        customName: Value(name == null || name.isEmpty ? null : name),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      final update = db.update(db.savedCards)..where((t) => t.id.equals(id));
      final changed = await update.write(
        SavedCardsCompanion(
          customName: Value(updated.customName),
          updatedAt: Value(updated.updatedAt),
        ),
      );
      if (changed == 0) throw StateError('卡片档案已不存在，无法保存名称');
      await store.put(document.copyWith(card: updated));
    });
  }

  /// Save user-entered Suica card-back metadata without changing captured NFC
  /// fields, read timestamps or immutable batch payloads. The relational update
  /// only invalidates existing history/list streams; JSON owns this metadata.
  Future<void> setSuicaManualNumber(String cardId, String? value) async {
    final normalized = normalizeSuicaManualNumber(value);
    await db.transaction(() async {
      final card = await db.archiveCardById(cardId).getSingleOrNull();
      if (card == null) throw StateError('卡片档案已不存在，无法保存卡面号码');
      final idm = RegExp(r'^felica:suica:idm:([0-9A-Fa-f]{16})$')
          .firstMatch(card.cardFingerprint)
          ?.group(1);
      if (card.cardType != CardTypes.suica ||
          CardFingerprint.buildSuica(idm) == null) {
        throw StateError('只有具有有效 IDm 的 Suica 档案可以保存卡面号码');
      }

      final store = ArchiveDocumentStore(db);
      final document = await store.read(cardId);
      if (document == null ||
          document.card.id != cardId ||
          document.card.cardFingerprint != card.cardFingerprint) {
        throw const FormatException('卡片 JSON 档案与索引身份不一致，未修改卡面号码');
      }
      final previous = document.cardExtensions['suicaManualNumber'];
      if (document.cardExtensions.containsKey('suicaManualNumber') &&
          !SuicaManualNumber.isSupportedJson(previous)) {
        throw const FormatException('已保存的卡面号码格式损坏或版本不受支持，原始数据未覆盖');
      }
      if (previous is Map && previous['value'] == normalized) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      // A restored timestamp may already be the last representable instant.
      final at = (card.updatedAt + 1).clamp(now, 8640000000000000);
      final updated = document.copyWith(
        card: document.card.copyWith(updatedAt: at),
        cardExtensions: {
          ...document.cardExtensions,
          'suicaManualNumber': {
            if (previous is Map) ...Map<String, dynamic>.from(previous),
            'version': 1,
            'source': 'user',
            'value': normalized,
            'updatedAt': at,
          },
        },
      );
      await (db.update(db.savedCards)..where((t) => t.id.equals(cardId))).write(
        SavedCardsCompanion(updatedAt: Value(at)),
      );
      await store.put(updated);
    });
  }

  /// 删除卡片档案及其全部读取批次（同一事务，避免残留孤儿批次数据）；
  /// 返回是否确实删除了档案（档案不存在时返回 false）。
  /// 列表 / 详情页数据流会随删除自动刷新；该卡再次读取时可重新建档。
  Future<bool> deleteCard(String id) =>
      db.transaction(() => _deleteCardRows(id));

  Future<bool> _deleteCardRows(String id) async {
    await db.customStatement(
      'DELETE FROM archive_field_observation_times WHERE card_id=?',
      [id],
    );
    await (db.delete(
      db.cardReadBatches,
    )..where((t) => t.cardId.equals(id))).go();
    final count = await (db.delete(
      db.savedCards,
    )..where((t) => t.id.equals(id))).go();
    db.invalidateDeletion(id);
    return count > 0;
  }

  // A backdated batch need not advance either timestamp. An import may
  // replace just the document, without even changing the batch count.
  // Track both without transferring session JSON to prepare the artwork.
  Future<ArchiveDeletionTarget?> deletionTarget(String id) async {
    final revision = db.deletionRevision(id);
    final row = await db.archiveRow(
      'SELECT $_walletColumns, balance_fen, currency_code, '
      '(SELECT COUNT(*) FROM card_read_batches WHERE card_id = s.id) AS batches '
      'FROM saved_cards s WHERE id = ?',
      [Variable(id)],
    );
    if (row == null) {
      db.invalidateDeletion(id);
      return null;
    }
    return (
      card: db.savedCards.map(row.data),
      batchCount: row.read<int>('batches'),
      documentRevision: revision,
    );
  }

  /// Keeps an in-memory undo token; archive bytes, including any unreadable or
  /// future-version document, are never decoded/re-encoded by deletion.
  Future<ArchiveCardDeletion?> deleteCardWithUndo(
    String id, {
    ArchiveDeletionTarget? expected,
  }) => db.transaction(() async {
    if (expected != null && await deletionTarget(id) != expected) {
      throw const ArchiveDeletionChanged();
    }
    final card = await db.archiveCardById(id).getSingleOrNull();
    if (card == null) return null;
    final batches = await db.archiveBatchesFor(id);
    final times = await db.archiveObservationRows(id);
    final document = await db.archiveRow(
      'SELECT payload_json, dirty FROM archive_documents WHERE card_id=?',
      [Variable<String>(id)],
    );
    if (!await _deleteCardRows(id)) return null;
    return ArchiveCardDeletion._(card, batches, times, document);
  });

  /// Do not overwrite an archive recreated by a read/import during the undo window.
  Future<bool> undoCardDeletion(
    ArchiveCardDeletion deletion, {
    bool keepBothSources = false,
  }) => db.transaction(() async {
    final card = deletion._card;
    final existing =
        await (db.select(db.savedCards)..where(
              (t) =>
                  t.id.equals(card.id) |
                  t.cardFingerprint.equals(card.cardFingerprint),
            ))
            .get();
    if (existing.isNotEmpty) return false;
    final document = deletion._document;
    if (document != null && document.read<int>('dirty') == 0) {
      // A clean document can own more batches than the rows below. Check
      // those IDs as well, leaving opaque and unsupported undo bytes intact.
      if (await ArchiveDocumentStore(db).hasIndexedBatch(
        document.read<String>('payload_json'),
      )) {
        throw const FormatException('读取批次已被其他卡片使用，未撤回删除');
      }
    }
    if (!keepBothSources && await _hasUndoSourceConflict(deletion)) {
      throw const ArchiveUndoSourceConflict();
    }
    await db.into(db.savedCards).insert(card);
    await db.batch(
      (batch) => batch.insertAll(db.cardReadBatches, deletion._batches),
    );
    for (final row in deletion._times) {
      await db.customStatement(
        'INSERT INTO archive_field_observation_times(card_id,field_name,observed_at) VALUES(?,?,?)',
        [card.id, row.read<String>('field_name'), row.read<int>('observed_at')],
      );
    }
    if (deletion._document case final row?) {
      await db.customStatement(
        'INSERT INTO archive_documents(card_id,payload_json,dirty) VALUES(?,?,?)',
        [card.id, row.read<String>('payload_json'), row.read<int>('dirty')],
      );
    }
    return true;
  });

  Selectable<SavedCard> _orderedCards() => db.select(db.savedCards)
    ..orderBy([
      (t) => OrderingTerm(
        expression: t.lastReadAt,
        mode: OrderingMode.desc,
        nulls: NullsOrder.last,
      ),
      (t) => OrderingTerm.desc(t.updatedAt),
      (t) => OrderingTerm.asc(t.id),
    ]);

  /// 卡片档案列表（最近读取优先，其次最近更新）。
  Stream<List<SavedCard>> watchCards() => _orderedCards().watch();

  /// 一次性获取全部卡片档案（排序同 [watchCards]），供导出使用。
  Future<List<SavedCard>> getAllCards() => _orderedCards().get();

  /// 单张档案数据流（卡片详情页监听改名 / 重复读取更新）；不存在时为空。
  Stream<SavedCard?> watchCard(String id) {
    return db.archiveCardById(id).watchSingleOrNull();
  }

  /// 单张档案的读取批次流（新批次优先）：详情页历史累积与按批重解析入口。
  Stream<List<CardReadBatch>> watchBatches(String cardId) {
    return db
        .customSelect(
          'SELECT b.* FROM card_read_batches b JOIN saved_cards s '
          'ON s.id=b.card_id AND s.card_fingerprint=b.card_fingerprint '
          'WHERE b.card_id=? ORDER BY b.read_at DESC, b.id DESC',
          variables: [Variable(cardId)],
          readsFrom: {db.cardReadBatches, db.savedCards},
        )
        .watch()
        .map((rows) => [for (final row in rows) db.cardReadBatches.map(row.data)]);
  }

  // Drift invalidates by table. Watching a constant avoids transferring card
  // and batch payloads just to trigger the consistent read transaction.
  Stream<List<QueryRow>> get _archiveChanges => db
      .customSelect('SELECT 1', readsFrom: {db.savedCards, db.cardReadBatches})
      .watch();

  Stream<ArchiveRows> watchArchiveRows(String cardId) =>
      _archiveChanges.asyncMap((_) => getArchiveRows(cardId));

  /// Wallet ordering and identity only. Session JSON, documents and read
  /// batches may each contain thousands of records.
  static const _walletColumns =
      'id, card_fingerprint, card_type, identification_source, '
      'official_name, custom_name, city_name, card_number, last_read_at, created_at, updated_at';
  static const _walletOrder =
      'ORDER BY last_read_at DESC, updated_at DESC, id ASC';

  /// The first cards can include cards with no saved artwork. Do not start
  /// the live wallet subscription or transfer any card contents on this pass.
  Future<List<String>> walletDetailCandidates({required int limit}) async {
    if (limit <= 0) return const [];
    final rows = await db.archiveRows(
      'SELECT id FROM saved_cards $_walletOrder LIMIT ?',
      [Variable(limit)],
    );
    return [for (final row in rows) row.read<String>('id')];
  }

  /// A one-shot, bounded lookup for startup. Ignore orphaned face files and
  /// keep session JSON, batches and the live wallet subscription off this path.
  Future<List<SavedCard>> walletFaceCandidates({
    required int limit,
    Set<String>? ids,
  }) async {
    if (limit <= 0 || ids?.isEmpty == true) return const [];
    final filter = ids == null
        ? ''
        : 'WHERE id IN (SELECT value FROM json_each(?))';
    final rows = await db.archiveRows(
      'SELECT $_walletColumns FROM saved_cards $filter $_walletOrder LIMIT ?',
      [if (ids != null) Variable(jsonEncode(ids.toList())), Variable(limit)],
    );
    return [for (final row in rows) db.savedCards.map(row.data)];
  }

  Stream<List<SavedCard>> watchWalletIndex() => db
      .customSelect(
        'SELECT $_walletColumns FROM saved_cards $_walletOrder',
        readsFrom: {db.savedCards, db.cardReadBatches},
      )
      .watch()
      .map((rows) => [for (final row in rows) db.savedCards.map(row.data)]);

  /// The visible wallet row needs the last capture and the imported
  /// application headers, independently of the size of the imported ledger.
  Future<({SavedCard card, Map<String, dynamic> extensions})?> walletPreview(
    String id,
  ) async {
    // Read both headers from one SQLite snapshot. An immediate tap no longer
    // queues behind an open transaction for each row of the first viewport.
    // Transfer only header evidence to Dart. Construct a transient display
    // snapshot so balance and application rules stay owned by their decoders.
    // Keep an absent serial distinct from an explicitly recorded null. The
    // per-transaction provenance belongs to the complete archive, not a row.
    // Imported snapshots are appended in import order, not observation order.
    // Keep earlier wallet numbers even when a balance read failed. They
    // can rule out a balance that belongs to a different card.
    final summary = await db.archiveRow(
      r'''
      WITH document AS (
        SELECT CASE WHEN instr(payload_json, '"tuReader') OR instr(payload_json, '\u')
                    THEN CASE WHEN json_valid(payload_json) THEN payload_json END END AS doc
        FROM archive_documents WHERE card_id=?1
      ), imported AS (
        SELECT json_extract(doc, '$.card.cardFingerprint') AS fingerprint,
          json_extract(doc, '$.card.tuReaderCardInfo') AS info,
          (SELECT json_group_object(s.key, json_insert(
             CASE WHEN json_array_length(s.value)>1 THEN (
               SELECT json_group_array(json_object(
                 'card', json_object(
                   'card_id', h.value -> '$.card.card_id',
                   'card_type', h.value -> '$.card.card_type',
                   'last_read_at', h.value -> '$.card.last_read_at'),
                 'apps', json_array(json_object(
                   'app_id', a.value -> '$.app_id',
                   'selected_aid', a.value -> '$.selected_aid',
                   'app_card_number', a.value -> '$.app_card_number',
                   'read_at', a.value -> '$.read_at',
                   'balance_fen', a.value -> '$.balance_fen',
                   'balance_resp', a.value -> '$.balance_resp'))
               ))
               FROM json_each(json_remove(s.value,'$[#-1]')) h
               CROSS JOIN json_each(CASE WHEN h.type='object' THEN h.value END,'$.apps') a
               WHERE a.type='object' AND json_type(h.value,'$.apps')='array'
                 AND json_type(h.value,'$.card')='object'
                 AND (json_type(a.value,'$.balance_fen')='integer'
                      OR json_type(a.value,'$.app_card_number')='text'
                      OR json_type(a.value,'$.balance_resp')='text')
             ) ELSE '[]' END,
             '$[#]', json_object('card', s.value -> '$[#-1].card', 'apps', s.value -> '$[#-1].apps')
           )) FROM json_each(doc, '$.card.tuReaderDatabase') s
             WHERE s.type='array') AS sources
        FROM document
        WHERE json_extract(doc, '$.format')='trafarch.card' AND json_extract(doc, '$.version')=1
          AND json_extract(doc, '$.card.id')=?1
          AND json_type(doc, '$.card.cardFingerprint')='text'
      )
      '''
          'SELECT $_walletColumns, balance_fen, currency_code, imported.info, imported.sources, '
          r'''
        CASE WHEN json_valid(j) THEN CASE WHEN json_type(j,'$.trips')='array'
        THEN json_object(
          'v', coalesce(j -> '$.v', 1), 'parseVersion', j -> '$.parseVersion',
          'context', j -> '$.context', 'observations', j -> '$.observations',
          'macauPass', CASE WHEN json_type(j, '$.macauPass')='object' THEN
             json_object('version', j -> '$.macauPass.version', 'balance', j -> '$.macauPass.balance') END,
          'octopusPurse', CASE WHEN json_extract(j, '$.octopusPurse.version')=2 THEN
             json_object(
               'version', j -> '$.octopusPurse.version',
               'idm', j -> '$.octopusPurse.idm',
               'issueType', j -> '$.octopusPurse.issueType',
               'raw', j -> '$.octopusPurse.raw',
               'reserveMinor', j -> '$.octopusPurse.reserveMinor',
               'amountMinor', j -> '$.octopusPurse.amountMinor')
             WHEN json_type(j, '$.octopusPurse.version') IS NULL AND
                  json_type(j, '$.octopusPurse.format')='text' THEN
             json_object('format', j -> '$.octopusPurse.format',
                         'idm', j -> '$.octopusPurse.idm',
                         'raw', j -> '$.octopusPurse.raw') END,
          -- Older standalone Octopus captures have only the 0117 block.
          -- Let the normal decoder verify its owner and the complete bytes.
          'felicaSystems', CASE WHEN (json_extract(j, '$.octopusPurse.raw') IN (0, 4294967295)
              OR (card_type='octopus' AND json_extract(j, '$.octopusPurse') IS NULL))
              AND json_type(j, '$.felicaSystems."8008".rawBlocks')='array' THEN
            json_object('8008', json_object(
              'idm', j -> '$.felicaSystems."8008".idm',
              'rawBlocks', json((SELECT CASE WHEN count(*)=1 THEN json_array(json_object(
                'label', '0117 / 0', 'bytes', CASE WHEN json_array_length(b.value, '$.bytes')=16
                  THEN b.value -> '$.bytes' END)) ELSE '[]' END
                FROM json_each(j, '$.felicaSystems."8008".rawBlocks') b
                WHERE b.type='object' AND json_extract(b.value, '$.label')='0117 / 0'
                  AND json_extract(b.value, '$.error') IS NULL))
            )) END,
          'recordProvenance', CASE
            WHEN json_type(j, '$.recordProvenance.rawApplicationSerial') IS NOT NULL
              THEN json_object('rawApplicationSerial', j -> '$.recordProvenance.rawApplicationSerial')
            WHEN json_type(j, '$.recordProvenance')='object' THEN json('{}')
            ELSE j -> '$.recordProvenance' END,
          'applicationEvidence', CASE WHEN json_type(j, '$.applicationEvidence')='array'
            THEN json((SELECT json_group_array(CASE WHEN e.type='object' THEN json_object(
              'appId', e.value -> '$.appId', 'displayName', e.value -> '$.displayName',
              'confirmed', e.value -> '$.confirmed', 'cardNumber', e.value -> '$.cardNumber',
              'balanceFen', CASE WHEN json_extract(e.value, '$.appId') IN ('tft','tu')
                THEN e.value -> '$.balanceFen' END,
              -- Count decoded transactions (including credits), never SELECT
              -- or other physical frames. Keep the records out of the preview.
              'recordCount', CASE WHEN json_extract(e.value, '$.appId')='tft' THEN
                CASE WHEN json_type(e.value, '$.recordCount')='integer'
                          AND json_extract(e.value, '$.recordCount')>0
                  THEN e.value -> '$.recordCount'
                  WHEN json_extract(e.value, '$.payload.kind')='read_result'
                       AND json_type(e.value, '$.payload.records')='array'
                  THEN (SELECT count(*) FROM json_each(e.value,'$.payload.records') r
                        WHERE r.type='object' AND json_type(r.value, '$.type')='integer'
                          AND json_extract(r.value, '$.type')=2)
                END END,
              'payload', CASE WHEN json_extract(e.value, '$.appId')='tft' THEN json_object(
                'kind', e.value -> '$.payload.kind',
                'cardNumber', e.value -> '$.payload.cardNumber',
                'displayCardNumber', e.value -> '$.payload.displayCardNumber',
                'balanceFen', e.value -> '$.payload.balanceFen',
                'currencyCode', e.value -> '$.payload.currencyCode',
                'observations', json_object(
                  'tft.monthlyCounts', e.value -> '$.payload.observations."tft.monthlyCounts"'
                )
              ) END
            ) END) FROM json_each(j,'$.applicationEvidence') e)) END,
          'trips', json('[]'), 'rails', json('[]'), 'buses', json('[]'),
          'cycle', json('[]'), 'rawEvidence', json('[]')
        ) END END AS session_data_json
      FROM (SELECT *, session_data_json AS j FROM saved_cards WHERE id=?1)
      LEFT JOIN imported ON imported.fingerprint=card_fingerprint
      ''',
      [Variable(id)],
    );
    if (summary == null) return null;
    final card = db.savedCards.map(summary.data);
    final info = summary.readNullable<String>('info');
    final sources = summary.readNullable<String>('sources');
    return (
      card: card,
      extensions: <String, dynamic>{
        if (info != null) 'tuReaderCardInfo': jsonDecode(info),
        if (sources != null && sources != '{}')
          'tuReaderDatabase': jsonDecode(sources),
      },
    );
  }

  /// Only take an intact document for one startup or visible wallet card.
  /// Skip oversized and dirty documents before transferring their payloads.
  /// Matching imports and resolving fallback batches remain foreground work.
  Future<WalletDetailInput?> walletDetailInput(String id) async {
    final entry = await _walletDocument(id, speculative: true);
    return entry == null ? null : WalletDetailInput._(entry);
  }

  // Check the archive and the absence of competing imports in the same
  // SQLite snapshot. Any uncertain match goes through the full transaction.
  Future<_ArchiveListInput?> _walletDocument(
    String id, {
    bool speculative = false,
    Set<String> excludeImports = const {},
  }) async {
    const maxInputBytes = 2 * 1024 * 1024;
    // Once a large card has a durable projection, a speculative decode of
    // its original captures would compete with the requested report or tap.
    const smallDocumentBytes = 128 * 1024;
    final row = await db.archiveRow(
      '''
      SELECT s.*, d.payload_json, d.dirty, v.revision AS display_revision
      FROM saved_cards s JOIN archive_documents d ON d.card_id=s.id
      LEFT JOIN archive_display_index v ON v.card_id=s.id
      WHERE s.id=? AND d.dirty=0
        AND octet_length(d.payload_json)
            + coalesce(octet_length(s.session_data_json), 0) <= ?
        ${speculative ? 'AND (v.body IS NULL OR octet_length(d.payload_json)<$smallDocumentBytes)' : ''}
        ${excludeImports.isEmpty ? '' : 'AND ${ArchiveIdentityIndex.noMatchingImport}'}
      ''',
      [
        Variable(id),
        Variable(maxInputBytes),
        if (excludeImports.isNotEmpty)
          Variable(jsonEncode(excludeImports.toList())),
      ],
    );
    return row == null ? null : _listEntry(row, const []);
  }

  // Subscribe before the first lookup so edits racing that read are observed.
  // There is no initial SELECT 1 or replay of a cached Drift query result.
  Stream<void> get _detailChanges => Stream.multi((events) {
    final changes = db
        .tableUpdates(
          TableUpdateQuery.onAllTables([db.savedCards, db.cardReadBatches]),
        )
        .listen(
          (_) => events.add(null),
          onError: events.addError,
          onDone: events.close,
        );
    events.onCancel = changes.cancel;
    events.add(null);
  });

  /// Include competing imports as well as reverse matches when opening an old
  /// standalone import. Ambiguous identities must remain separate in detail.
  Stream<List<ArchiveRows>> watchArchiveRowsForDetail(
    String id, {
    ArchiveDetailCache? cache,
  }) {
    final detail = cache ?? ArchiveDetailCache();
    return _detailChanges
        .asyncMap((_) async {
          if (detail._selected case (final source, final selection)
              when source.card.id == id &&
                  source.dirty == 0 &&
                  selection.imported.isEmpty &&
                  selection.row.documentReadIssue == null) {
            final fingerprints = {source.card.cardFingerprint, ...selection.cu};
            final entry = await _walletDocument(
              id,
              excludeImports: fingerprints
                  .where(_tuReaderIdentity.hasMatch)
                  .toSet(),
            );
            if (entry != null && _sameArchiveListInput(source, entry)) {
              return (inputs: [entry], decoded: {id: selection.row});
            }
          }
          _ArchiveListInput? decoding;
          return _withArchiveLookups((lookup) async {
            // The large-document decode runs outside this transaction. A
            // replacement (even equal length/time) or dirty index rotates
            // the revision, so only changed inputs need a second transfer.
            final previousInput = decoding;
            final selected =
                previousInput != null &&
                    previousInput.dirty == 0 &&
                    previousInput.revision != null &&
                    await ArchiveDisplayIndex(db)
                        .isCurrent((id: id, revision: previousInput.revision!))
                ? [previousInput]
                : await _listInputs(cardIds: {id});
            final entry = selected.singleOrNull;
            decoding = entry;
            final previous = detail._selected;
            if (entry == null) {
              detail._selected = null;
            } else if (previous == null ||
                !_sameArchiveListInput(previous.$1, entry)) {
              final selection = lookup(entry);
              if (selection == null) return null;
              detail._selected = (entry, selection);
            }
            final selection = detail._selected?.$2;
            final selectedRow = selection?.row;
            final importIdentities = selection?.imported ?? const <String>{};
            final reverse = importIdentities.isEmpty
                ? <String>{}
                : await _matchingCapturedIds(importIdentities);
            reverse.remove(id);
            final candidates = await _listInputs(cardIds: reverse);
            final identities = selection == null
                ? <String>{}
                : {selection.row.card!.cardFingerprint, ...selection.cu};
            final decoded = <String, ArchiveRows>{id: ?selectedRow};
            for (final candidate in candidates) {
              final match = lookup(candidate);
              if (match == null) continue;
              decoded[candidate.card.id] = match.row;
              identities.addAll([match.row.card!.cardFingerprint, ...match.cu]);
            }
            if (candidates.any(
              (entry) => !decoded.containsKey(entry.card.id),
            )) {
              return null;
            }
            final related = await _matchingTuReaderIds(
              identities.where(_tuReaderIdentity.hasMatch).toSet(),
            );
            related.removeAll({id, ...reverse});
            return (
              inputs: [
                ...selected,
                ...candidates,
                ...await _listInputs(cardIds: related),
              ],
              decoded: decoded,
            );
          });
        })
        .distinct((a, b) => _sameArchiveListInputs(a.inputs, b.inputs))
        .asyncMap((data) => _listRows(data.inputs, decoded: data.decoded));
  }

  Stream<List<ArchiveRows>> watchAllArchiveRows() => _archiveChanges
      .asyncMap((_) => db.transaction(() => _listInputs()))
      .asyncMap((entries) => _listRows(entries));

  ArchiveDisplayIndex get displayIndex => ArchiveDisplayIndex(db);

  Stream<bool> watchDisplayRevision(ArchiveDisplayKey key) =>
      _detailChanges.asyncMap((_) => displayIndex.matches(key)).distinct();

  /// Keep all companion and ambiguous imports in the original matching pass.
  /// Standalone indexed cards need neither a scalar nor a batch transfer.
  Stream<ArchiveReportInput> watchReportInputs() =>
      _detailChanges.asyncMap((_) => reportInput());

  Future<ArchiveReportInput> reportInput({bool full = false}) async {
    if (!full) {
      final rows = await displayIndex.forReport();
      if (rows.every((row) => row.body != null || row.document != null)) {
        return ArchiveReportInput._(rows, const []);
      }
    }
    // Reacquire the complete selection inside the fallback snapshot. Never
    // join an earlier display result to a newer set of related imports.
    return db.transaction(() async {
      if (full) return ArchiveReportInput._(const [], await _listInputs());
      await ArchiveIdentityIndex(db).prepare(captured: false);
      final rows = await displayIndex.forReport();
      final missing = {
        for (final row in rows)
          if (row.body == null && row.document == null) row.id,
      };
      return ArchiveReportInput._(rows, await _listInputs(cardIds: missing));
    });
  }

  /// Observe the saved card and every imported card whose application evidence
  /// matches this read. The caller can still reject ambiguous import matches.
  Stream<List<ArchiveRows>> watchArchiveRowsForRead({
    required String? fingerprint,
    required Set<String> tuReaderFingerprints,
  }) {
    final identities = {
      ?fingerprint,
      ...tuReaderFingerprints,
    }.where((id) => _tuReaderIdentity.hasMatch(id)).toSet();
    if (fingerprint == null && identities.isEmpty) {
      return Stream.value(const []);
    }
    List<_ArchiveListInput> previousDirect = const [];
    ArchiveRows? directRow;
    Set<String> storedCu = const {};
    return _archiveChanges
        .asyncMap(
          (_) => _withArchiveLookups((lookup) async {
            final direct = fingerprint == null
                ? const <_ArchiveListInput>[]
                : await _listInputs(fingerprint: fingerprint);
            if (!_sameArchiveListInputs(previousDirect, direct)) {
              final selection = direct.isEmpty ? null : lookup(direct.single);
              if (direct.isNotEmpty && selection == null) return null;
              previousDirect = direct;
              directRow = selection?.row;
              // A delayed TU read may omit the secondary CU identity. Only a
              // native archive's saved scalar can supply that evidence.
              storedCu =
                  directRow?.cardExtensions.containsKey('tuReaderDatabase') ==
                      true
                  ? const {}
                  : selection?.cu ?? const {};
            }
            final ids = await _matchingTuReaderIds({
              ...identities,
              ...storedCu,
            });
            ids.remove(directRow?.card?.id);
            final imported = await _listInputs(cardIds: ids);
            return (inputs: [...direct, ...imported], direct: directRow);
          }),
        )
        .distinct((a, b) => _sameArchiveListInputs(a.inputs, b.inputs))
        .asyncMap(
          (data) => _listRows(
            data.inputs,
            scoped: true,
            decoded: {?data.direct?.card?.id: ?data.direct},
          ),
        );
  }

  static final _tuReaderIdentity = RegExp(
    r'^(tunion|city_union|city_union_raw_issuer|lingnan_tong):[0-9A-F]+:[0-9A-F]{1,20}$',
  );

  Future<Set<String>> _matchingTuReaderIds(Set<String> identities) =>
      ArchiveIdentityIndex(db).matching(identities, captured: false);

  Future<void> prepareReadArchiveIndex() =>
      db.transaction(() => ArchiveIdentityIndex(db).prepare(captured: false));

  Future<Set<String>> _matchingCapturedIds(Set<String> identities) =>
      ArchiveIdentityIndex(db).matching(identities, captured: true);

  /// One row per card with the authoritative JSON. Only missing and dirty
  /// documents require relational batch payloads, regardless of archive size.
  Future<List<_ArchiveListInput>> _listInputs({
    Set<String>? cardIds,
    String? fingerprint,
  }) async {
    if (cardIds != null && cardIds.isEmpty) return const [];
    final filter = fingerprint != null
        ? 'WHERE s.card_fingerprint = ?'
        : cardIds != null
        ? 'WHERE s.id IN (SELECT value FROM json_each(?))'
        : '';
    final rows = await db.archiveRows(
      '''
      SELECT s.*, d.payload_json, d.dirty, v.revision AS display_revision,
        CASE WHEN d.dirty=0 THEN NULL ELSE (
          SELECT observed_at FROM archive_field_observation_times
          WHERE card_id=s.id AND field_name='balanceFen'
        ) END AS indexed_balance_at
      FROM saved_cards s LEFT JOIN archive_documents d ON d.card_id=s.id
      LEFT JOIN archive_display_index v ON v.card_id=s.id
      $filter
      ORDER BY s.last_read_at DESC, s.updated_at DESC, s.id ASC
    ''',
      [
        if (cardIds != null) Variable(jsonEncode(cardIds.toList())),
        if (fingerprint != null) Variable(fingerprint),
      ],
    );
    final fallbackIds = [
      for (final row in rows)
        if (row.readNullable<int>('dirty') != 0) row.read<String>('id'),
    ];
    final batches = <String, List<CardReadBatch>>{};
    if (fallbackIds.isNotEmpty) {
      final batchRows = await db.archiveRows(
        '''
        SELECT * FROM card_read_batches
        WHERE card_id IN (SELECT value FROM json_each(?))
        ORDER BY card_id, read_at DESC, id DESC
      ''',
        [Variable(jsonEncode(fallbackIds))],
      );
      for (final row in batchRows) {
        final batch = db.cardReadBatches.map(row.data);
        (batches[batch.cardId] ??= []).add(batch);
      }
    }
    return [
      for (final row in rows)
        _listEntry(
          row,
          batches[row.read<String>('id')] ?? const [],
          indexedBalanceAt: row.readNullable<int>('indexed_balance_at'),
        ),
    ];
  }

  _ArchiveListInput _listEntry(
    QueryRow row,
    List<CardReadBatch> batches, {
    int? indexedBalanceAt,
  }) => (
    card: db.savedCards.map(row.data),
    payload: row.readNullable<String>('payload_json'),
    dirty: row.readNullable<int>('dirty'),
    revision: row.readNullable<String>('display_revision'),
    indexedBalanceAt: indexedBalanceAt,
    batches: List<CardReadBatch>.unmodifiable(batches),
  );

  Future<List<ArchiveRows>> _listRows(
    List<_ArchiveListInput> entries, {
    bool scoped = false,
    Map<String, ArchiveRows> decoded = const {},
  }) async => List.unmodifiable([
    for (final entry in entries)
      if (decoded[entry.card.id] case final known?)
        known
      else if (await _readListInput(entry, _archiveRowsForList) case final row
          when !scoped || row.documentReadIssue == null)
        row,
  ]);

  // SQLite has already returned this card's immutable strings. Parsing the
  // full envelope (and any CU evidence inside the scalar) can take multiple
  // frames for a large saved capture. Small headers can be read directly.
  static bool _largeListInput(_ArchiveListInput entry) =>
      (entry.payload?.length ?? 0) >= 64 * 1024 ||
      (entry.card.sessionDataJson?.length ?? 0) >= 64 * 1024;

  static FutureOr<T> _readListInput<T>(
    _ArchiveListInput entry,
    T Function(_ArchiveListInput) decode,
  ) {
    if (_largeListInput(entry)) {
      return Isolate.run(
        () => decode(entry),
        debugName: 'TrafArch archive JSON',
      );
    }
    return decode(entry);
  }

  // A large card's identity can determine which other cards belong to the
  // query. Release the read transaction while parsing its JSON, then check
  // the exact input again before including those identities in a result.
  Future<T> _withArchiveLookups<T extends Object>(
    Future<T?> Function(_ArchiveListIdentity? Function(_ArchiveListInput)) read,
  ) async {
    final ready = <String, (_ArchiveListInput, _ArchiveListIdentity)>{};
    final pending = <_ArchiveListInput>[];
    _ArchiveListIdentity? lookup(_ArchiveListInput entry) {
      if (!_largeListInput(entry)) return _archiveListIdentity(entry);
      final known = ready[entry.card.id];
      if (known != null && _sameArchiveListInput(entry, known.$1)) {
        return known.$2;
      }
      pending.add(entry);
      return null;
    }

    while (true) {
      final result = await db.transaction(() => read(lookup));
      if (result != null) return result;
      for (final entry in pending) {
        ready[entry.card.id] = (
          entry,
          await _readListInput(entry, _archiveListIdentity),
        );
      }
      pending.clear();
    }
  }

  static _ArchiveListIdentity _archiveListIdentity(_ArchiveListInput entry) {
    final row = _archiveRowsForList(entry);
    return (
      row: row,
      cu: storedCuFingerprints(row.card?.sessionDataJson),
      imported: tuReaderCardFingerprints(row.cardExtensions),
    );
  }

  static ArchiveRows _archiveRowsForList(_ArchiveListInput entry) {
    final indexedCard = entry.card;
    final indexedBatches = entry.batches;
    final payload = entry.payload;
    try {
      for (final batch in indexedBatches) {
        CardArchiveDocument.checkBatchOwner(indexedCard, batch);
      }
      if (payload == null) {
        return ArchiveRows(
          card: indexedCard,
          batches: indexedBatches,
          balanceObservedAt: entry.indexedBalanceAt,
        );
      }
      final document = CardArchiveDocument.decode(payload);
      if (document.card.id != indexedCard.id ||
          document.card.cardFingerprint != indexedCard.cardFingerprint) {
        throw const FormatException('卡片 JSON 档案与索引身份不一致');
      }
      // A dirty document preserves JSON-only fields while current index rows
      // supply the latest card and batches, as ArchiveDocumentStore.read does.
      if (entry.dirty == 0) return ArchiveRows.fromDocument(document);
      return ArchiveRows(
        card: indexedCard,
        batches: indexedBatches,
        balanceObservedAt: entry.indexedBalanceAt,
        importedRecords: document.importedRecords,
        retainedSummaries: document.retainedSummaries,
        cardExtensions: document.cardExtensions,
      );
    } on FormatException catch (issue) {
      return ArchiveRows(
        card: indexedCard,
        batches: const [],
        documentReadIssue: issue,
      );
    }
  }

  Future<ArchiveRows> getArchiveRows(String cardId) => db.transaction(() async {
    final document = await ArchiveDocumentStore(db).read(cardId);
    return ArchiveRows.fromDocument(document);
  });

  /// A partial wallet preview can need an earlier balance. Transfer just
  /// the selected document to the worker, retaining the store's dirty-row
  /// repair path and releasing the read transaction before decoding it.
  Future<String?> readArchivePayload(String cardId) async =>
      (await exportDocumentPayloads(cardIds: {cardId})).singleOrNull;

  Future<void> refreshDocument(String cardId) => db.transaction(() async {
    await ArchiveDocumentStore(db).refresh(cardId);
  });

  Future<List<String>> exportDocumentPayloads({Set<String>? cardIds}) =>
      db.transaction(() async {
        final documents = await ArchiveDocumentStore(db)
            .readJsons(cardIds: cardIds);
        return List.unmodifiable(documents.values);
      });

  Future<List<ArchiveDocumentInput>> exportDocumentInputs({
    Set<String>? cardIds,
  }) => db.transaction(
    () => ArchiveDocumentStore(db).readForExport(cardIds: cardIds),
  );

  Future<List<CardArchiveDocument>> exportDocuments({
    Set<String>? cardIds,
  }) async {
    final inputs = await exportDocumentInputs(cardIds: cardIds);
    return List.unmodifiable(inputs.map((input) => input.decode()));
  }

  Future<ArchiveImportResult> previewImportDocuments(
    List<CardArchiveDocument> documents, {
    Map<String, String> legacyFields = const {},
    void Function(List<CardArchiveDocument>)? onPlanned,
  }) => db.transaction(
    () => ArchiveDocumentStore(db)
        .preview(documents, legacyFields: legacyFields, onPlanned: onPlanned),
  );

  Future<ArchiveImportResult> importDocuments(
    List<CardArchiveDocument> documents, {
    Set<ArchiveSourceOwner> confirmedSources = const {},
    Map<String, String> legacyFields = const {},
    ArchiveImportDisplays? displays,
  }) => db.transaction(
    () => ArchiveDocumentStore(db).import(
      documents,
      confirmedSources: confirmedSources,
      legacyFields: legacyFields,
      enqueueDisplay: displays?.enqueue,
    ),
  );

  Future<bool> _hasUndoSourceConflict(ArchiveCardDeletion deletion) async {
    final payload = deletion._document?.read<String>('payload_json');
    if (payload == null ||
        (!payload.contains('"tuReaderDatabase"') && !payload.contains(r'\u'))) {
      return false;
    }
    // Read just the source keys. Preserve the complete deletion payload,
    // even when it is from an unknown format or cannot be decoded.
    final rows = await db.archiveRows(
      r'''
      SELECT key FROM json_each(
        CASE WHEN json_valid(?1) THEN ?1 END, '$.card.tuReaderDatabase'
      ) WHERE typeof(key)='text'
      ''',
      [Variable(payload)],
    );
    return _hasTuReaderOwner({for (final row in rows) row.read<String>('key')});
  }

  /// Check the source keys only. The owning archive may be a physical card
  /// whose ID and fingerprint have no relation to the proposed new owner.
  Future<bool> _hasTuReaderOwner(Set<String> sources) async =>
      (await ArchiveDocumentStore(
        db,
      ).tuReaderOwners(sources, firstOnly: true)).isNotEmpty;

  /// Apply only the documents verified in the user's import or rematch preview.
  Future<void> applyImportedRecordPreview(
    List<CardArchiveDocument> documents,
    Map<String, String?> expected, {
    Set<String> unassignedSources = const {},
    Map<String, String> existingSourceOwners = const {},
  }) => db.transaction(() async {
    final store = ArchiveDocumentStore(db);
    // Undo can restore a second owner without changing the selected document.
    final owners = await store.tuReaderOwners({
      ...unassignedSources,
      ...existingSourceOwners.keys,
    }, firstOnly: existingSourceOwners.isEmpty);
    if (unassignedSources.any(owners.containsKey) ||
        existingSourceOwners.entries.any(
          (entry) => owners[entry.key]?.singleOrNull != entry.value,
        )) {
      throw StateError('行旅录卡片关联已变化，请重新预览');
    }
    final originals = await store.readJsons(
      cardIds: {for (final doc in documents) doc.card.id},
    );
    for (final document in documents) {
      final id = document.card.id;
      final original = originals[id];
      final before = expected[id];
      if (!expected.containsKey(id) ||
          original != before &&
              (original == null ||
                  CardArchiveDocument.decode(original).encode() != before)) {
        throw StateError('卡片档案已变化，请重新预览');
      }
    }
    final newCards = documents
        .where((document) => expected[document.card.id] == null)
        .toList();
    if (newCards.isNotEmpty) {
      final result = await store.import(newCards);
      if (result.insertedCards != newCards.length) {
        throw StateError('卡片档案已变化，请重新预览');
      }
    }
    await store.replaceImportedRecords([
      for (final document in documents)
        if (expected[document.card.id] case final before?
            when before != document.encode())
          document,
    ]);
  });
}

typedef _ArchiveListInput = ({
  SavedCard card,
  String? payload,
  int? dirty,
  String? revision,
  int? indexedBalanceAt,
  List<CardReadBatch> batches,
});

typedef _ArchiveListIdentity = ({
  ArchiveRows row,
  Set<String> cu,
  Set<String> imported,
});

/// A single database snapshot. Decode any unindexed envelopes on the report
/// worker instead of spawning one isolate per envelope and transferring the
/// decoded objects through the UI isolate.
class ArchiveReportInput {
  const ArchiveReportInput._(this._rows, this._raw);

  final List<ArchiveReportEntry> _rows;
  final List<_ArchiveListInput> _raw;

  Iterable<ArchiveDisplayEntry> get indexed sync* {
    for (final row in _rows) {
      if (row.body case final body?) {
        yield (key: (id: row.id, revision: row.revision!), body: body);
      }
    }
  }

  List<ArchiveRows> decodeRows() => [
    for (final row in _rows)
      if (row.document case final input?)
        ArchiveRows.fromDocument(input.decode()),
    for (final entry in _raw) CardRepository._archiveRowsForList(entry),
  ];
}

/// A detached, immutable input. Decode on the same worker as the journeys.
/// Only [CardRepository.watchArchiveRowsForDetail] can verify it for display.
class WalletDetailInput {
  const WalletDetailInput._(this._entry);
  final _ArchiveListInput _entry;

  ArchiveRows decodeInto(ArchiveDetailCache cache) {
    final selection = CardRepository._archiveListIdentity(_entry);
    cache._selected = (_entry, selection);
    return selection.row;
  }
}

/// One selected document for a wallet session. The repository always reads
/// SQLite first. Only an exact input match reuses the same decoded row, and
/// reverse matches and competing TU Reader imports are queried afresh.
class ArchiveDetailCache {
  (_ArchiveListInput, _ArchiveListIdentity)? _selected;
}

// Compare before decoding the document or projecting trips. Raw payload
// equality also detects imports or legacy writes with identical timestamps.
bool _sameArchiveListInputs(
  List<_ArchiveListInput> a,
  List<_ArchiveListInput> b,
) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_sameArchiveListInput(a[i], b[i])) return false;
  }
  return true;
}

bool _sameArchiveListInput(_ArchiveListInput left, _ArchiveListInput right) {
  if (left.card != right.card ||
      left.payload != right.payload ||
      left.dirty != right.dirty ||
      left.indexedBalanceAt != right.indexedBalanceAt ||
      left.batches.length != right.batches.length) {
    return false;
  }
  for (var j = 0; j < left.batches.length; j++) {
    if (left.batches[j] != right.batches[j]) return false;
  }
  return true;
}

class ArchiveCardDeletion {
  const ArchiveCardDeletion._(
    this._card,
    this._batches,
    this._times,
    this._document,
  );

  final SavedCard _card;
  final List<CardReadBatch> _batches;
  final List<QueryRow> _times;
  final QueryRow? _document;
}

class ArchiveRows {
  final SavedCard? card;
  final List<CardReadBatch> batches;
  final int? balanceObservedAt;
  final List<Map<String, dynamic>> importedRecords;
  final List<Map<String, dynamic>> retainedSummaries;
  final Map<String, dynamic> cardExtensions;
  final Object? documentReadIssue;
  const ArchiveRows({
    required this.card,
    required this.batches,
    this.balanceObservedAt,
    this.importedRecords = const [],
    this.retainedSummaries = const [],
    this.cardExtensions = const {},
    this.documentReadIssue,
  });

  factory ArchiveRows.fromDocument(CardArchiveDocument? document) =>
      ArchiveRows(
        card: document?.card,
        batches: document?.batches ?? const [],
        balanceObservedAt: document?.fieldObservationTimes['balanceFen'],
        importedRecords: document?.importedRecords ?? const [],
        retainedSummaries: document?.retainedSummaries ?? const [],
        cardExtensions: document?.cardExtensions ?? const {},
      );
}

Value<T> _observed<T>(T? value) =>
    value == null ? const Value.absent() : Value(value);

/// Only new, valid v3 captures receive explicit observation context. Legacy,
/// partial, corrupt and future envelopes are stored byte-for-byte unchanged.
String _capturePayload(
  PendingCardSave observed,
  String? raw, {
  required bool hasIdentityObservation,
  ArchiveContext? readContext,
  int? parseVersion,
}) {
  final decoded = raw == null ? null : CardSessionSnapshot.decodeResult(raw);
  if (decoded != null &&
      (decoded.formatVersion != 3 ||
          decoded.status != SnapshotDecodeStatus.supported)) {
    return raw!;
  }
  final capture =
      decoded?.snapshot ?? CardSessionSnapshot(parseVersion: parseVersion ?? 1);
  final context = readContext ?? capture.context;
  final currencyCode = observed.currencyCode;
  final observations = {
    'cardNumber': observed.cardNumber,
    'balanceFen': observed.balanceFen,
    'currencyCode': currencyCode,
    'transactionCount': observed.transactionCount,
  };
  final json = jsonDecode(capture.encode()) as Map<String, dynamic>;
  json['context'] = {
    ...context.toJson(),
    'currencyCode': context.currencyCode ?? currencyCode,
    // Existing repository amount fields are explicitly in hundredths. A
    // protocol adapter may supply another scale in readContext (e.g. JPY).
    'minorUnitDigits':
        context.minorUnitDigits ?? (currencyCode == null ? null : 2),
    'observedFields': {
      ...context.observedFields,
      for (final field in observations.entries) field.key: field.value != null,
    },
  };
  json['observations'] = {
    'officialName': observed.identity.officialName,
    'issuerName': observed.identity.issuerName,
    'cityName': observed.identity.cityName,
    'identity': hasIdentityObservation ? true : null,
    ...observations,
  };
  return jsonEncode(json);
}
