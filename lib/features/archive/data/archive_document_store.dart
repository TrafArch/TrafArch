import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import 'app_database.dart';
import 'src/archive_queries.dart';
import '../application/tu_reader_card_info.dart';
import '../application/tu_reader_location.dart';
import 'archive_identity_index.dart';
import 'archive_observation_times.dart';
import 'tu_reader_backup.dart';
import '../domain/archive_balance.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_session_snapshot.dart';
import '../domain/card_types.dart';
import '../domain/src/sorted_json.dart';
import '../domain/suica_manual_number.dart';

/// The raw text stays private until the decoded card matches its index row.
/// This value can travel to the existing export isolate without a DB handle.
final class ArchiveDocumentInput {
  const ArchiveDocumentInput._(this._id, this._fingerprint, this._json);
  const ArchiveDocumentInput.fromIndex({
    required String id,
    required String fingerprint,
    required String payload,
  }) : this._(id, fingerprint, payload);

  final String _id, _fingerprint, _json;
  int get length => _json.length;

  CardArchiveDocument decode() {
    final doc = CardArchiveDocument.decode(_json);
    if (doc.card.id != _id || doc.card.cardFingerprint != _fingerprint) {
      throw const FormatException('卡片 JSON 档案与索引身份不一致');
    }
    return doc;
  }
}

/// The JSON document is the complete durable archive representation; relational
/// tables remain query indexes and the existing capture-write transaction path.
/// SQL triggers invalidate documents for older callers that write indexes.
class ArchiveDocumentStore {
  const ArchiveDocumentStore(this.db);
  final AppDatabase db;

  // The caller supplies a document as d.payload_json. Only this format owns
  // a batches array. Keep the array binary inside SQLite so a large batch is
  // not re-encoded as text and parsed again just to retrieve its ID.
  static const _batchRows = '''
    jsonb_each(
      CASE WHEN json_valid(d.payload_json) THEN
        CASE WHEN json_extract(d.payload_json,'\$.format')='${CardArchiveDocument.format}'
          AND json_type(d.payload_json,'\$.version') IN ('integer','real')
          AND json_extract(d.payload_json,'\$.version')=${CardArchiveDocument.version}
          AND json_type(d.payload_json,'\$.batches')='array'
        THEN jsonb_extract(d.payload_json,'\$.batches') END
      END
    ) b
  ''';
  // SQLite exposes JSON true as 1 and arrays/objects as text. Match only
  // the JSON types accepted by CardArchiveDocument.fromJson. A scalar batch
  // can be arbitrary text, so never pass its value to the JSON functions.
  static const _batchId = r'''
    CASE WHEN b.type='object' THEN
      CASE WHEN json_type(b.value,'$.id')='text'
        THEN json_extract(b.value,'$.id') END
    END
  ''';

  Future<bool> hasIndexedBatch(String payload) async {
    final row = await db.archiveRow(
      '''
      SELECT 1 FROM card_read_batches WHERE id IN (
        SELECT $_batchId FROM (SELECT ? AS payload_json) d CROSS JOIN $_batchRows
      ) LIMIT 1
      ''',
      [Variable(payload)],
    );
    return row != null;
  }

  Future<void> backfill() async {
    // On a clean reopen both arms only touch small indexes. Keep the legacy
    // scalar-to-batch repair ahead of document creation for missing documents.
    final ids = await db.customSelect('''
      SELECT s.id, 1 AS missing FROM saved_cards s
      WHERE NOT EXISTS (SELECT 1 FROM archive_documents d WHERE d.card_id=s.id)
      UNION ALL
      SELECT d.card_id, 0 FROM archive_documents d WHERE d.dirty=1
        AND EXISTS (SELECT 1 FROM saved_cards s WHERE s.id=d.card_id)
    ''').get();
    if (ids.any((row) => row.read<bool>('missing'))) {
      await db.backfillLegacySnapshots(onlyWithoutDocument: true);
    }
    for (final row in ids) {
      try {
        await refresh(row.read<String>('id'));
      } on FormatException {
        // Leave this document dirty or absent. Reading this card will surface
        // the validation error, without making unrelated cards inaccessible.
        // Storage and migration failures still abort the transaction.
        continue;
      }
    }
  }

  Future<CardArchiveDocument?> read(String cardId) async {
    final stored = await db.archiveRow(
      'SELECT d.payload_json, d.dirty, s.card_fingerprint '
      'FROM archive_documents d JOIN saved_cards s ON s.id=d.card_id '
      'WHERE d.card_id=?',
      [Variable<String>(cardId)],
    );
    if (stored == null || stored.read<int>('dirty') != 0) {
      return refresh(cardId);
    }
    return _decodeOwned(
      stored,
      cardId,
      stored.read<String>('card_fingerprint'),
    );
  }

  CardArchiveDocument _decodeOwned(QueryRow row, String id, String fingerprint) =>
      ArchiveDocumentInput._(id, fingerprint, row.read<String>('payload_json'))
          .decode();

  Future<Map<String, String>> readJsons({Set<String>? cardIds}) async {
    final inputs = await _readInputs(cardIds, checkInSql: true);
    return {for (final input in inputs) input._id: input._json};
  }

  // A selection must not fetch an unrelated history. All-card exports can
  // check identity during their mandatory decode instead of parsing twice.
  Future<List<ArchiveDocumentInput>> readForExport({Set<String>? cardIds}) =>
      _readInputs(cardIds, checkInSql: cardIds != null);

