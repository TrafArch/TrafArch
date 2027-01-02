import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/card_archive_document.dart';
import '../domain/card_types.dart';
import 'app_database.dart';
import 'src/archive_queries.dart';
import 'archive_document_store.dart';

typedef ArchiveDisplayKey = ({String id, String revision});
typedef ArchiveDisplaySource = ({
  ArchiveDisplayKey key,
  ArchiveDocumentInput document,
});

/// Only the owner of the projection interprets these bytes. Neither the
/// archive document, the transfer codecs nor a read session depend on them.
class ArchiveDisplayData {
  const ArchiveDisplayData({
    required this.identities,
    required this.header,
    required this.body,
    required this.annual,
  });

  final Set<String> identities;
  final String header;
  final Uint8List body;
  final Uint8List annual;
}

typedef ArchiveDisplayEntry = ({ArchiveDisplayKey key, Uint8List body});
typedef ArchiveDisplayBuilder = ArchiveDisplayData? Function(
  ArchiveDisplayKey key,
  CardArchiveDocument document,
);

/// A detached import preview. No database access or writes until the user
/// confirms. A changed merge plan falls back to the usual pending revision.
class ArchiveImportDisplays {
  ArchiveImportDisplays.build(
    List<CardArchiveDocument> planned,
    ArchiveDisplayBuilder project,
  ) {
    for (final document in planned) {
      final payload = document.encode();
      if (document.batches.isEmpty &&
          document.card.sessionDataJson == null &&
          document.importedRecords.isEmpty &&
          document.retainedSummaries.isEmpty &&
          payload.length < ArchiveDisplayIndex._alwaysIndex &&
          utf8.encode(payload).length < ArchiveDisplayIndex._alwaysIndex) {
        continue;
      }
      final id = document.card.id;
      final revision = const Uuid().v4().replaceAll('-', '').toUpperCase();
      final data = project((id: id, revision: revision), document);
      if (data != null) _prepared[id] = (payload, revision, data);
    }
  }

  final _prepared = <String, (String, String, ArchiveDisplayData)>{};

  /// Bind the display and its single-use revision to the same batch as the
  /// canonical write. The normal invalidation trigger has just run and no
  /// connection can observe the temporary, empty row between statements.
  void enqueue(Batch batch, String id, String payload) {
    final candidate = _prepared.remove(id);
    if (candidate == null || candidate.$1 != payload) return;
    final (_, revision, data) = candidate;
    batch.customStatement(
      '''
      UPDATE archive_display_index
      SET revision=?, format=?, identities=?, header=?, body=?, annual=?
      WHERE card_id=? AND format=0
    ''',
      [
        revision,
        ArchiveDisplayIndex.format,
        jsonEncode(data.identities.toList()),
        data.header,
        data.body,
        data.annual,
        id,
      ],
    );
  }
}

typedef ArchiveReportEntry = ({
  String id,
  String? revision,
  Uint8List? body,
  ArchiveDocumentInput? document,
});

/// A disposable, per-document read model. Every authoritative write installs
/// a fresh revision (the trigger default or an exact, one-use import preview).
/// The revision, not a timestamp, also guards delayed background writes.
class ArchiveDisplayIndex {
  const ArchiveDisplayIndex(this.db);

  final AppDatabase db;

  // Increment whenever projection, matching or presentation semantics change.
  static const format = 23;
  // Repository getters create short-lived indexes. Share only the decision
  // for a few recent old rows on this connection, never the source or body.
  static final _verifiedDetails =
      Expando<Map<String, ({String revision, int format})>>();
  static const _recentDetails = 8;
  // A wallet containing many short histories is still a large report.
  // Inspect only small envelopes. Never parse a large document in a trigger.
  static const _alwaysIndex = 8 * 1024;
  static String _needsDisplay(String column) =>
      '''
    CASE WHEN octet_length($column)>=$_alwaysIndex THEN 1
         WHEN json_valid($column) THEN
           json_type($column,'\$.batches[0]') IS NOT NULL OR
           json_type($column,'\$.card.sessionDataJson')='text' OR
           json_type($column,'\$.retainedSummaries[0]') IS NOT NULL OR
           json_type($column,'\$.importedRecords[0]') IS NOT NULL
         ELSE 0 END
  ''';

