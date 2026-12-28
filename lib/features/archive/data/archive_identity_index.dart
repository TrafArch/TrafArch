import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../application/tu_reader_card_info.dart';
import '../domain/card_session_snapshot.dart';
import 'app_database.dart';
import 'tu_reader_backup.dart';

Set<String> storedCuFingerprints(String? scalar) {
  if (scalar == null || !scalar.contains('"cu"') && !scalar.contains(r'\u')) {
    return const {};
  }
  final evidence = CardSessionSnapshot.decodeResult(scalar)
      .snapshot
      ?.extensions['applicationEvidence'];
  return tuReaderCuCaptureFingerprints([
    if (evidence is List)
      for (final app in evidence)
        if (app case {'appId': 'cu', 'confirmed': true})
          ?ApplicationEvidence.tryParse(app),
  ]);
}

/// Disposable lookup keys derived from the authoritative archive JSON.
/// Persistent SQLite triggers track changes, including from other connections.
class ArchiveIdentityIndex {
  const ArchiveIdentityIndex(this.db);
  final AppDatabase db;

  /// Read-only counterpart to matching(captured: false). Bind a JSON array
  /// of eligible fingerprints. Only a complete index can rule out imports.
  static const noMatchingImport = '''
    NOT EXISTS (SELECT 1 FROM archive_import_pending)
    AND NOT EXISTS (
      SELECT 1 FROM archive_identity_keys
      WHERE kind='import' AND fingerprint IN (SELECT value FROM json_each(?))
    )
  ''';

  static const _possibleCapture =
      r"""instr(NEW.payload_json,'\"cu\"') OR instr(NEW.payload_json,'\u')""";