  /// Called inside the caller's transaction. Clean documents are the complete
  /// archive, so exporting them needs neither the scalar snapshot nor a second
  /// query per card. A legacy or dirty row still goes through normal repair.
  Future<List<ArchiveDocumentInput>> _readInputs(
    Set<String>? cardIds, {
    required bool checkInSql,
  }) async {
    if (cardIds != null && cardIds.isEmpty) return const [];
    const checked = r'''
      CASE WHEN d.dirty=0 AND json_valid(d.payload_json) THEN
        CASE WHEN json_extract(d.payload_json,'$.card.id')=s.id
          AND json_extract(d.payload_json,'$.card.cardFingerprint')=s.card_fingerprint
        THEN d.payload_json END
      END
    ''';
    final rows = await db.archiveRows(
      '''
      SELECT s.id, s.card_fingerprint, d.dirty,
        ${checkInSql ? checked : 'CASE WHEN d.dirty=0 THEN d.payload_json END'} AS payload_json
      FROM saved_cards s
      LEFT JOIN archive_documents d ON d.card_id=s.id
      ${cardIds == null ? '' : 'WHERE s.id IN (SELECT value FROM json_each(?))'}
      ORDER BY s.last_read_at DESC, s.updated_at DESC, s.id ASC
      ''',
      [if (cardIds != null) Variable(jsonEncode(cardIds.toList()))],
    );
    final inputs = <ArchiveDocumentInput>[];
    for (final row in rows) {
      final id = row.read<String>('id');
      final payload = row.readNullable<int>('dirty') == 0
          ? row.readNullable<String>('payload_json') ??
                (throw const FormatException('卡片 JSON 档案损坏或与索引身份不一致'))
          : (await refresh(id))?.encode();
      if (payload == null) continue;
      inputs.add(
        ArchiveDocumentInput._(id, row.read<String>('card_fingerprint'), payload),
      );
    }
    return List.unmodifiable(inputs);
  }

  Future<CardArchiveDocument?> refresh(
    String cardId, {
    CardArchiveDocument? verifiedPrevious,
  }) async {
    final card = await db.archiveCardById(cardId).getSingleOrNull();
    if (card == null) {
      await db.customStatement(
        'DELETE FROM archive_documents WHERE card_id=?',
        [cardId],
      );
      return null;
    }
    // During a read the caller already checked the document, before the
    // indexes changed (including a first TU-Reader fingerprint binding).
    var preserved = verifiedPrevious;
    if (preserved == null) {
      final previous = await db.archiveRow(
        'SELECT payload_json FROM archive_documents WHERE card_id=?',
        [Variable<String>(cardId)],
      );
      if (previous != null) {
        preserved = _decodeOwned(previous, cardId, card.cardFingerprint);
      }
    } else if (preserved.card.id != cardId) {
      throw const FormatException('卡片 JSON 档案与索引身份不一致');
    }
    final batches = await db.archiveBatchesFor(cardId, newestFirst: true);
    for (final batch in batches) {
      CardArchiveDocument.checkBatchOwner(card, batch);
    }
    final timeRows = await db.archiveObservationRows(cardId);
    final times = archiveObservationTimes(
      card,
      batches,
      retainedTimes: {
        for (final row in timeRows)
          row.read<String>('field_name'): row.read<int>('observed_at'),
      },
    );
    final document = CardArchiveDocument(
      card: card,
      batches: batches,
      fieldObservationTimes: times,
      importedRecords: preserved?.importedRecords ?? const [],
      retainedSummaries: preserved == null
          ? const []
          : _preserveSummarySources(preserved, batches),
      extensions: preserved?.extensions ?? const {},
      cardExtensions: preserved?.cardExtensions ?? const {},
      batchExtensions: {
        for (final batch in batches)
          batch.id: ?preserved?.batchExtensions[batch.id],
      },
    );
    await put(document);
    return document;
  }

  static const _upsert =
      'INSERT INTO archive_documents(card_id,payload_json,dirty) VALUES(?,?,0) '
      'ON CONFLICT(card_id) DO UPDATE SET payload_json=excluded.payload_json,dirty=0';

  static ({Set<String> imports, Set<String> captures}) _identityKeys(
    CardArchiveDocument document,
  ) => (
    imports: tuReaderCardFingerprints(document.cardExtensions),
    captures: document.cardExtensions.containsKey('tuReaderDatabase')
        ? const <String>{}
        : storedCuFingerprints(document.card.sessionDataJson),
  );

  Future<void> put(CardArchiveDocument document) async {
    final keys = _identityKeys(document);
    if (keys.imports.isEmpty && keys.captures.isEmpty) {
      await db.customStatement(_upsert, [document.card.id, document.encode()]);
    } else {
      await db.batch((batch) => _enqueueDocument(batch, document, keys));
    }
    db.invalidateDeletion(document.card.id);
  }

  String _enqueueDocument(
    Batch batch,
    CardArchiveDocument document,
    ({Set<String> imports, Set<String> captures}) keys,
  ) {
    final id = document.card.id;
    final payload = document.encode();
    batch.customStatement(_upsert, [id, payload]);
    if (keys.imports.isEmpty && keys.captures.isEmpty) return payload;
    // Use evidence already in memory. The document trigger invalidates old keys.
    batch.customStatement(
      'DELETE FROM archive_import_pending WHERE card_id=?',
      [id],
    );
    batch.customStatement(
      'DELETE FROM archive_capture_pending WHERE card_id=?',
      [id],
    );
    ArchiveIdentityIndex.addKeys(batch, 'import', id, keys.imports);
    ArchiveIdentityIndex.addKeys(batch, 'capture', id, keys.captures);
    return payload;
  }

  /// Resolve source IDs independently of the archive ID and fingerprint.
  /// Never deserialize the stored journeys during this ownership check.
  /// Read the source object directly so unrelated archives need no separate
  /// text scans for a literal name and escaped keys.
  Future<Map<String, Set<String>>> tuReaderOwners(
    Set<String> sources, {
    bool firstOnly = false,
  }) async {
    if (sources.isEmpty) return const {};
    final rows = await db.archiveRows(
      r'''
      SELECT s.key AS source, d.card_id FROM archive_documents d
      CROSS JOIN jsonb_each(
        CASE WHEN json_valid(d.payload_json) THEN
          CASE WHEN json_type(d.payload_json,'$.card.tuReaderDatabase')='object'
            THEN jsonb_extract(d.payload_json,'$.card.tuReaderDatabase') END
        END
      ) s
      WHERE s.key IN (SELECT value FROM json_each(?))
      LIMIT ?
      ''',
      [Variable(jsonEncode(sources.toList())), Variable(firstOnly ? 1 : -1)],
    );
    final owners = <String, Set<String>>{};
    for (final row in rows) {
      (owners[row.read<String>('source')] ??= {}).add(
        row.read<String>('card_id'),
      );
    }
    return owners;
  }