  Future<void> ensureInstalled(Set<String> schemaObjects) async {
    const triggers = {
      'archive_display_insert': 'AFTER INSERT',
      'archive_display_update': 'AFTER UPDATE',
      'archive_display_delete': 'AFTER DELETE',
    };
    final names = [
      'archive_display_index',
      'archive_display_pending_v2',
      ...triggers.keys,
    ];
    if (schemaObjects.containsAll(names)) return;

    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS archive_display_index (
        card_id TEXT PRIMARY KEY NOT NULL,
        revision TEXT NOT NULL DEFAULT (hex(randomblob(16))),
        format INTEGER NOT NULL DEFAULT 0,
        identities TEXT,
        header TEXT,
        annual BLOB,
        body BLOB
      )
    ''');
    final upgrade = schemaObjects.containsAll([
      'archive_display_index',
      'archive_display_pending',
      ...triggers.keys,
    ]);
    await db.customStatement('DROP INDEX IF EXISTS archive_display_pending');
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS archive_display_pending_v2 '
      'ON archive_display_index(format,card_id)',
    );
    // Repair may follow writes made while one invalidator was missing.
    // Only register IDs here. No capture parsing on database open.
    if (!upgrade) await db.customStatement('DELETE FROM archive_display_index');
    await db.customStatement('''
      INSERT OR IGNORE INTO archive_display_index(card_id)
      SELECT card_id FROM archive_documents
      WHERE dirty=0 AND ${_needsDisplay('payload_json')}
    ''');
    for (final trigger in triggers.entries) {
      await db.customStatement('DROP TRIGGER IF EXISTS ${trigger.key}');
      final insert = trigger.value != 'AFTER DELETE';
      final remove = trigger.value != 'AFTER INSERT';
      await db.customStatement('''
        CREATE TRIGGER IF NOT EXISTS ${trigger.key}
        ${trigger.value} ON archive_documents BEGIN
          ${remove ? 'DELETE FROM archive_display_index WHERE card_id=OLD.card_id;' : ''}
          ${insert ? '''
            DELETE FROM archive_display_index WHERE card_id=NEW.card_id;
            INSERT INTO archive_display_index(card_id)
              SELECT NEW.card_id WHERE NEW.dirty=0
                AND ${_needsDisplay('NEW.payload_json')};
          ''' : ''}
        END
      ''');
    }
  }

  Future<List<ArchiveDisplayKey>> pending() async {
    final rows = await db.customSelect('''
      SELECT v.card_id, v.revision
      FROM archive_display_index v JOIN saved_cards s ON s.id=v.card_id
      WHERE v.format<$format
      ORDER BY s.last_read_at DESC, s.updated_at DESC, s.id ASC
    ''').get();
    return [for (final row in rows) _key(row)];
  }

  /// Wake the single background writer only for committed archive changes.
  /// Publishing derived rows does not invalidate any archive streams.
  Stream<void> get changes => db
      .tableUpdates(
        TableUpdateQuery.onAllTables([db.savedCards, db.cardReadBatches]),
      )
      .map((_) {});

  static ArchiveDisplayKey _key(QueryRow row) =>
      (id: row.read<String>('card_id'), revision: row.read<String>('revision'));

  Future<bool> isCurrent(ArchiveDisplayKey key) async =>
      await db.archiveRow(
        'SELECT 1 FROM archive_display_index WHERE card_id=? AND revision=?',
        [Variable(key.id), Variable(key.revision)],
      ) !=
      null;

  Future<ArchiveDisplaySource?> source(ArchiveDisplayKey key) async {
    final row = await db.archiveRow(
      '''
      SELECT s.card_fingerprint, d.payload_json
      FROM archive_display_index v
      JOIN archive_documents d ON d.card_id=v.card_id
      JOIN saved_cards s ON s.id=v.card_id
      WHERE v.card_id=? AND v.revision=? AND d.dirty=0 AND v.format<>$format
    ''',
      [Variable(key.id), Variable(key.revision)],
    );
    if (row == null) return null;
    return (
      key: key,
      document: ArchiveDocumentInput.fromIndex(
        id: key.id,
        fingerprint: row.read<String>('card_fingerprint'),
        payload: row.read<String>('payload_json'),
      ),
    );
  }

  /// A null result marks a document that needs the full archive path. It
  /// won't be retried on every launch until the document or format changes.
  Future<bool> publish(ArchiveDisplayKey key, ArchiveDisplayData? data) async {
    final count = await db.customUpdate(
      '''
      UPDATE archive_display_index
      SET format=$format, identities=?, header=?, body=?, annual=?
      WHERE card_id=? AND revision=?
    ''',
      variables: [
        Variable<String>(
          data == null ? null : jsonEncode(data.identities.toList()),
        ),
        Variable<String>(data?.header),
        Variable<Uint8List>(data?.body),
        Variable<Uint8List>(data?.annual),
        Variable(key.id),
        Variable(key.revision),
      ],
    );
    return count == 1;
  }

  /// A corrupt projection can be rebuilt. Never invalidate a replacement.
  Future<void> invalidate(ArchiveDisplayKey key) => db.customStatement(
    '''
    UPDATE archive_display_index
    SET format=0, identities=NULL, header=NULL, body=NULL, annual=NULL
    WHERE card_id=? AND revision=?
  ''',
    [key.id, key.revision],
  );

  // A native card can acquire a matching TU Reader archive after its own
  // contents were indexed. Pairing (including ambiguity) then belongs to the
  // full repository query. Never use a single-card answer in its place.
  static const _eligible =
      '''
    typeof(v.format)='integer' AND v.format BETWEEN 1 AND $format
    AND typeof(v.body)='blob' AND typeof(v.annual)='blob'
    -- Legacy standalone wallets need not contain application evidence.
    -- A secondary DF 1001 can also have device-relative transaction days.
    AND CASE WHEN v.format>=7 THEN 1
      WHEN s.card_type='${CardTypes.localCard}' THEN 0
      WHEN json_valid(s.session_data_json) THEN NOT EXISTS (
        SELECT 1 FROM json_each(s.session_data_json, '\$.applicationEvidence') e
        WHERE e.type='object'
          AND json_extract(e.value, '\$.appId') IN ('tft','df1001','beijing')
          AND json_extract(e.value, '\$.confirmed')=1
      ) ELSE 1 END
    AND NOT EXISTS (SELECT 1 FROM archive_import_pending)
    AND CASE WHEN json_valid(v.identities) THEN
      json_type(v.identities)='array' AND
      s.card_fingerprint IN (SELECT value FROM json_each(v.identities)) AND
      NOT EXISTS (
        SELECT 1 FROM archive_identity_keys k
        WHERE k.kind='import' AND k.fingerprint IN
          (SELECT value FROM json_each(v.identities))
      ) END
  ''';

  // Project just the requested columns, especially when reading a header.
  Future<QueryRow?> _eligibleRow(
    String columns,
    String id, {
    String? revision,
    bool detail = false,
  }) => db.archiveRow(
    '''
        SELECT $columns FROM archive_display_index v
        JOIN saved_cards s ON s.id=v.card_id
        WHERE v.card_id=? AND ${revision == null ? '' : 'v.revision=? AND '}$_eligible
          ${detail ? _detailCompatible : ''}
        ''',
    [Variable(id), if (revision != null) Variable(revision)],
  );

  Future<String?> header(String id) async {
    final row = await _eligibleRow('v.header', id);
    return row?.readNullable<String>('header');
  }

  // Text only selects old details for replay. Only the journey projector
  // can confirm a seat or a recharge between rail endpoints. Current rows
  // and wallet headers never need to inspect the original document.
  static const _detailCompatible = '''
    AND CASE WHEN v.format>=20 THEN 1 ELSE NOT EXISTS (
      SELECT 1 FROM archive_documents d WHERE d.card_id=v.card_id
        AND (
          instr(CAST(d.payload_json AS BLOB), CAST('cuProjection' AS BLOB))>0
          OR (v.format<19 AND instr(CAST(d.payload_json AS BLOB), CAST('entry_time' AS BLOB))>0)
          -- A standalone 1E has no wallet link that could hide a second
          -- debit. Check both the explicit key and the older embedded link.
          OR (v.format<18 AND instr(CAST(d.payload_json AS BLOB), CAST('lineStationCode' AS BLOB))>0
              AND (instr(CAST(d.payload_json AS BLOB), CAST('1E|' AS BLOB))>0
                   OR instr(CAST(d.payload_json AS BLOB), CAST('matchedProcess' AS BLOB))>0))
          OR (v.format<17 AND instr(CAST(d.payload_json AS BLOB), CAST('lingnanTong' AS BLOB))>0)
          OR (v.format<11 AND instr(CAST(d.payload_json AS BLOB), CAST('大兴机场线' AS BLOB))>0)
          OR (v.format<10 AND instr(CAST(d.payload_json AS BLOB), CAST('充值' AS BLOB))>0)
        )
    ) END
  ''';

  Future<ArchiveDisplayEntry?> read(String id) async =>
      (await readWithFormat(id))?.entry;

  /// Return the format with the exact bytes it describes. Background
  /// repacking may change it while keeping the same document revision.
  /// A speculative read must be confirmed before checking a legacy source.
  Future<({ArchiveDisplayEntry entry, int format})?> readWithFormat(
    String id, {
    Future<bool>? confirmLegacy,
  }) async {
    const columns = 'v.card_id, v.revision, v.body, v.format';
    final known = _verifiedDetails[db]?[id];
    QueryRow? row;
    if (known != null) {
      // Never skip wallet ownership, newly paired imports or revision checks.
      // A background repack can change the format with the same revision.
      row = await _eligibleRow(columns, id, revision: known.revision);
      if (row?.read<int>('format') != known.format) {
        _verifiedDetails[db]?.remove(id);
        if (row?.read<int>('format') != format) row = null;
      }
    }
    if (row == null && confirmLegacy != null) {
      // A pointer down can turn into a scroll. Never load the document (or
      // an unverified body) while the gesture is still undecided.
      row = await _eligibleRow(
        'v.card_id, v.revision, v.format, '
        'CASE WHEN v.format=$format THEN v.body END AS body',
        id,
      );
      if (row == null) return null;
      if (row.read<int>('format') != format) {
        if (!await confirmLegacy) return null;
        // The read below checks ownership again after confirmation.
        row = null;
      }
    }
    row ??= await _eligibleRow(columns, id, detail: true);
    if (row == null) return null;
    final version = row.read<int>('format');
    if (version < format) {
      final checked = _verifiedDetails[db] ??= {};
      checked.remove(id);
      checked[id] = (revision: row.read<String>('revision'), format: version);
      if (checked.length > _recentDetails) checked.remove(checked.keys.first);
    }
    return (
      entry: (key: _key(row), body: row.read<Uint8List>('body')),
      format: version,
    );
  }

  Future<bool> matches(ArchiveDisplayKey key) async =>
      await _eligibleRow('1', key.id, revision: key.revision) != null;

  /// Most reports need just this one statement, including mixed wallets
  /// with small unindexed documents. Materialize only the decision per ID,
  /// never the blobs. Pending imports and legacy rows request a transaction.
  Future<List<ArchiveReportEntry>> forReport() async {
    final rows = await db.customSelect('''
      WITH choices AS MATERIALIZED (
        SELECT s.id, s.card_fingerprint, s.last_read_at, s.updated_at, v.revision,
          -- Earlier annual projections can include non-ride transactions.
          CASE WHEN v.format=$format AND $_eligible THEN 1 ELSE 0 END AS ready
        FROM saved_cards s LEFT JOIN archive_display_index v ON v.card_id=s.id
      )
      SELECT c.id, c.card_fingerprint, c.revision, v.annual AS body,
             d.payload_json AS document
      FROM choices c
      LEFT JOIN archive_display_index v ON c.ready AND v.card_id=c.id
      LEFT JOIN archive_documents d ON NOT c.ready AND d.card_id=c.id
        AND d.dirty=0 AND NOT EXISTS (SELECT 1 FROM archive_import_pending)
      ORDER BY c.last_read_at DESC, c.updated_at DESC, c.id ASC
    ''').get();
    return [
      for (final row in rows)
        (
          id: row.read<String>('id'),
          revision: row.readNullable<String>('revision'),
          body: row.readNullable<Uint8List>('body'),
          document: switch (row.readNullable<String>('document')) {
            final payload? => ArchiveDocumentInput.fromIndex(
              id: row.read<String>('id'),
              fingerprint: row.read<String>('card_fingerprint'),
              payload: payload,
            ),
            null => null,
          },
        ),
    ];
  }
}
