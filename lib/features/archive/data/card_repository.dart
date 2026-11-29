import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../application/tu_reader_card_info.dart';
import 'app_database.dart';
import 'archive_observation_times.dart';
import 'archive_document_store.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_archive_identity.dart';
import '../domain/card_fingerprint.dart';
import '../domain/card_session_snapshot.dart';
import '../domain/card_types.dart';
import '../domain/suica_manual_number.dart';

/// 卡片档案仓库：写入 / 更新识别结果，维护用户自定义名称。
///
/// 核心业务规则：重复读取与识别规则升级可以更新识别结果（正式卡名 /
/// 发行方 / 城市 / 最近读取时间），但绝不覆盖用户自定义名称。
class CardRepository {
  final AppDatabase db;

  CardRepository(this.db);

  /// 保存识别结果与读取快照：按 [fingerprint] 命中已有档案时更新识别字段、
  /// 读取快照（余额 / 货币 / 交易条数）与最近读取时间（不触碰
  /// [SavedCards.customName]）；未命中时新建档案。
  /// [sessionDataJson] 为本次读取的原始记录快照（CardSessionSnapshot v3）；
  /// 作为**读取批次**写入 [CardReadBatches]。同卡稳定捕获内容的重读会
  /// 替换旧批次，不同记录、余额、应用或解析上下文仍会累积；[parseVersion]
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
  }) async {
    final at = (readAt ?? DateTime.now()).millisecondsSinceEpoch;
    final hasIdentityObservation =
        identity.officialName != null ||
        identity.issuerName != null ||
        identity.cityName != null;
    final payload = _capturePayload(
      sessionDataJson,
      readContext: readContext,
      cardNumber: cardNumber,
      balanceFen: balanceFen,
      currencyCode: currencyCode,
      transactionCount: transactionCount,
      parseVersion: parseVersion,
      identity: identity,
    );

    await db.transaction(() async {
      final existing =
          await (db.select(db.savedCards)
                ..where((t) => t.cardFingerprint.equals(fingerprint)))
              .getSingleOrNull() ??
          await _attachFirstReadToTuReaderCard(fingerprint, payload);

      final String cardId;
      if (existing == null) {
        cardId = const Uuid().v4();
        await db
            .into(db.savedCards)
            .insert(
              SavedCardsCompanion.insert(
                id: cardId,
                cardFingerprint: fingerprint,
                cardType: identity.cardType,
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
        // Preserve the scalar BEFORE replacement, even when unrelated
        // batches already exist or the legacy payload cannot be decoded.
        await db.backfillLegacySnapshots(cardId: cardId);
        // Retained summary fields are ordered by their own observation times.
        // A newer partial capture does not erase the last known observation;
        // a delayed intermediate capture may improve it without replacing the
        // newest capture envelope or lastReadAt.
        final previousBatches = await (db.select(
          db.cardReadBatches,
        )..where((t) => t.cardId.equals(cardId))).get();
        final retainedTimes = await db
            .customSelect(
              'SELECT field_name, observed_at FROM archive_field_observation_times WHERE card_id=?',
              variables: [Variable<String>(cardId)],
            )
            .get();
        final observedAt = archiveObservationTimes(
          existing,
          previousBatches,
          retainedTimes: {
            for (final row in retainedTimes)
              row.read<String>('field_name'): row.read<int>('observed_at'),
          },
        );
        await _rememberObservationTimes(cardId, observedAt);
        bool newer(String field) =>
            at >= (observedAt[field] ?? -8640000000000000);
        Value<T> field<T>(String key, T? value) =>
            value != null && newer(key) ? Value(value) : const Value.absent();
        final latest =
            existing.lastReadAt == null || at >= existing.lastReadAt!;
        final updateBalance = balanceFen != null && newer('balanceFen');
        await (db.update(
          db.savedCards,
        )..where((t) => t.id.equals(existing.id))).write(
          SavedCardsCompanion(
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
            identificationConfidence:
                hasIdentityObservation && newer('identity')
                ? _observed(identity.confidence)
                : const Value.absent(),
            cardNumber: field('cardNumber', cardNumber),
            balanceFen: updateBalance
                ? Value(balanceFen)
                : const Value.absent(),
            currencyCode: updateBalance
                ? Value(currencyCode)
                : const Value.absent(),
            transactionCount: field('transactionCount', transactionCount),
            sessionDataJson: latest ? Value(payload) : const Value.absent(),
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
      // 读取批次按稳定捕获内容去重。重复读取会替换旧的等价批次，
      // 但不同记录、余额、应用或解析上下文仍保留为独立批次。
      {
        final duplicates = await _equivalentBatches(cardId, payload);
        final parser =
            parseVersion ??
            CardSessionSnapshot.decodeResult(payload).snapshot?.parseVersion ??
            1;
        if (duplicates.isEmpty) {
          await _insertBatch(
            id: const Uuid().v4(),
            cardId: cardId,
            fingerprint: fingerprint,
            readAt: at,
            parseVersion: parser,
            payload: payload,
          );
        } else if (at > duplicates.first.readAt &&
            (existing?.lastReadAt == null || at >= existing!.lastReadAt!)) {
          // Keep the newest existing ID and its original capture time so
          // retained balance sources and JSON batch extensions continue to
          // point at the replaced capture. SavedCards.lastReadAt carries the
          // newer observation time; the immutable batch chronology does not
          // get relabelled by a replay.
          for (final duplicate in duplicates) {
            await (db.delete(
              db.cardReadBatches,
            )..where((t) => t.id.equals(duplicate.id))).go();
          }
          await _insertBatch(
            id: duplicates.first.id,
            cardId: cardId,
            fingerprint: fingerprint,
            readAt: duplicates.first.readAt,
            parseVersion: parser,
            payload: payload,
          );
        }
      }
      await ArchiveDocumentStore(db).refresh(cardId);
    });
  }

  Future<SavedCard?> _attachFirstReadToTuReaderCard(
    String fingerprint,
    String payload,
  ) async {
    if (!fingerprint.startsWith('tunion:') &&
        !fingerprint.startsWith('city_union:') &&
        !fingerprint.startsWith('lingnan_tong:')) {
      return null;
    }
    final capture = CardSessionSnapshot.decodeResult(payload).snapshot;
    final fingerprints = {
      fingerprint,
      ...tuReaderCuCaptureFingerprints(
        ApplicationEvidence.parseList(
          capture?.extensions['applicationEvidence'],
        ),
      ),
    };
    final payloads = await db
        .customSelect(
          "SELECT d.payload_json FROM archive_documents d "
          "JOIN saved_cards c ON c.id = d.card_id "
          "WHERE c.card_type = ? AND c.card_fingerprint LIKE 'tu-reader-%' "
          "AND c.last_read_at IS NULL AND d.payload_json LIKE '%\"tuReaderDatabase\"%'",
          variables: [Variable<String>(CardTypes.importedTuReader)],
        )
        .get();
    CardArchiveDocument? matched;
    for (final row in payloads) {
      final CardArchiveDocument document;
      try {
        document = CardArchiveDocument.decode(row.read<String>('payload_json'));
      } on FormatException {
        continue;
      }
      if (document.batches.isNotEmpty ||
          document.card.sessionDataJson != null ||
          !tuReaderCardFingerprints(document.cardExtensions)
              .any(fingerprints.contains)) {
        continue;
      }
      if (matched != null) return null;
      matched = document;
    }
    if (matched == null) return null;
    final card = matched.card;
    await (db.update(db.savedCards)..where((row) => row.id.equals(card.id)))
        .write(SavedCardsCompanion(cardFingerprint: Value(fingerprint)));
    return card.copyWith(cardFingerprint: fingerprint);
  }

  Future<List<CardReadBatch>> _equivalentBatches(
    String cardId,
    String payload,
  ) async {
    final incoming = CardSessionSnapshot.contentIdentity(payload);
    final batches =
        await (db.select(db.cardReadBatches)
              ..where((t) => t.cardId.equals(cardId))
              ..orderBy([
                (t) => OrderingTerm.desc(t.readAt),
                (t) => OrderingTerm.desc(t.id),
              ]))
            .get();
    return [
      for (final batch in batches)
        if (batch.payloadJson == payload ||
            incoming != null &&
                CardSessionSnapshot.contentIdentity(batch.payloadJson) ==
                    incoming)
          batch,
    ];
  }

  Future<void> _insertBatch({
    required String id,
    required String cardId,
    required String fingerprint,
    required int readAt,
    required int parseVersion,
    required String payload,
  }) => db
      .into(db.cardReadBatches)
      .insert(
        CardReadBatchesCompanion.insert(
          id: id,
          cardId: cardId,
          cardFingerprint: fingerprint,
          readAt: readAt,
          parseVersion: Value(parseVersion),
          payloadJson: payload,
        ),
      );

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
      await (db.update(db.savedCards)..where((t) => t.id.equals(id))).write(
        SavedCardsCompanion(
          customName: Value(name == null || name.isEmpty ? null : name),
          updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );
      await ArchiveDocumentStore(db).refresh(id);
    });
  }

  /// Save user-entered Suica card-back metadata without changing captured NFC
  /// fields, read timestamps or immutable batch payloads. The relational update
  /// only invalidates existing history/list streams; JSON owns this metadata.
  Future<void> setSuicaManualNumber(String cardId, String? value) async {
    final normalized = normalizeSuicaManualNumber(value);
    await db.transaction(() async {
      final card = await (db.select(
        db.savedCards,
      )..where((t) => t.id.equals(cardId))).getSingleOrNull();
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
      final now = DateTime.now().millisecondsSinceEpoch;
      final at = now > card.updatedAt ? now : card.updatedAt + 1;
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
    return await (db.delete(
          db.savedCards,
        )..where((t) => t.id.equals(id))).go() >
        0;
  }

  /// Keeps an in-memory undo token; archive bytes, including any unreadable or
  /// future-version document, are never decoded/re-encoded by deletion.
  Future<ArchiveCardDeletion?> deleteCardWithUndo(String id) => db.transaction(
    () async {
      final card = await (db.select(
        db.savedCards,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (card == null) return null;
      final batches = await (db.select(
        db.cardReadBatches,
      )..where((t) => t.cardId.equals(id))).get();
      final times = await db
          .customSelect(
            'SELECT field_name, observed_at FROM archive_field_observation_times WHERE card_id=?',
            variables: [Variable<String>(id)],
          )
          .get();
      final document = await db
          .customSelect(
            'SELECT payload_json, dirty FROM archive_documents WHERE card_id=?',
            variables: [Variable<String>(id)],
          )
          .getSingleOrNull();
      if (!await _deleteCardRows(id)) return null;
      return ArchiveCardDeletion._(card, batches, times, document);
    },
  );

  /// Do not overwrite an archive recreated by a read/import during the undo window.
  Future<bool> undoCardDeletion(ArchiveCardDeletion deletion) =>
      db.transaction(() async {
        final card = deletion._card;
        final existing =
            await (db.select(db.savedCards)..where(
                  (t) =>
                      t.id.equals(card.id) |
                      t.cardFingerprint.equals(card.cardFingerprint),
                ))
                .get();
        if (existing.isNotEmpty) return false;
        await db.into(db.savedCards).insert(card);
        await db.batch(
          (batch) => batch.insertAll(db.cardReadBatches, deletion._batches),
        );
        for (final row in deletion._times) {
          await db.customStatement(
            'INSERT INTO archive_field_observation_times(card_id,field_name,observed_at) VALUES(?,?,?)',
            [
              card.id,
              row.read<String>('field_name'),
              row.read<int>('observed_at'),
            ],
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

  /// 卡片档案列表（最近读取优先，其次最近更新）。
  Stream<List<SavedCard>> watchCards() {
    return (db.select(db.savedCards)..orderBy([
          (t) => OrderingTerm(
            expression: t.lastReadAt,
            mode: OrderingMode.desc,
            nulls: NullsOrder.last,
          ),
          (t) => OrderingTerm.desc(t.updatedAt),
          (t) => OrderingTerm.asc(t.id),
        ]))
        .watch();
  }

  /// 一次性获取全部卡片档案（排序同 [watchCards]），供导出使用。
  Future<List<SavedCard>> getAllCards() {
    return (db.select(db.savedCards)..orderBy([
          (t) => OrderingTerm(
            expression: t.lastReadAt,
            mode: OrderingMode.desc,
            nulls: NullsOrder.last,
          ),
          (t) => OrderingTerm.desc(t.updatedAt),
          (t) => OrderingTerm.asc(t.id),
        ]))
        .get();
  }

  /// 单张档案数据流（卡片详情页监听改名 / 重复读取更新）；不存在时为空。
  Stream<SavedCard?> watchCard(String id) {
    return (db.select(
      db.savedCards,
    )..where((t) => t.id.equals(id))).watchSingleOrNull();
  }

  /// 单张档案的读取批次流（新批次优先）：详情页历史累积与按批重解析入口。
  Stream<List<CardReadBatch>> watchBatches(String cardId) {
    return (db.select(db.cardReadBatches)
          ..where((t) => t.cardId.equals(cardId))
          ..orderBy([
            (t) => OrderingTerm.desc(t.readAt),
            (t) => OrderingTerm.desc(t.id),
          ]))
        .watch();
  }

  /// A single joined query gives history a consistent card + batches view and
  /// propagates database errors. Null card is a loaded deletion, not loading.
  JoinedSelectStatement<HasResultSet, dynamic> _historyQuery(String cardId) =>
      (db.select(db.savedCards)..where((t) => t.id.equals(cardId))).join([
        leftOuterJoin(
          db.cardReadBatches,
          db.cardReadBatches.cardId.equalsExp(db.savedCards.id),
        ),
      ])..orderBy([
        OrderingTerm.desc(db.cardReadBatches.readAt),
        OrderingTerm.desc(db.cardReadBatches.id),
      ]);

  Stream<ArchiveRows> watchArchiveRows(String cardId) =>
      _historyQuery(cardId).watch().asyncMap((_) => getArchiveRows(cardId));

  JoinedSelectStatement<HasResultSet, dynamic> _allHistoryQuery() =>
      db.select(db.savedCards).join([
        leftOuterJoin(
          db.cardReadBatches,
          db.cardReadBatches.cardId.equalsExp(db.savedCards.id),
        ),
      ])..orderBy([
        OrderingTerm(
          expression: db.savedCards.lastReadAt,
          mode: OrderingMode.desc,
          nulls: NullsOrder.last,
        ),
        OrderingTerm.desc(db.savedCards.updatedAt),
        OrderingTerm.asc(db.savedCards.id),
        OrderingTerm.desc(db.cardReadBatches.readAt),
        OrderingTerm.desc(db.cardReadBatches.id),
      ]);

  /// A single subscription tracks both indexes. Re-read the joined rows and
  /// JSON-only fields in one transaction so imports and batch-only writes cannot
  /// mix observations. Bulk reads avoid a separate history query per list tile.
  Stream<List<ArchiveRows>> watchAllArchiveRows() =>
      _allHistoryQuery().watch().asyncMap(
        (_) => db.transaction(() async {
          final joined = await _allHistoryQuery().get();
          final cards = <String, SavedCard>{};
          final batches = <String, List<CardReadBatch>>{};
          for (final row in joined) {
            final card = row.readTable(db.savedCards);
            cards.putIfAbsent(card.id, () => card);
            final batch = row.readTableOrNull(db.cardReadBatches);
            if (batch != null) {
              batches.putIfAbsent(card.id, () => []).add(batch);
            }
          }
          final documents = await db.customSelect('''
            SELECT d.card_id,d.payload_json,d.dirty FROM archive_documents d
            INNER JOIN saved_cards s ON s.id=d.card_id
          ''').get();
          final stored = <String, QueryRow>{
            for (final row in documents) row.read<String>('card_id'): row,
          };
          return List<ArchiveRows>.unmodifiable([
            for (final card in cards.values)
              _archiveRowsForList(
                card,
                List<CardReadBatch>.unmodifiable(batches[card.id] ?? const []),
                stored[card.id],
              ),
          ]);
        }),
      );

  ArchiveRows _archiveRowsForList(
    SavedCard indexedCard,
    List<CardReadBatch> indexedBatches,
    QueryRow? stored,
  ) {
    if (stored == null) {
      return ArchiveRows(card: indexedCard, batches: indexedBatches);
    }
    try {
      final document = CardArchiveDocument.decode(
        stored.read<String>('payload_json'),
      );
      if (document.card.id != indexedCard.id ||
          document.card.cardFingerprint != indexedCard.cardFingerprint) {
        throw const FormatException('卡片 JSON 档案与索引身份不一致');
      }
      // Mirror ArchiveDocumentStore.read: a clean complete document is
      // authoritative. A dirty document preserves JSON-only fields while its
      // current card/batch indexes supply the same rows refresh would expose.
      final clean = stored.read<int>('dirty') == 0;
      return ArchiveRows(
        card: clean ? document.card : indexedCard,
        batches: clean ? document.batches : indexedBatches,
        importedRecords: document.importedRecords,
        retainedSummaries: document.retainedSummaries,
        cardExtensions: document.cardExtensions,
      );
    } on FormatException catch (issue) {
      // Keep this card reachable (including its delete action) and let other
      // cards load. Never present an incomplete index count as the full count.
      return ArchiveRows(
        card: indexedCard,
        batches: const [],
        documentReadIssue: issue,
      );
    }
  }

  Future<ArchiveRows> getArchiveRows(String cardId) => db.transaction(() async {
    final document = await ArchiveDocumentStore(db).read(cardId);
    return ArchiveRows(
      card: document?.card,
      batches: document?.batches ?? const [],
      importedRecords: document?.importedRecords ?? const [],
      retainedSummaries: document?.retainedSummaries ?? const [],
      cardExtensions: document?.cardExtensions ?? const {},
    );
  });

  Future<void> refreshDocument(String cardId) => db.transaction(() async {
    await ArchiveDocumentStore(db).refresh(cardId);
  });

  Future<List<CardArchiveDocument>> exportDocuments({Set<String>? cardIds}) =>
      db.transaction(() async {
        final documents = <CardArchiveDocument>[];
        for (final card in await getAllCards()) {
          if (cardIds != null && !cardIds.contains(card.id)) continue;
          final document = await ArchiveDocumentStore(db).read(card.id);
          if (document != null) documents.add(document);
        }
        return List.unmodifiable(documents);
      });

  Future<ArchiveImportResult> previewImportDocuments(
    List<CardArchiveDocument> documents,
  ) => db.transaction(() => ArchiveDocumentStore(db).preview(documents));

  Future<ArchiveImportResult> importDocuments(
    List<CardArchiveDocument> documents,
  ) => db.transaction(() => ArchiveDocumentStore(db).import(documents));

  /// Apply only the documents verified in the user's import or rematch preview.
  Future<void> applyImportedRecordPreview(
    List<CardArchiveDocument> documents,
    Map<String, String?> expected,
  ) => db.transaction(() async {
    final store = ArchiveDocumentStore(db);
    for (final document in documents) {
      final id = document.card.id;
      if (!expected.containsKey(id) ||
          (await store.read(id))?.encode() != expected[id]) {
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
    for (final document in documents) {
      final before = expected[document.card.id];
      if (before != null && before != document.encode()) {
        // The card update notifies the stream and marks the JSON index dirty.
        await db.update(db.savedCards).replace(document.card);
        await store.put(document);
      }
    }
  });

  /// Captured parser versions are immutable. Re-parsing must produce a separate
  /// projection with its own version, never relabel a historical batch.
  Future<void> updateBatchParseVersion(String batchId, int parseVersion) =>
      Future.error(
        UnsupportedError(
          'Store a separate projection; captured batch parser versions are immutable',
        ),
      );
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
  final List<Map<String, dynamic>> importedRecords;
  final List<Map<String, dynamic>> retainedSummaries;
  final Map<String, dynamic> cardExtensions;
  final Object? documentReadIssue;
  const ArchiveRows({
    required this.card,
    required this.batches,
    this.importedRecords = const [],
    this.retainedSummaries = const [],
    this.cardExtensions = const {},
    this.documentReadIssue,
  });
}

Value<T> _observed<T>(T? value) =>
    value == null ? const Value.absent() : Value(value);

/// Only new, valid v3 captures receive explicit observation context. Legacy,
/// partial, corrupt and future envelopes are stored byte-for-byte unchanged.
String _capturePayload(
  String? raw, {
  ArchiveContext? readContext,
  String? cardNumber,
  int? balanceFen,
  String? currencyCode,
  int? transactionCount,
  int? parseVersion,
  CardArchiveIdentity? identity,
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
      'cardNumber': cardNumber != null,
      'balanceFen': balanceFen != null,
      'currencyCode': currencyCode != null,
      'transactionCount': transactionCount != null,
    },
  };
  json['observations'] = {
    'officialName': identity?.officialName,
    'issuerName': identity?.issuerName,
    'cityName': identity?.cityName,
    'identity':
        identity == null ||
            (identity.officialName == null &&
                identity.issuerName == null &&
                identity.cityName == null)
        ? null
        : true,
    'cardNumber': cardNumber,
    'balanceFen': balanceFen,
    'currencyCode': currencyCode,
    'transactionCount': transactionCount,
  };
  return jsonEncode(json);
}