  Future<Set<ArchiveSourceOwner>> _sourceConflicts(
    Map<String, Set<String>> additions,
  ) async {
    if (additions.isEmpty) return const {};
    final owners = await tuReaderOwners(additions.keys.toSet());
    // Restoring an intact multi-owner backup to an empty wallet preserves
    // the original structure. Only new links to existing sources need consent.
    return Set.unmodifiable({
      for (final entry in owners.entries) ...[
        for (final id in entry.value)
          (source: entry.key, cardId: id, added: false),
        for (final id in additions[entry.key]!)
          (source: entry.key, cardId: id, added: true),
      ],
    });
  }

  Future<ArchiveImportResult> preview(
    List<CardArchiveDocument> input, {
    Map<String, String> legacyFields = const {},
    void Function(List<CardArchiveDocument>)? onPlanned,
  }) async {
    final plan = await _plan(input, legacyFields);
    onPlanned?.call(plan.documents);
    return plan.result;
  }

  Future<ArchiveImportResult> import(
    List<CardArchiveDocument> input, {
    Set<ArchiveSourceOwner> confirmedSources = const {},
    Map<String, String> legacyFields = const {},
    void Function(Batch, String, String)? enqueueDisplay,
  }) async {
    final plan = await _plan(input, legacyFields);
    final conflicts = plan.result.sourceConflicts;
    if (conflicts.length != confirmedSources.length ||
        !conflicts.containsAll(confirmedSources)) {
      throw StateError('行旅录记录已关联其他卡片或关联已变化，请重新预览后确认');
    }
    await _writeImportBatches(plan.documents, (writes, document) {
      // This is the complete merged summary, so null means unknown rather than
      // an absent update. Keep the SQL index identical to the canonical JSON.
      final card = document.card.toCompanion(false);
      writes.insert(db.savedCards, card, onConflict: DoUpdate((_) => card));
      writes.insertAll(
        db.cardReadBatches,
        document.batches,
        onConflict: DoUpdate<$CardReadBatchesTable, CardReadBatch>.withExcluded(
          (_, next) =>
              CardReadBatchesCompanion.custom(payloadJson: next.payloadJson),
          where: (old, next) =>
              old.payloadJson.equalsExp(next.payloadJson).not(),
        ),
      );
      writes.customStatement(
        'DELETE FROM archive_field_observation_times WHERE card_id=?',
        [document.card.id],
      );
      for (final entry in document.fieldObservationTimes.entries) {
        writes.customStatement(
          'INSERT INTO archive_field_observation_times(card_id,field_name,observed_at) VALUES(?,?,?)',
          [document.card.id, entry.key, entry.value],
        );
      }
    }, enqueueDisplay: enqueueDisplay);
    return plan.result;
  }

  Future<void> replaceImportedRecords(List<CardArchiveDocument> documents) =>
      _writeImportBatches(documents, (writes, document) {
        writes.replace(db.savedCards, document.card);
      });

  // The repository owns the transaction across every chunk. Bound the queued
  // SQL parameters while avoiding an isolate round trip per row or field.
  Future<void> _writeImportBatches(
    List<CardArchiveDocument> documents,
    void Function(Batch, CardArchiveDocument) enqueueIndexes, {
    void Function(Batch, String, String)? enqueueDisplay,
  }) async {
    const batchSize = 64;
    for (var start = 0; start < documents.length; start += batchSize) {
      final end = math.min(start + batchSize, documents.length);
      await db.batch((writes) {
        for (final document in documents.getRange(start, end)) {
          enqueueIndexes(writes, document);
          final payload = _enqueueDocument(
            writes,
            document,
            _identityKeys(document),
          );
          enqueueDisplay?.call(writes, document.card.id, payload);
        }
      });
    }
    for (final document in documents) {
      db.invalidateDeletion(document.card.id);
    }
  }