  // Installation, initial seeding and any repair run in the migration
  // transaction. Only the primary keys are needed until someone asks to match.
  Future<void> ensureInstalled({Set<String>? schemaObjects}) async {
    const clearNew = '''
      DELETE FROM archive_identity_keys WHERE card_id = NEW.card_id;
      DELETE FROM archive_import_pending WHERE card_id = NEW.card_id;
      DELETE FROM archive_capture_pending WHERE card_id = NEW.card_id;
    ''';
    const clearOld = '''
      DELETE FROM archive_identity_keys WHERE card_id = OLD.card_id;
      DELETE FROM archive_import_pending WHERE card_id = OLD.card_id;
      DELETE FROM archive_capture_pending WHERE card_id = OLD.card_id;
    ''';
    final triggers = <String, String>{};
    for (final update in [false, true]) {
      final name = update ? 'update' : 'insert';
      final action = update ? 'UPDATE OF payload_json,card_id' : 'INSERT';
      triggers['archive_identity_doc_$name'] =
          '''
        AFTER $action ON archive_documents BEGIN
          ${update ? clearOld : ''}
          $clearNew
          INSERT INTO archive_import_pending SELECT NEW.card_id
            WHERE CASE WHEN json_valid(NEW.payload_json)
                        THEN json_type(NEW.payload_json,'\$.card.tuReaderDatabase')='object' END;
          INSERT INTO archive_capture_pending SELECT NEW.card_id
            WHERE NEW.dirty<>0 OR $_possibleCapture;
        END
      ''';
    }
    triggers['archive_identity_doc_delete'] =
        '''
      AFTER DELETE ON archive_documents BEGIN
        $clearOld
        INSERT INTO archive_capture_pending SELECT id FROM saved_cards
          WHERE id=OLD.card_id AND session_data_json IS NOT NULL;
      END
    ''';
    triggers['archive_identity_card_delete'] = '''
      AFTER DELETE ON saved_cards BEGIN
        DELETE FROM archive_identity_keys WHERE card_id=OLD.id;
        DELETE FROM archive_import_pending WHERE card_id=OLD.id;
        DELETE FROM archive_capture_pending WHERE card_id=OLD.id;
      END
    ''';
    // A dirty/missing document takes its capture scalar from saved_cards.
    for (final (name, action, table, id, condition) in [
      (
        'card_insert',
        'INSERT',
        'saved_cards',
        'id',
        'NEW.session_data_json IS NOT NULL',
      ),
      (
        'card_scalar',
        'UPDATE OF session_data_json',
        'saved_cards',
        'id',
        'TRUE',
      ),
      (
        'doc_dirty',
        'UPDATE OF dirty',
        'archive_documents',
        'card_id',
        'NEW.dirty<>OLD.dirty',
      ),
    ]) {
      triggers['archive_identity_$name'] =
          '''
        AFTER $action ON $table
        WHEN $condition BEGIN
          INSERT INTO archive_capture_pending VALUES(NEW.$id) ON CONFLICT DO NOTHING;
        END
      ''';
    }
    const queues = ['archive_import_pending', 'archive_capture_pending'];
    final names = [
      'archive_identity_keys',
      'archive_identity_by_card',
      ...queues,
      ...triggers.keys,
    ];
    final installed =
        schemaObjects ??
        {
          for (final row
              in await db
                  .customSelect(
                    "SELECT name FROM main.sqlite_master WHERE name GLOB 'archive_*'",
                  )
                  .get())
            row.read<String>('name'),
        };
    if (installed.containsAll(names)) return;

    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS archive_identity_keys (
        kind TEXT, fingerprint TEXT, card_id TEXT,
        PRIMARY KEY(kind,fingerprint,card_id)
      ) WITHOUT ROWID
    ''');
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS archive_identity_by_card ON archive_identity_keys(card_id)',
    );
    // A partially missing index or trigger may have missed changes.
    await db.customStatement('DELETE FROM archive_identity_keys');
    for (final queue in queues) {
      await db.customStatement(
        'CREATE TABLE IF NOT EXISTS $queue(card_id TEXT PRIMARY KEY) WITHOUT ROWID',
      );
      await db.customStatement(
        'INSERT OR IGNORE INTO $queue SELECT id FROM saved_cards',
      );
    }
    for (final trigger in triggers.entries) {
      await db.customStatement(
        'CREATE TRIGGER IF NOT EXISTS ${trigger.key} ${trigger.value}',
      );
    }
  }

  static void addKeys(
    Batch batch,
    String kind,
    String id,
    Iterable<String> keys,
  ) {
    for (final fingerprint in keys) {
      batch.customStatement('INSERT INTO archive_identity_keys VALUES(?,?,?)', [
        kind,
        fingerprint,
        id,
      ]);
    }
  }

  Future<Set<String>> matching(
    Set<String> identities, {
    required bool captured,
  }) async {
    if (identities.isEmpty) return {};
    final keys = Variable(jsonEncode(identities.toList()));
    const primaryMatches =
        'SELECT id AS card_id FROM saved_cards WHERE card_fingerprint IN (SELECT value FROM json_each(?1))';
    if (captured &&
        !identities.any((key) => key.startsWith('city_union_raw_issuer:'))) {
      final rows = await db
          .customSelect(primaryMatches, variables: [keys])
          .get();
      return {for (final row in rows) row.read<String>('card_id')};
    }
    final kind = captured ? 'capture' : 'import';
    await prepare(captured: captured);
    final rows = await db
        .customSelect(
          'SELECT card_id FROM archive_identity_keys WHERE kind=?2 '
          'AND fingerprint IN (SELECT value FROM json_each(?1)) '
          '${captured ? 'UNION $primaryMatches' : ''}',
          variables: [keys, Variable(kind)],
        )
        .get();
    return {for (final row in rows) row.read<String>('card_id')};
  }

  /// The caller holds a transaction so keys and pending IDs use one snapshot.
  Future<void> prepare({required bool captured}) async {
    final kind = captured ? 'capture' : 'import';
    final pending = 'archive_${kind}_pending';
    final first = await db
        .customSelect('SELECT 1 FROM $pending LIMIT 1')
        .getSingleOrNull();
    if (first == null) return;
    final updates = captured
        ? await _pendingCaptures()
        : await _pendingImports();
    await db.batch((batch) {
      batch.customStatement(
        'DELETE FROM archive_identity_keys WHERE kind=? AND card_id IN (SELECT card_id FROM $pending)',
        [kind],
      );
      for (final entry in updates.entries) {
        addKeys(batch, kind, entry.key, entry.value);
      }
      batch.customStatement('DELETE FROM $pending');
    });
  }

  Future<Map<String, Set<String>>> _pendingImports() async {
    // CROSS JOIN starts with the small changed-ID set, then uses the card PK.
    // Only identity headers, their observation times and public READ BINARY
    // bytes cross to Dart. Never transfer the transaction ledger for indexing.
    final evidence = await db.customSelect(r'''
      SELECT p.card_id,
        (SELECT json_group_array(CASE WHEN snap.type='object' THEN json_object(
          'card',json_object('card_id',snap.value -> '$.card.card_id'),
          'apps',json((SELECT json_group_array(json_object(
            'app_id',a.value -> '$.app_id','selected_aid',a.value -> '$.selected_aid',
            'app_card_number',a.value -> '$.app_card_number','read_at',a.value -> '$.read_at'))
            FROM json_each(snap.value,'$.apps') a WHERE a.type='object' AND typeof(a.key)='integer')),
          'raw',CASE WHEN json_type(snap.value,'$.raw')='array' THEN json((SELECT json_group_array(json_object(
            'app_id',r.value -> '$.app_id','rec_no',0,'sfi',r.value -> '$.sfi','hex',r.value -> '$.hex'))
            FROM json_each(snap.value,'$.raw') r WHERE r.type='object' AND typeof(r.key)='integer'
            AND json_type(r.value,'$.rec_no') IN ('integer','real') AND r.value ->> '$.rec_no'=0
            AND (r.value ->> '$.sfi' LIKE '%21%' OR r.value ->> '$.sfi' LIKE '%x%15%'))) END
        ) END) FROM json_each(src.value) snap) AS evidence
      FROM archive_import_pending p CROSS JOIN archive_documents d ON d.card_id=p.card_id
      CROSS JOIN json_each(CASE WHEN json_valid(d.payload_json) THEN d.payload_json END,'$.card.tuReaderDatabase') src
      WHERE typeof(src.key)='text' AND src.type='array'
    ''').get();
    final imports = <String, Set<String>>{};
    for (final row in evidence) {
      final snapshots = jsonDecode(row.read<String>('evidence')) as List;
      (imports[row.read<String>('card_id')] ??= {}).addAll(
        tuReaderSnapshotFingerprints([?tuReaderCurrentSnapshot(snapshots)]),
      );
    }
    return imports;
  }

  Future<Map<String, Set<String>>> _pendingCaptures() async {
    final scalars = await db.customSelect(r'''
      WITH scalars AS (
        SELECT p.card_id, CASE WHEN d.dirty=0 THEN
          CASE WHEN json_valid(d.payload_json)
               THEN json_extract(d.payload_json,'$.card.sessionDataJson') END
          ELSE s.session_data_json END AS scalar
        FROM archive_capture_pending p CROSS JOIN saved_cards s ON s.id=p.card_id
        LEFT JOIN archive_documents d ON d.card_id=p.card_id
        WHERE CASE WHEN json_valid(d.payload_json)
          THEN json_type(d.payload_json,'$.card.tuReaderDatabase') IS NULL ELSE 1 END
      )
      SELECT card_id, scalar FROM scalars WHERE instr(scalar,'"cu"') OR instr(scalar,'\u')
    ''').get();
    return {
      for (final row in scalars)
        if (row.data['scalar'] case final String scalar)
          row.read<String>('card_id'): storedCuFingerprints(scalar),
    };
  }
}