  Future<_ImportPlan> _plan(
    List<CardArchiveDocument> input,
    Map<String, String> legacyFields,
  ) async {
    final checked = CardArchiveBundle.fromJson(
      CardArchiveBundle(
        cards: input,
        exportedAt: DateTime.now().toUtc(),
      ).toJson(),
    ).cards;
    if (checked.isEmpty) return _ImportPlan([], const ArchiveImportResult());
    // Resolve both kinds of identity on the indexes before fetching snapshots.
    // json_each keeps this within SQLite's bind-variable limit on large files.
    final fingerprints = {
      for (final doc in checked) doc.card.cardFingerprint,
      ...legacyFields.values,
    };
    final owners = await db.archiveRows(
      'SELECT id, card_fingerprint, card_type, last_read_at, '
      'session_data_json IS NOT NULL AS has_snapshot FROM saved_cards WHERE '
      'card_fingerprint IN (SELECT value FROM json_each(?)) '
      'OR id IN (SELECT value FROM json_each(?))',
      [
        Variable(jsonEncode(fingerprints.toList())),
        Variable(jsonEncode([for (final doc in checked) doc.card.id])),
      ],
    );
    final ownerById = {
      for (final row in owners)
        row.read<String>('id'): row.read<String>('card_fingerprint'),
    };
    final byFingerprint = {
      for (final row in owners) row.read<String>('card_fingerprint'): row,
    };
    final selectedIds = <String>{};
    for (final source in checked) {
      final card = source.card;
      // An incoming ID can name another local card. A fingerprint match
      // settles the target without reading that unrelated document.
      final direct = byFingerprint[card.cardFingerprint];
      if (direct != null) {
        selectedIds.add(direct.read<String>('id'));
        continue;
      }
      final sameId = byFingerprint[ownerById[card.id]];
      final legacy = byFingerprint[legacyFields[card.cardFingerprint]];
      final legacyId = card.cardType == CardTypes.importedJson &&
              legacy?.read<String>('card_type') == CardTypes.importedJson
          ? legacy!.read<String>('id')
          : null;
      if (sameId != null) {
        if (card.id != legacyId && !_mayBeFirstTuReaderCapture(sameId, source)) {
          throw const FormatException('卡片 ID 已被其他卡片使用，未导入任何数据');
        }
        selectedIds.add(card.id);
      } else if (legacyId != null) {
        selectedIds.add(legacyId);
      }
    }
    final existingByFingerprint = <String, CardArchiveDocument>{};
    final matching = await readJsons(cardIds: selectedIds);
    for (final entry in matching.entries) {
      final document = CardArchiveDocument.decode(entry.value);
      if (entry.key != document.card.id ||
          ownerById[entry.key] != document.card.cardFingerprint) {
        throw const FormatException('卡片 JSON 档案与索引身份不一致');
      }
      existingByFingerprint[document.card.cardFingerprint] = document;
    }
    // Imports write back every batch of a merged card. Check the document's
    // full set, including IDs absent from the legacy index or the input file.
    final storedBatches = <String, CardReadBatch>{};
    void rememberBatch(CardReadBatch batch) {
      final previous = storedBatches.putIfAbsent(batch.id, () => batch);
      if (previous != batch) {
        throw const FormatException('批次原文或归属与索引冲突，未导入任何数据');
      }
    }

    for (final document in existingByFingerprint.values) {
      document.batches.forEach(rememberBatch);
    }
    final batchIds = {
      ...storedBatches.keys,
      for (final doc in checked)
        for (final batch in doc.batches) batch.id,
    };
    if (batchIds.isNotEmpty) {
      final selectedOwners = jsonEncode(matching.keys.toList());
      final rows = await db.archiveRows(
        '''
        SELECT b.id, b.card_id, b.card_fingerprint, b.read_at, b.parse_version,
          CASE WHEN b.card_id IN (SELECT value FROM json_each(?))
            AND b.card_fingerprint=s.card_fingerprint THEN b.payload_json END AS payload_json
        FROM card_read_batches b LEFT JOIN saved_cards s ON s.id=b.card_id
        WHERE b.id IN (SELECT value FROM json_each(?))
        ''',
        [Variable(selectedOwners), Variable(jsonEncode(batchIds.toList()))],
      );
      for (final row in rows) {
        // Keep a conflicting ID visible without returning an unrelated
        // card's private history. A filtered-out row could look insertable.
        if (row.data['payload_json'] == null) {
          throw const FormatException('批次 ID 已属于其他卡片，未导入任何数据');
        }
        final batch = db.cardReadBatches.map(row.data);
        rememberBatch(batch);
        batchIds.remove(batch.id);
      }
      // An unindexed ID may still belong to another complete archive. Check
      // all such IDs together, without returning other cards' payloads.
      if (batchIds.isNotEmpty) {
        final conflict = await db.archiveRow(
          '''
          SELECT 1 FROM archive_documents d
          WHERE d.dirty=0 AND d.card_id NOT IN (SELECT value FROM json_each(?))
            AND EXISTS (
              SELECT 1 FROM $_batchRows
              WHERE $_batchId IN (SELECT value FROM json_each(?))
            )
          LIMIT 1
          ''',
          [Variable(selectedOwners), Variable(jsonEncode(batchIds.toList()))],
        );
        if (conflict != null) {
          throw const FormatException('批次 ID 已属于其他卡片，未导入任何数据');
        }
      }
    }
    final planned = <CardArchiveDocument>[];
    final additions = <String, Set<String>>{};
    final targetIds = <String>{};
    var inserted = 0;
    var merged = 0;
    var addedBatches = 0;
    var addedRecords = 0;
    var skippedBatches = 0;
    var skippedRecords = 0;
    for (final source in checked) {
      final fingerprint = source.card.cardFingerprint;
      // Only a field file supplies this alternate identity. It is the exact
      // old hash of the entire selected file, never a name/number match.
      final candidate = existingByFingerprint[legacyFields[fingerprint]];
      final legacy =
          source.card.cardType == CardTypes.importedJson &&
              candidate?.card.cardType == CardTypes.importedJson
          ? candidate
          : null;
      final existing =
          existingByFingerprint[fingerprint] ??
          existingByFingerprint[ownerById[source.card.id]] ??
          legacy;
      final targetId = existing?.card.id ?? source.card.id;
      final changedFingerprint =
          existing != null &&
          existing.card.cardFingerprint != fingerprint &&
          !identical(existing, legacy);
      if (!targetIds.add(targetId) ||
          changedFingerprint &&
              !_isFirstTuReaderCapturePair(existing, source)) {
        throw const FormatException('卡片 ID 已被其他卡片使用，未导入任何数据');
      }
      final mergedSummary = existing == null
          ? null
          : _mergeCard(
              existing,
              source,
              firstTuReaderCapture: changedFingerprint,
            );
      final combinedBatches = <String, CardReadBatch>{
        for (final batch in existing?.batches ?? const <CardReadBatch>[])
          batch.id: batch,
      };
      final batchExtras = <String, Map<String, dynamic>>{
        ...?existing?.batchExtensions,
      };
      for (final sourceBatch in source.batches) {
        final incoming = sourceBatch.copyWith(cardId: targetId);
        final inDocument = combinedBatches.containsKey(incoming.id);
        final stored = storedBatches[incoming.id];
        if (stored != null) {
          final extras = _mergeExtras(
            batchExtras[incoming.id] ?? {},
            source.batchExtensions[incoming.id] ?? {},
            '批次扩展',
          );
          if (stored != incoming) {
            final stable = CardSessionSnapshot.contentIdentity(
              stored.payloadJson,
            );
            if (stored.copyWith(payloadJson: incoming.payloadJson) !=
                    incoming ||
                stable == null ||
                stable !=
                    CardSessionSnapshot.contentIdentity(incoming.payloadJson)) {
              throw FormatException('批次 ${incoming.id} 的内容冲突，未导入任何数据');
            }
            // A later partial read can have an older balance. Keep the
            // verified replay for the selected balance and preserve the
            // displaced envelope, including its original frame metadata.
            final replay = mergedSummary?.replay;
            final newer = replay?.batchId == incoming.id
                ? replay!.payloadJson == incoming.payloadJson
                : (source.card.lastReadAt ?? -8640000000000000) >
                      (existing?.card.lastReadAt ?? -8640000000000000);
            final retained = newer ? stored.payloadJson : incoming.payloadJson;
            combinedBatches[incoming.id] = newer ? incoming : stored;
            // _mergeSummaries already preserves both scalar envelopes.
            if (retained != existing?.card.sessionDataJson &&
                retained != source.card.sessionDataJson) {
              final key =
                  'replayPayload:${sha256.convert(utf8.encode(retained))}';
              if (extras.containsKey(key) && extras[key] != retained) {
                throw FormatException('批次扩展 $key 内容冲突，原始数据未覆盖');
              }
              extras[key] = retained;
            }
          } else if (!inDocument) {
            // The backup explicitly restores a batch only the index retained.
            combinedBatches[incoming.id] = incoming;
          }
          batchExtras[incoming.id] = extras;
        } else {
          combinedBatches[incoming.id] = incoming;
          if (source.batchExtensions[incoming.id] case final extra?) {
            batchExtras[incoming.id] = extra;
          }
        }
        inDocument ? skippedBatches++ : addedBatches++;
      }
      final CardArchiveDocument document;
      if (existing == null) {
        // The bundle already validated and froze every row. A new card has
        // no local matches to compute, but still needs the batch checks above
        // and the TU-Reader ownership checks below.
        inserted++;
        addedRecords += source.importedRecords.length;
        document = source;
      } else {
        merged++;
        final rows = _mergeImportedRecords(
          existing.importedRecords,
          source.importedRecords,
        );
        final added = rows.length - existing.importedRecords.length;
        addedRecords += added;
        skippedRecords += source.importedRecords.length - added;
        final summary = mergedSummary!;
        document = existing.copyWith(
          card: changedFingerprint && source.card.lastReadAt != null
              ? summary.card.copyWith(
                  cardFingerprint: source.card.cardFingerprint,
                )
              : summary.card,
          batches: combinedBatches.values.toList(),
          fieldObservationTimes: summary.times,
          importedRecords: rows,
          retainedSummaries: _mergeSummaries(
            existing,
            source,
            summary.card,
            combinedBatches.values,
          ),
          extensions: _mergeExtras(
            existing.extensions,
            source.extensions,
            '档案扩展',
          ),
          cardExtensions: _mergeExtras(
            existing.cardExtensions,
            source.cardExtensions,
            '卡片扩展',
          ),
          batchExtensions: batchExtras,
        );
      }
      final sources = source.cardExtensions['tuReaderDatabase'];
      if (sources is Map) {
        final prior = existing?.cardExtensions['tuReaderDatabase'];
        for (final key in sources.keys.whereType<String>()) {
          if (prior is Map && prior.containsKey(key)) continue;
          (additions[key] ??= {}).add(targetId);
        }
      }
      planned.add(document);
    }
    return _ImportPlan(
      planned,
      ArchiveImportResult(
        sourceConflicts: await _sourceConflicts(additions),
        insertedCards: inserted,
        mergedCards: merged,
        addedBatches: addedBatches,
        addedRecords: addedRecords,
        skippedBatches: skippedBatches,
        skippedRecords: skippedRecords,
      ),
    );
  }
}

bool _physicalTuReaderFingerprint(String fingerprint) =>
    fingerprint.startsWith('tunion:') ||
    fingerprint.startsWith('city_union:') ||
    fingerprint.startsWith('lingnan_tong:');

bool _pendingTuReaderCard(CardArchiveDocument document) {
  final card = document.card;
  return card.cardType == CardTypes.importedTuReader &&
      card.cardFingerprint == card.id &&
      card.id.startsWith('tu-reader-') &&
      card.lastReadAt == null &&
      card.sessionDataJson == null &&
      document.batches.isEmpty &&
      document.retainedSummaries.isEmpty;
}

// Only the first NFC binding keeps the same archive ID across fingerprints.
// This index check decides what may be loaded. The full evidence check below
// still has to prove the link in either direction before anything is merged.
bool _mayBeFirstTuReaderCapture(QueryRow owner, CardArchiveDocument source) {
  final card = source.card;
  if (!card.id.startsWith('tu-reader-')) return false;
  final fingerprint = owner.read<String>('card_fingerprint');
  if (owner.readNullable<int>('last_read_at') == null) {
    return fingerprint == card.id &&
        owner.read<String>('card_type') == CardTypes.importedTuReader &&
        !owner.read<bool>('has_snapshot') &&
        card.lastReadAt != null &&
        source.batches.isNotEmpty &&
        _physicalTuReaderFingerprint(card.cardFingerprint);
  }
  if (!_physicalTuReaderFingerprint(fingerprint) ||
      !_pendingTuReaderCard(source)) {
    return false;
  }
  final keys = tuReaderCardFingerprints(source.cardExtensions);
  return keys.contains(fingerprint) ||
      keys.any((key) => key.startsWith('city_union_raw_issuer:'));
}

bool _isFirstTuReaderCapturePair(
  CardArchiveDocument local,
  CardArchiveDocument incoming,
) {
  if (local.card.id != incoming.card.id) return false;
  final pending = local.card.lastReadAt == null ? local : incoming;
  final captured = identical(pending, local) ? incoming : local;
  final fingerprint = captured.card.cardFingerprint;
  if (!_pendingTuReaderCard(pending) ||
      captured.card.lastReadAt == null ||
      captured.batches.isEmpty ||
      !_physicalTuReaderFingerprint(fingerprint)) {
    return false;
  }
  final keys = tuReaderCardFingerprints(pending.cardExtensions);
  if (keys.contains(fingerprint)) return true;
  // A multi-application capture may have been attached by its CU file while
  // the primary card fingerprint belongs to a different wallet.
  if (keys.isEmpty) return false;
  return captured.batches.any(
    (batch) => storedCuFingerprints(batch.payloadJson).any(keys.contains),
  );
}

Map<String, dynamic> _summaryBatchLink(CardReadBatch batch) => {
  'version': 1,
  'id': batch.id,
  'readAt': batch.readAt,
  'parseVersion': batch.parseVersion,
};

// Older backups can already contain displaced summaries. Only the original
// document can still prove which batch held their exact payload before a
// replay. Never infer ownership from another backup or replace a future link.
List<Map<String, dynamic>> _preserveSummarySources(
  CardArchiveDocument source,
  Iterable<CardReadBatch> current,
) {
  final summaries = source.retainedSummaries;
  if (summaries.every((s) => s.containsKey('sourceBatch'))) return summaries;
  late final byId = {for (final batch in current) batch.id: batch};
  final unique = <String, CardReadBatch?>{};
  for (final batch in source.batches) {
    unique.update(batch.payloadJson, (_) => null, ifAbsent: () => batch);
  }
  return summaries.map((summary) {
    if (summary.containsKey('sourceBatch')) return summary;
    if (summary['card'] case {
      'lastReadAt': final int at,
      'sessionDataJson': final String raw,
    }) {
      final batch = unique[raw];
      if (batch == null || batch.readAt > at) return summary;
      final updated = byId[batch.id];
      if (updated != null &&
          updated.payloadJson != raw &&
          updated.readAt == batch.readAt &&
          updated.parseVersion == batch.parseVersion) {
        return {...summary, 'sourceBatch': _summaryBatchLink(batch)};
      }
    }
    return summary;
  }).toList();
}

List<Map<String, dynamic>> _mergeSummaries(
  CardArchiveDocument previous,
  CardArchiveDocument incoming,
  SavedCard merged,
  Iterable<CardReadBatch> batches,
) {
  final summaries = <String, Map<String, dynamic>>{};
  final linked = <String>{};
  void retain(Map<String, dynamic> summary) {
    final key = _canonical(summary);
    // An older writer can return the very same summary without the link.
    // Only subsume an exact copy, including all unknown metadata. Distinct
    // batch links remain distinct even if their summary fields coincide.
    if (CardArchiveDocument.summarySourceBatch(summary) != null) {
      final bare = _canonical(Map.of(summary)..remove('sourceBatch'));
      linked.add(bare);
      summaries.remove(bare);
    }
    if (!linked.contains(key)) summaries.putIfAbsent(key, () => summary);
  }

  _preserveSummarySources(previous, batches).forEach(retain);
  _preserveSummarySources(incoming, batches).forEach(retain);
  for (final source in [previous, incoming]) {
    if (source.card.sessionDataJson != null &&
        source.card.sessionDataJson != merged.sessionDataJson) {
      // A later replay can replace the batch envelope. Record its identity
      // while this source still proves ownership by the exact captured text.
      final batch = source.batches
          .where((b) => b.payloadJson == source.card.sessionDataJson)
          .singleOrNull;
      retain({
        'format': 'trafarch.card-summary',
        'version': 1,
        if (batch != null && source.card.lastReadAt != null)
          'sourceBatch': _summaryBatchLink(batch),
        'card': {...source.cardExtensions, ...source.card.toJson()},
        'fieldObservationTimes': source.fieldObservationTimes,
      });
    }
  }
  return summaries.values.toList();
}

List<TuReaderFields> _mergeImportedRecords(
  List<TuReaderFields> stored,
  List<TuReaderFields> imported,
) {
  if (stored.isEmpty) return imported;
  if (imported.isEmpty) return stored;
  final rows = List.of(stored);
  final available = <String, List<int>>{};
  for (final (index, row) in rows.indexed) {
    final key = _canonical(tuReaderRecordEvidence(row));
    (available[key] ??= []).add(index);
  }
  final exact = List<int?>.filled(imported.length, null);
  for (final (i, row) in imported.indexed) {
    final matches = available[_canonical(tuReaderRecordEvidence(row))];
    if (matches != null && matches.isNotEmpty) {
      exact[i] = matches.removeLast();
    }
  }
  final covered = _pairTuReaderObservations(
    rows,
    available.values.expand((indexes) => indexes),
    imported,
    exact,
  );
  for (final (i, row) in imported.indexed) {
    final pair = covered[i];
    final index = exact[i] ?? pair?.$1;
    if (index == null) {
      rows.add(row);
      continue;
    }
    if (rows[index]['tu_reader_status'] == 'unavailable' &&
        row['tu_reader_status'] != 'unavailable') {
      rows[index] = row;
    }
    if (pair != null) {
      rows[index] = {...rows[index], 'tu_reader_originals': pair.$2};
    }
  }
  return rows;
}

// Re-importing a database can add observations to an existing payment. A
// backup with fewer observations is still that payment only if all its raw
// witnesses are present, and both rows have a single possible counterpart.
Map<int, (int, String)> _pairTuReaderObservations(
  List<TuReaderFields> stored,
  Iterable<int> remaining,
  List<TuReaderFields> incoming,
  List<int?> exact,
) {
  if (remaining.isEmpty || !exact.contains(null)) return const {};
  final observations = <int, Set<String>>{};
  final owners = <String, int?>{};
  for (final index in remaining) {
    final sources = _backupObservations(stored[index]);
    if (sources == null) continue;
    observations[index] = sources;
    for (final raw in sources) {
      owners[raw] = owners.containsKey(raw) ? null : index;
    }
  }
  if (owners.isEmpty) return const {};

  String otherFields(TuReaderFields row) => _canonical(
    Map.of(tuReaderRecordEvidence(row))..remove('tu_reader_originals'),
  );
  final matches = <int, (int, String)>{};
  final claimed = <int, int>{};
  for (final (i, row) in incoming.indexed) {
    if (exact[i] != null) continue;
    final sources = _backupObservations(row);
    if (sources == null) continue;
    final index = sources
        .where(owners.containsKey)
        .map((raw) => owners[raw])
        .toSet()
        .singleOrNull;
    if (index == null) continue;
    final previous = observations[index]!;
    if (!previous.containsAll(sources) && !sources.containsAll(previous)) {
      continue;
    }
    if (otherFields(stored[index]) != otherFields(row)) continue;
    if (claimed[index] case final earlier?) {
      matches.remove(earlier);
      continue;
    }
    claimed[index] = i;
    final richer = sources.length > previous.length ? row : stored[index];
    matches[i] = (index, richer['tu_reader_originals'] as String);
  }
  return matches;
}

Set<String>? _backupObservations(TuReaderFields row) {
  if (row['source'] != tuReaderLabel) return null;
  final sources = tuReaderOriginals(row);
  // tuReaderOriginals tolerates malformed entries for display. Never merge
  // when this would leave an invalid or repeated observation unaccounted for.
  if (sources.isEmpty || jsonEncode(sources) != row['tu_reader_originals']) {
    return null;
  }
  final raw = <String>{};
  final identities = <Object>{};
  final numbers = <String>{};
  final dated = <(int, int)>{};
  final undated = <(int, int)>{};
  for (final source in sources) {
    final data = source['data'] as Map;
    final key = tuReaderWalletKey(source);
    if (key == null) return null;
    final (aid, sfi, hex) = key;
    if (tuReaderText(source['cardId']) == null ||
        data['row_id'] is! int ||
        data['app_id'] is! int ||
        sfi != tuReaderSfi(data['sfi']) ||
        hex != tuReaderHex(data['hex']) ||
        !raw.add(jsonEncode(source))) {
      return null;
    }
    final rows = data['resolved_date'] == null ? undated : dated;
    rows.add((data['app_id'] as int, data['row_id'] as int));
    identities.add((source['cardId'], aid, sfi, hex, tuReaderSourceDay(source)));
    if (tuReaderText(source['applicationNumber']) case final number?) {
      numbers.add(number);
    }
    if (identities.length > 1 || numbers.length > 1) return null;
  }
  // A payment may already have moved to another row in an earlier backup.
  // Only the same application row can witness a missing date being filled.
  if (dated.isNotEmpty && undated.isNotEmpty && !undated.any(dated.contains)) {
    return null;
  }
  return raw;
}

class _ImportPlan {
  const _ImportPlan(this.documents, this.result);
  final List<CardArchiveDocument> documents;
  final ArchiveImportResult result;
}

class _SummaryMerge {
  const _SummaryMerge(this.card, this.times, this.replay);
  final SavedCard card;
  final Map<String, int> times;
  final ArchiveBalanceSource? replay;
}

_SummaryMerge _mergeCard(
  CardArchiveDocument previous,
  CardArchiveDocument incoming, {
  required bool firstTuReaderCapture,
}) {
  final existing = previous.card;
  final source = incoming.card;
  final fields = Map<String, dynamic>.of(existing.toJson());
  final values = source.toJson();
  final previousTimes = archiveObservationTimes(
    existing,
    previous.batches,
    retainedTimes: previous.fieldObservationTimes,
  );
  final incomingTimes = archiveObservationTimes(
    source,
    incoming.batches,
    retainedTimes: incoming.fieldObservationTimes,
  );
  final times = Map<String, int>.of(previousTimes);
  // Known clocks belong to the scalar value actually selected below. A
  // timestamp for a missing value must not age an unrelated retained value.
  const scalarFields = {
    'officialName',
    'issuerName',
    'cityName',
    'cardNumber',
    'transactionCount',
  };
  const selectedClocks = {
    ...scalarFields,
    'balanceFen',
    'currencyCode',
    'identity',
  };
  for (final entry in incomingTimes.entries) {
    if (!selectedClocks.contains(entry.key) &&
        entry.value > (times[entry.key] ?? -8640000000000000)) {
      times[entry.key] = entry.value;
    }
  }
  void remember(String name) {
    if (incomingTimes[name] case final at?) {
      times[name] = at;
    } else {
      times.remove(name);
    }
  }

  bool preferIncoming(String name) {
    // An unbound TU-Reader card's edit time can follow the first NFC read.
    // Its imported name and origin are only fallbacks for that verified pair.
    if (firstTuReaderCapture &&
        (name == 'officialName' || name == 'identity')) {
      return source.lastReadAt != null;
    }
    return (incomingTimes[name] ?? -8640000000000000) >
        (previousTimes[name] ?? -8640000000000000);
  }

  for (final name in scalarFields) {
    if (values[name] != null && (fields[name] == null || preferIncoming(name))) {
      fields[name] = values[name];
      remember(name);
    }
  }
  final takeBalance =
      source.balanceFen != null &&
      (existing.balanceFen == null || preferIncoming('balanceFen'));
  if (takeBalance) {
    fields['balanceFen'] = source.balanceFen;
    fields['currencyCode'] = source.currencyCode;
    remember('balanceFen');
    if (source.currencyCode == null) {
      times.remove('currencyCode');
    } else {
      times['currencyCode'] =
          incomingTimes['currencyCode'] ?? incomingTimes['balanceFen']!;
    }
  }
  if (source.identificationSource != 'unknown' &&
      (existing.identificationSource == 'unknown' ||
          preferIncoming('identity'))) {
    fields['identificationSource'] = source.identificationSource;
    fields['identificationConfidence'] = source.identificationConfidence;
    remember('identity');
  }
  if (existing.customName == null || existing.customName!.trim().isEmpty) {
    fields['customName'] = source.customName;
  }
  fields['cardNumberMasked'] ??= source.cardNumberMasked;
  fields['cardImagePath'] ??= source.cardImagePath;
  if (source.lastReadAt != null &&
      (existing.lastReadAt == null ||
          source.lastReadAt! > existing.lastReadAt!)) {
    fields['lastReadAt'] = source.lastReadAt;
    fields['sessionDataJson'] = source.sessionDataJson;
    fields['cardType'] = source.cardType;
  }
  fields['createdAt'] = math.min(source.createdAt, existing.createdAt);
  fields['updatedAt'] = math.max(source.updatedAt, existing.updatedAt);
  final merged = SavedCard.fromJson(fields);
  final replay = _balanceReplay(
    takeBalance ? incoming : previous,
    times['balanceFen'],
    merged,
  );
  final payload = merged.sessionDataJson;
  if (replay == null || payload == null) {
    return _SummaryMerge(merged, times, null);
  }
  return _SummaryMerge(
    merged.copyWith(
      sessionDataJson: Value(withRetainedBalanceSource(payload, replay)),
    ),
    times,
    replay,
  );
}

// A first observation shares its batch timestamp. A replay may have a later
// field clock. Both require one exact batch, never just an equal sum.
ArchiveBalanceSource? _balanceReplay(
  CardArchiveDocument owner,
  int? observedAt,
  SavedCard merged,
) {
  final at = owner.card.lastReadAt;
  final lastRead = merged.lastReadAt;
  if (observedAt == null ||
      at == null ||
      observedAt > at ||
      lastRead == null ||
      observedAt > lastRead ||
      merged.balanceFen == null) {
    return null;
  }
  final latest = owner.card.sessionDataJson;
  if (latest == null) return null;
  // On a tie the local capture stays current. If it was partial, it still
  // needs the other backup's verified source and currency scale.
  if (observedAt == lastRead && latest == merged.sessionDataJson) return null;
  final snapshot = CardSessionSnapshot.decode(latest);
  final source = snapshotObservesBalance(snapshot)
      ? ArchiveBalanceSource(payloadJson: latest, observedAt: at)
      : ArchiveBalanceSource.fromJson(
          snapshot?.extensions['retainedBalanceSource'],
        );
  if (source == null ||
      source.observedAt != observedAt ||
      !snapshotBalanceMatches(merged, source.snapshot)) {
    return null;
  }
  final matches = owner.batches.where(
    (batch) =>
        (source.batchId == null || source.batchId == batch.id) &&
        source.payloadJson == batch.payloadJson,
  );
  if (matches.length != 1 || matches.single.readAt > observedAt) return null;
  return ArchiveBalanceSource(
    payloadJson: source.payloadJson,
    observedAt: observedAt,
    batchId: matches.single.id,
  );
}

// Compare only known read clocks loosely. Nested extensions, raw records,
// application IDs, numbers, response bytes and balances remain exact.
String? _tuReaderSnapshotFacts(String source, Object? snapshot) {
  if (snapshot is! TuReaderFields) return null;
  final card = snapshot['card'];
  final apps = snapshot['apps'];
  if (card is! TuReaderFields ||
      tuReaderText(card['card_id']) != source ||
      apps is! List ||
      snapshot['raw'] is! List) {
    return null;
  }
  final appIds = <int>{};
  final applications = <TuReaderFields>[];
  for (final app in apps) {
    if (app is! TuReaderFields ||
        app['card_id'] != card['card_id'] ||
        app['app_id'] is! int ||
        !appIds.add(app['app_id'] as int) ||
        tuReaderHex(app['selected_aid']) == null) {
      return null;
    }
    applications.add({
      ...app,
      if (app['read_at'] case int at when at >= 0) 'read_at': 0,
    });
  }
  return _canonical({
    ...snapshot,
    'card': {
      ...card,
      if (card['last_read_at'] case int at when at >= 0) 'last_read_at': 0,
    },
    'apps': applications,
  });
}

// A supplement appends snapshots in import order. Retain one whole history,
// never splice branches or use the read clock to choose between conflicts.
TuReaderFields? _longerTuReaderHistory(
  TuReaderFields previous,
  TuReaderFields incoming,
) {
  final local = previous['tuReaderDatabase'];
  final backup = incoming['tuReaderDatabase'];
  if (local is! TuReaderFields ||
      backup is! TuReaderFields ||
      local.length != backup.length ||
      previous.containsKey('tuReaderCardInfo') !=
          incoming.containsKey('tuReaderCardInfo') ||
      _canonical(previous['tuReaderCardInfo']) !=
          _canonical(incoming['tuReaderCardInfo'])) {
    return null;
  }
  bool? keepLocal;
  for (final source in local.keys) {
    final a = local[source];
    final b = backup[source];
    if (a is! List || b is! List || a.isEmpty || b.isEmpty) return null;
    final localIsLonger = a.length > b.length;
    final longer = localIsLonger ? a : b;
    final shorter = localIsLonger ? b : a;
    for (var i = 0; i < shorter.length; i++) {
      if (_canonical(shorter[i]) != _canonical(longer[i])) return null;
    }
    if (a.length == b.length) continue;
    if (keepLocal != null && keepLocal != localIsLonger) return null;
    keepLocal = localIsLonger;
    final facts = _tuReaderSnapshotFacts(source, shorter.last);
    if (facts == null) return null;
    for (final appended in longer.skip(shorter.length)) {
      if (_tuReaderSnapshotFacts(source, appended) != facts) return null;
    }
  }
  if (keepLocal == null) return null;
  return keepLocal ? local : backup;
}

// Only a new reference pack can change display fields for identical source data.
List<TuReaderFields>? _mergeCardInfo(
  TuReaderFields previous,
  TuReaderFields incoming,
) {
  if (!incoming.containsKey('tuReaderDatabase')) return null;
  final local = previous['tuReaderCardInfo'];
  final backup = incoming['tuReaderCardInfo'];
  if (local is! List ||
      backup is! List ||
      local.isEmpty ||
      local.length != backup.length) {
    return null;
  }
  final sources = tuReaderApplicationKeys(previous);
  TuReaderFields facts(TuReaderFields row) =>
      Map.of(row)
        ..removeWhere((key, _) => tuReaderReferenceFields.contains(key));
  final result = <TuReaderFields>[];
  for (var i = 0; i < local.length; i++) {
    final a = local[i];
    final b = backup[i];
    if (a is! TuReaderFields || b is! TuReaderFields) return null;
    if (_canonical(a) != _canonical(b)) {
      if (!sources.contains((a['sourceCardId'], a['appId'], a['aid'])) ||
          !const {'TU', 'CU'}.contains(a['protocol']) ||
          (tuReaderText(a['referenceVersion']) == null &&
              tuReaderText(b['referenceVersion']) == null) ||
          _canonical(facts(a)) != _canonical(facts(b))) {
        return null;
      }
      for (final row in [a, b]) {
        for (final field in tuReaderReferenceFields) {
          if (row.containsKey(field) && row[field] is! String) return null;
        }
      }
    }
    result.add(tuReaderText(a['referenceVersion']) != null ? a : b);
  }
  return result;
}

bool _sameManualNumber(Object? local, Object? incoming) {
  if (!SuicaManualNumber.isSupportedJson(local) ||
      !SuicaManualNumber.isSupportedJson(incoming)) {
    return false;
  }
  // Preserve the local timestamp only when the value (including a clear)
  // and all future fields agree. Never use a clock to resolve a real conflict.
  String content(Object? entry) =>
      _canonical(Map.of(entry as Map)..remove('updatedAt'));
  return content(local) == content(incoming);
}

Map<String, dynamic> _mergeExtras(
  Map<String, dynamic> previous,
  Map<String, dynamic> incoming,
  String label,
) {
  final result = Map<String, dynamic>.of(previous);
  for (final entry in incoming.entries) {
    if (result.containsKey(entry.key) &&
        _canonical(result[entry.key]) != _canonical(entry.value)) {
      if (label == '卡片扩展' && entry.key == 'tuReaderDatabase') {
        final merged = _longerTuReaderHistory(previous, incoming);
        if (merged != null) {
          result[entry.key] = merged;
          continue;
        }
      }
      if (label == '卡片扩展' && entry.key == 'tuReaderCardInfo') {
        final merged = _mergeCardInfo(previous, incoming);
        if (merged != null) {
          result[entry.key] = merged;
          continue;
        }
      }
      if (label == '卡片扩展' && entry.key == 'suicaManualNumber') {
        if (_sameManualNumber(result[entry.key], entry.value)) continue;
        throw const FormatException('备份中的 Suica 手工卡面号码与本地记录冲突（含清除操作），原始数据未覆盖');
      }
      throw FormatException('$label ${entry.key} 内容冲突，原始数据未覆盖');
    }
    result[entry.key] = entry.value;
  }
  return result;
}

String _canonical(Object? value) => jsonEncode(sortedArchiveJson(value));
