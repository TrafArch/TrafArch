import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:transit_card_analyzer/features/archive/application/tu_reader_card_info.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_display_index.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_balance.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';

import 'support/archive_memory.dart';

const _fingerprint = 'tunion:0200290000000000:3104770012345678901';
const _public = '020029000000000001010310477001234567890120240828203111160000';

class _RowsRead extends QueryInterceptor {
  final values = <Object?>[];
  Completer<void>? readSelected;
  int selects = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    selects++;
    final rows = await executor.runSelect(statement, args);
    values.addAll(rows.expand((row) => row.values));
    if (rows.any((row) => row['card_fingerprint'] == 'felica:test')) {
      readSelected?.complete();
      readSelected = null;
    }
    return rows;
  }
}

// Count SQLite evaluations of the payload column, including rows discarded
// within a query. A query-local view also covers reads during database open
// without shadowing the real table when migrations check its indexes.
class _ObserveArchivePayload extends QueryInterceptor {
  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('archive_documents')) {
      const observed = '''
        archive_documents AS NOT MATERIALIZED (
          SELECT card_id, observe_archive_payload(card_id,payload_json) AS payload_json,dirty
          FROM main.archive_documents
        )
      ''';
      final query = statement
          .replaceAll('main.archive_documents', 'archive_documents')
          .trimLeft();
      final withClause = RegExp(r'^WITH\b', caseSensitive: false);
      statement = withClause.hasMatch(query)
          ? query.replaceFirst(withClause, 'WITH $observed,')
          : 'WITH $observed $query';
    }
    return executor.runSelect(statement, args);
  }
}

Map<String, dynamic> _source(List<String> files) => {
  'apps': [
    {'app_id': 1, 'selected_aid': 'A000000632010105'},
  ],
  'raw': [
    for (final file in files)
      {'app_id': 1, 'sfi': '0x15', 'rec_no': 0, 'hex': file},
  ],
};

CardArchiveDocument _document(
  String id, {
  String? fingerprint,
  List<Object?>? snapshots,
  String cardType = 'china_tunion',
}) => CardArchiveDocument(
  card: SavedCard(
    id: id,
    cardFingerprint: fingerprint ?? 'legacy-$id',
    cardType: cardType,
    identificationSource: 'unknown',
    createdAt: 1,
    updatedAt: 1,
  ),
  batches: const [],
  fieldObservationTimes: const {},
  cardExtensions: {
    if (snapshots != null) 'tuReaderDatabase': {'source': snapshots},
  },
  importedRecords: [
    {'note': 'private-ledger-$id'},
  ],
);

// Seed a v7 file before the derived identity tables and triggers existed.
// Writing its authoritative JSON directly also exercises imports from old apps.
void _createV7Archive(File file, List<CardArchiveDocument> documents) {
  final sql = sqlite.sqlite3.open(file.path);
  try {
    sql.execute('''
      CREATE TABLE saved_cards (
        id TEXT PRIMARY KEY NOT NULL, card_fingerprint TEXT NOT NULL UNIQUE,
        card_type TEXT NOT NULL, official_name TEXT, custom_name TEXT,
        issuer_name TEXT, city_name TEXT, identification_source TEXT NOT NULL DEFAULT 'unknown',
        identification_confidence REAL, card_number TEXT, card_number_masked TEXT,
        balance_fen INTEGER, currency_code TEXT, transaction_count INTEGER,
        session_data_json TEXT, card_image_path TEXT, last_read_at INTEGER,
        created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
      );
      CREATE TABLE card_read_batches (
        id TEXT PRIMARY KEY NOT NULL, card_id TEXT NOT NULL, card_fingerprint TEXT NOT NULL,
        read_at INTEGER NOT NULL, parse_version INTEGER NOT NULL DEFAULT 1, payload_json TEXT NOT NULL
      );
      CREATE INDEX archive_batches_card_read ON card_read_batches(card_id,read_at DESC,id DESC);
      CREATE TABLE archive_field_observation_times (
        card_id TEXT NOT NULL, field_name TEXT NOT NULL, observed_at INTEGER NOT NULL,
        PRIMARY KEY(card_id,field_name)
      );
      CREATE TABLE archive_documents (
        card_id TEXT PRIMARY KEY NOT NULL, payload_json TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0
      );
      PRAGMA user_version=7;
    ''');
    for (final document in documents) {
      final card = document.card;
      sql.execute(
        'INSERT INTO saved_cards(id,card_fingerprint,card_type,created_at,updated_at,session_data_json) '
        'VALUES(?,?,?,?,?,?)',
        [
          card.id,
          card.cardFingerprint,
          card.cardType,
          card.createdAt,
          card.updatedAt,
          card.sessionDataJson,
        ],
      );
      sql.execute(
        'INSERT INTO archive_documents(card_id,payload_json) VALUES(?,?)',
        [card.id, document.encode()],
      );
    }
  } finally {
    sql.close();
  }
}

void main() {
  late _RowsRead read;
  late AppDatabase db;
  late CardRepository repository;
  late int documentReads;
  setUp(() {
    read = _RowsRead();
    documentReads = 0;
    db = AppDatabase(
      NativeDatabase.memory(
        setup: (sqlite) {
          sqlite.createFunction(
            functionName: 'observe_archive_payload',
            directOnly: false,
            function: (values) {
              documentReads++;
              return values.single;
            },
          );
        },
      ).interceptWith(read),
    );
    repository = CardRepository(db);
    addTearDown(db.close);
  });

  test('确认删除后补入更早批次，摘要日期不变也保留全部读数', () async {
    Future<void> save(int day) => repository.saveIdentity(
      fingerprint: _fingerprint,
      identity: const CardArchiveIdentity(cardType: CardTypes.chinaTunion),
      readAt: DateTime(2026, 11, day),
      balanceFen: day * 100,
      sessionDataJson: CardSessionSnapshot(extensions: {'sample': day})
          .encode(),
    );
    await save(2);
    final id = (await repository.getAllCards()).single.id;
    final target = (await repository.deletionTarget(id))!;
    await save(1);
    final changed = (await repository.deletionTarget(id))!;
    expect(changed.card, target.card);
    expect(changed.batchCount, 2);
    await expectLater(
      repository.deleteCardWithUndo(id, expected: target),
      throwsA(isA<ArchiveDeletionChanged>()),
    );
    expect(await repository.deletionTarget(id), changed);
    expect(
      await repository.deleteCardWithUndo(id, expected: changed),
      isA<ArchiveCardDeletion>(),
    );
    expect(await repository.deletionTarget(id), null);
  });

  test('启动预热先匹配卡面文件，再按卡包顺序限量提取轻量字段', () async {
    await repository.importDocuments([
      for (final (id, readAt) in [('b', 5), ('plain', 10), ('a', 5), ('c', 4)])
        _datedDocument(id, readAt),
    ]);
    read.values.clear();
    final rows = await repository.walletFaceCandidates(
      ids: {'a', 'b', 'c', 'missing'},
      limit: 2,
    );
    expect(rows.map((row) => row.id), ['a', 'b']);
    expect(rows.map((row) => row.sessionDataJson), [null, null]);
    expect(
      read.values.whereType<String>().any((v) => v.contains('private')),
      isFalse,
    );
    expect(await repository.walletFaceCandidates(ids: {}, limit: 8), isEmpty);
  });

  test('首页详情候选只取卡包最前面的标识，和卡面文件无关', () async {
    await repository.importDocuments([
      for (final (id, readAt) in [('c', 5), ('new', 9), ('a', 5), ('b', 5)])
        _datedDocument(id, readAt),
    ]);
    read.values.clear();
    final ids = await repository.walletDetailCandidates(limit: 3);
    expect(ids, ['new', 'a', 'b']);
    expect(read.values, ids, reason: '候选查询不传递余额、卡号或任何档案原文');
    expect(await repository.walletDetailCandidates(limit: 0), isEmpty);
  });

  test('卡包摘要只取卡面需要的来源字段，保留应用序列号的缺失、空值与原码', () async {
    for (final (index, header) in const <Map<String, dynamic>>[
      {},
      {'rawApplicationSerial': null},
      {'rawApplicationSerial': '00000123'},
    ].indexed) {
      final id = 'preview-$index';
      final doc = _document(id);
      final payload = CardSessionSnapshot(
        recordProvenance: {
          ...header,
          for (var i = 0; i < 256; i++)
            'trips[$i]': {'rawHex': 'unaltered-evidence-$i'},
        },
      ).encode();
      await repository.importDocuments([
        doc.copyWith(
          card: doc.card.copyWith(
            sessionDataJson: Value(payload),
            lastReadAt: const Value(1),
          ),
        ),
      ]);
      read.values.clear();
      read.selects = 0;
      final row = await repository.walletPreview(id);
      expect(read.selects, 1, reason: '列表摘要不应占用多次往返阻塞点卡查询');
      final summary = CardSessionSnapshot.decode(row!.card.sessionDataJson!)!;
      expect(
        read.values.whereType<String>().any(
          (v) => v.contains('unaltered-evidence'),
        ),
        isFalse,
      );
      expect(summary.recordProvenance, header);
      final full = await repository.getArchiveRows(id);
      expect(full.card!.sessionDataJson, payload);
      expect(full.importedRecords, doc.importedRecords);
    }
  });

  test('卡包预览只取八达通金额核验字段，不携带整组系统响应', () async {
    const id = 'octopus-wallet';
    const purse = {
      'version': 2,
      'idm': '0101010203040506',
      'issueType': 'sold',
      'raw': 850,
      'reserveMinor': 3500,
      'amountMinor': 5000,
    };
    final payload = CardSessionSnapshot(
      extensions: const {
        'octopusPurse': {...purse, 'extra': 'unneeded-purse-data'},
        'felicaSystems': {
          '8008': {
            'frames': ['unneeded-frame-data'],
          },
        },
      },
    ).encode();
    final doc = _document(id);
    await repository.importDocuments([
      doc.copyWith(
        card: doc.card.copyWith(
          cardType: CardTypes.octopus,
          cardFingerprint: 'felica:octopus:idm:0101010203040506',
          sessionDataJson: Value(payload),
        ),
      ),
    ]);
    read.values.clear();
    read.selects = 0;
    final preview = await repository.walletPreview(id);
    expect(read.selects, 1);
    final summary = CardSessionSnapshot.decode(preview!.card.sessionDataJson!)!;
    expect(summary.extensions['octopusPurse'], purse);
    expect(
      read.values.whereType<String>().where((v) => v.contains('unneeded-')),
      isEmpty,
    );
    expect(
      (await repository.getArchiveRows(id)).card!.sessionDataJson,
      payload,
    );
  });

  test('未建索引的旧八达通卡包和详情只从本卡唯一有效的 0117 块还原含额度金额', () async {
    final block = {
      'label': '0117 / 0',
      'bytes': [0, 0, 1, 0x5e, ...List.filled(12, 0)],
    };
    final blank = {...block, 'bytes': List.filled(16, 0)};
    final failed = {...block, 'error': 'failed'};
    int? inclusive(SavedCard card) => archivedOctopusInclusiveBalanceMinor(
      card,
      CardSessionSnapshot.decode(card.sessionDataJson!),
    );
    for (final (index, (otherCard, blocks, expected)) in [
      (false, [block], 3500),
      (true, [block], null),
      (false, [block, block], null),
      (false, [blank], null),
      (false, [failed], null),
      (false, [failed, block], 3500),
    ].indexed) {
      final id = 'legacy-octopus-$index';
      final idm = '010101020304050$index';
      final payload = CardSessionSnapshot(
        context: const ArchiveContext(systemId: 'felica_octopus'),
        extensions: {
          'felicaSystems': {
            '8008': {
              'idm': otherCard ? '0101010203040599' : idm,
              'rawBlocks': [
                ...blocks,
                {'label': 'unneeded-block'},
              ],
              'frames': ['unneeded-frame'],
            },
          },
        },
      ).encode();
      final doc = _document(id, cardType: CardTypes.octopus);
      await repository.importDocuments([
        doc.copyWith(
          card: doc.card.copyWith(
            cardFingerprint: 'felica:octopus:idm:$idm',
            sessionDataJson: Value(payload),
          ),
        ),
      ]);
      final saved = (await repository.getArchiveRows(id)).card!;
      expect(inclusive(saved), expected);
      read.values.clear();
      read.selects = 0;
      final preview = (await repository.walletPreview(id))!.card;
      expect(inclusive(preview), expected);
      expect(read.selects, 1);
      expect(preview.sessionDataJson, isNot(contains('unneeded-')));
      expect(
        (await repository.getArchiveRows(id)).card!.sessionDataJson,
        payload,
      );
    }
  });

  // These fixtures deliberately give several cards the same source ID.
  Future<void> importSeparateOwners(List<CardArchiveDocument> cards) async {
    final preview = await repository.previewImportDocuments(cards);
    await repository.importDocuments(
      cards,
      confirmedSources: preview.sourceConflicts,
    );
  }

  test('补导旧行旅录后，卡包摘要与完整详情按同一钱包时间核对余额', () async {
    Map<String, dynamic> observed(int at, int fen, {int cardAt = 0}) => {
      'card': {'card_id': 'source', 'last_read_at': cardAt},
      'apps': [
        {
          'app_id': 1,
          'selected_aid': 'A000000632010105',
          'read_at': at,
          'balance_fen': fen,
        },
      ],
      'raw': ['读取原文不进入列表'],
    };
    final latest = observed(200, 1200, cardAt: 300);
    final old = observed(100, 2000, cardAt: 400);
    final undated = observed(0, 3000, cardAt: 500);
    final response = observed(300, 0);
    final apps = response['apps'] as List;
    apps.single.remove('balance_fen');
    apps.single['balance_resp'] = '00000708';
    apps.single['select_resp'] = '不需要的应用原文';
    for (final (id, history, expected) in [
      ('older', [latest, old], 1200),
      ('recent', [old, latest], 1200),
      ('undated', [latest, undated], 1200),
      ('zero', [observed(0, 0, cardAt: 600), undated], 0),
      ('conflict', [latest, observed(200, 2000)], null),
      ('response', [response, old], 1800),
    ]) {
      final source = _document(id, snapshots: history);
      await importSeparateOwners([source]);
      expect(tuReaderWalletBalanceFen(source.cardExtensions), expected);
      read.values.clear();
      read.selects = 0;
      final preview = await repository.walletPreview(id);
      expect(read.selects, 1);
      expect(
        tuReaderWalletBalanceFen(preview!.extensions),
        expected,
        reason: id,
      );
      final transmitted = read.values.whereType<String>().join();
      expect(transmitted, isNot(contains('不需要的应用原文')));
      expect(transmitted, isNot(contains('读取原文不进入列表')));
      expect(transmitted, isNot(contains('private-ledger')));
    }
  });

  test('卡包同一次查询只带入身份一致的最近一次行旅录卡片摘要', () async {
    final source = _document(
      'mix',
      fingerprint: '1234',
      snapshots: [
        {
          'card': {'title': '旧值'},
        },
        {
          'card': {'title': '新值'},
          'apps': [
            {'app_id': 1},
          ],
          'raw': ['私有流水'],
        },
      ],
    );
    await repository.importDocuments([source, _document('other')]);
    read.values.clear();
    read.selects = 0;
    final row = await repository.walletPreview('mix');
    expect(read.selects, 1);
    expect(row!.extensions['tuReaderDatabase'], {
      'source': [
        {
          'card': {'title': '新值'},
          'apps': [
            {'app_id': 1},
          ],
        },
      ],
    });
    expect(
      read.values.whereType<String>().any(
        (s) => s.contains('私有流水') || s.contains('private-ledger'),
      ),
      isFalse,
    );
    await db.customStatement(r'''UPDATE archive_documents
          SET payload_json=json_set(payload_json,'$.card.cardFingerprint',1234)
          WHERE card_id='mix' ''');
    expect(
      (await repository.walletPreview('mix'))!.extensions,
      isEmpty,
      reason: '数字标识不能在连接查询中被转成同值的文本标识',
    );
    await overwriteArchivePayload(
      db,
      source
          .copyWith(card: source.card.copyWith(cardFingerprint: 'another'))
          .encode(),
      'mix',
    );
    final changed = await repository.walletPreview('mix');
    expect(changed!.card.id, 'mix');
    expect(changed.extensions, isEmpty);
    expect(await repository.walletPreview('missing'), null);
  });

  test('卡包预取跳过缺失、待重建和超预算档案，前台仍能读取完整记录', () async {
    final large = _document('large').copyWith(
      importedRecords: [
        {'note': '好' * (750 * 1024)},
      ],
    );
    await repository.importDocuments([_document('dirty'), large]);
    await (db.update(db.savedCards)..where((row) => row.id.equals('dirty')))
        .write(const SavedCardsCompanion(customName: Value('新名称')));
    read.values.clear();
    for (final id in ['missing', 'dirty', 'large']) {
      expect(await repository.walletDetailInput(id), null, reason: id);
    }
    expect(read.values, isEmpty, reason: '过滤在 SQLite 内完成，原文不跨入界面线程');
    final dirty = await repository.watchArchiveRowsForDetail('dirty').first;
    expect(dirty.single.card!.customName, '新名称');
    final rows = await repository.watchArchiveRowsForDetail('large').first;
    expect(rows.single.importedRecords, large.importedRecords);
  });

  test('预加载的独立交通联合卡一次查询核验，打开期间仍响应新导入和删除', () async {
    await repository.importDocuments([
      _document('saved', fingerprint: _fingerprint),
    ]);
    final cache = ArchiveDetailCache();
    final prepared = (await repository.walletDetailInput('saved'))!
        .decodeInto(cache);
    read.selects = 0;
    final details = StreamIterator(
      repository.watchArchiveRowsForDetail('saved', cache: cache),
    );
    addTearDown(details.cancel);
    expect(await details.moveNext(), isTrue);
    expect(details.current.single, same(prepared));
    expect(read.selects, 1, reason: '单次 SQLite 查询同时核验卡片、原文及是否存在关联导入');
    final matched = details.moveNext();
    await repository.importDocuments([_importedTu('one')]);
    expect(await matched.timeout(const Duration(seconds: 5)), isTrue);
    expect(
      details.current.map((row) => row.card!.id),
      unorderedEquals(['saved', 'one']),
    );
    final removed = details.moveNext();
    await repository.deleteCard('saved');
    expect(await removed.timeout(const Duration(seconds: 5)), isTrue);
    expect(details.current, isEmpty);
  });

  test('预取不装入关联导入卡，打开详情仍复核新出现的匹配与歧义', () async {
    await repository.importDocuments([
      _document('saved', fingerprint: _fingerprint),
      _importedTu('one'),
    ]);
    read.values.clear();
    final cache = ArchiveDetailCache();
    final input = (await repository.walletDetailInput('saved'))!;
    final prefetched = input.decodeInto(cache);
    expect(
      read.values.whereType<String>().any(
        (v) => v.contains('private-ledger-one'),
      ),
      isFalse,
    );
    Future<List<ArchiveRows>> open() =>
        repository.watchArchiveRowsForDetail('saved', cache: cache).first;
    final first = await open();
    expect(first.first, same(prefetched));
    expect(first.map((row) => row.card!.id), unorderedEquals(['saved', 'one']));
    await importSeparateOwners([_importedTu('two')]);
    final again = await open();
    expect(
      again.map((row) => row.card!.id),
      unorderedEquals(['saved', 'one', 'two']),
    );
  });

  test('重开详情核对完整存档，等长同时间的新原文、改名和删除均使复用失效', () async {
    final original = _document('selected', fingerprint: 'felica:test');
    await repository.importDocuments([original, _document('other')]);
    final cache = ArchiveDetailCache();
    final prefetched = (await repository.walletDetailInput('selected'))!
        .decodeInto(cache);
    Future<ArchiveRows?> open() async =>
        (await repository
                .watchArchiveRowsForDetail('selected', cache: cache)
                .first)
            .singleOrNull;
    final before = (await open())!;
    expect(before, same(prefetched));
    await repository.renameCard('other', '仅变更另一张卡');
    read.values.clear();
    expect(await open(), same(before));
    expect(read.values, contains('felica:test'), reason: '每次打开仍需读库核验身份和内容');

    final changed = original.copyWith(
      importedRecords: [
        {'note': 'updated-ledger-selected'},
      ],
    );
    expect(changed.encode().length, original.encode().length);
    await overwriteArchivePayload(db, changed.encode(), 'selected');
    final fresh = (await open())!;
    expect(fresh, isNot(same(before)));
    expect(fresh.importedRecords, changed.importedRecords);
    await repository.renameCard('selected', '新卡名');
    expect((await open())!.card!.customName, '新卡名');
    await repository.deleteCard('selected');
    expect(await open(), null);
  });

  test('年度足迹不复用旧乘车口径，重建前仍可打开兼容的卡片详情', () async {
    final doc = _document('stored', fingerprint: 'test:stored');
    await repository.importDocuments([doc]);
    final index = repository.displayIndex;
    final key = (await index.pending()).single;
    final data = ArchiveDisplayData(
      identities: {doc.card.cardFingerprint},
      header: 'preview',
      body: Uint8List.fromList([1, 2]),
      annual: Uint8List.fromList([3, 4]),
    );
    expect(await index.publish(key, data), isTrue);
    for (var version = 1; version < ArchiveDisplayIndex.format; version++) {
      await db.customStatement('UPDATE archive_display_index SET format=?', [
        version,
      ]);
      expect((await index.read(key.id))!.body, [1, 2]);
      final report = await repository.reportInput();
      expect(report.indexed, isEmpty);
      expect(report.decodeRows().single.card!.id, key.id);
      expect(await index.pending(), [key]);
    }
    await db.customStatement('UPDATE archive_display_index SET format=2.5');
    expect(await index.read(key.id), null);
    expect(await index.publish(key, data), isTrue);
    expect((await repository.reportInput()).indexed.single.body, [3, 4]);
  });

  test('北京互通卡跨年校正前的旧展示索引需回原档案取时钟', () async {
    final secondary = _document('secondary');
    final payload = CardSessionSnapshot(
      extensions: const {
        'applicationEvidence': [
          {'appId': 'df1001', 'confirmed': true},
        ],
      },
    ).encode();
    await repository.importDocuments([
      _document('stored', cardType: CardTypes.localCard),
      secondary.copyWith(
        card: secondary.card.copyWith(sessionDataJson: Value(payload)),
      ),
    ]);
    final index = repository.displayIndex;
    final keys = await index.pending();
    expect(keys, hasLength(2));
    for (final key in keys) {
      await index.publish(
        key,
        ArchiveDisplayData(
          identities: {'legacy-${key.id}'},
          header: 'preview',
          body: Uint8List.fromList([1]),
          annual: Uint8List.fromList([2]),
        ),
      );
      expect((await index.read(key.id))!.body, [1]);
    }
    // The next annual-only change does not invalidate corrected local clocks.
    await db.customStatement('UPDATE archive_display_index SET format=7');
    for (final key in keys) {
      expect((await index.read(key.id))!.body, [1]);
    }
    expect((await repository.reportInput()).indexed, isEmpty);
    await db.customStatement('UPDATE archive_display_index SET format=6');
    for (final key in keys) {
      expect(await index.read(key.id), null);
    }
    expect(await index.pending(), keys);
  });

  test('年度输入冷开只取一次 SQLite 快照，未建索引的档案仍完整可读', () async {
    final documents = [
      for (final id in ['one', 'two']) _document(id, fingerprint: 'test:$id'),
    ];
    await repository.importDocuments(documents);
    read.selects = 0;
    final report = await repository.watchReportInputs().first;
    expect(report.decodeRows().map((row) => row.card!.id), ['one', 'two']);
    expect(read.selects, 1);
  });

  test('冷开大档案只搬运一次完整文档，解码后按文档修订复核', () async {
    final document = _document('selected', fingerprint: 'felica:test').copyWith(
      importedRecords: [
        {'note': 'x' * (256 * 1024)},
      ],
    );
    await repository.importDocuments([document]);
    read.values.clear();
    final rows = await repository.watchArchiveRowsForDetail('selected').first;
    expect(rows.single.importedRecords, document.importedRecords);
    expect(
      read.values.whereType<String>().where((s) => s.length >= 256 * 1024),
      hasLength(1),
    );
  });

  test('大档案解码期间可改名，详情返回重新核对过的读取结果', () async {
    final document = _document('selected', fingerprint: 'felica:test').copyWith(
      importedRecords: [
        {'note': 'x' * (128 * 1024)},
      ],
    );
    await repository.importDocuments([document]);
    final readStarted = read.readSelected = Completer<void>();
    final first = repository.watchArchiveRowsForDetail('selected').first;
    await readStarted.future.timeout(const Duration(seconds: 5));
    await repository.renameCard('selected', '更新后的卡名');
    final rows = await first.timeout(const Duration(seconds: 5));
    expect(rows.single.card?.customName, '更新后的卡名');
    expect(rows.single.importedRecords, document.importedRecords);
  });

  test('整包解码时数据库只取一次每张卡的完整原文，仍核对索引身份', () async {
    final cards = [
      for (var i = 0; i < 4; i++)
        _document('archive-$i', fingerprint: 'test:$i'),
    ];
    await repository.importDocuments(cards);
    await db.customStatement('''
      CREATE TEMP VIEW archive_documents AS
      SELECT card_id, observe_archive_payload(payload_json) AS payload_json, dirty
      FROM main.archive_documents
    ''');
    expect(await repository.exportDocuments(), hasLength(4));
    expect(documentReads, cards.length);
    await db.customStatement(
      'UPDATE main.archive_documents SET payload_json=? WHERE card_id=?',
      [cards.last.encode(), cards.first.card.id],
    );
    await expectLater(repository.exportDocuments(), throwsFormatException);
  });

  for (final size in [301, 1000]) {
    test(
      'cold and repeated reads for new identities skip $size unrelated documents',
      () async {
        await repository.importDocuments([
          for (var id = 0; id < size; id++)
            _importedTu(
              'other-$id',
              files: [_public.replaceAll('23456789', '99999999')],
            ),
        ]);
        // Observe actual payload evaluation inside SQLite, including values
        // filtered out before the Drift query returns its first row.
        await db.customStatement('''
      CREATE TEMP VIEW archive_documents AS
      SELECT card_id, observe_archive_payload(payload_json) AS payload_json, dirty
      FROM main.archive_documents
    ''');
        for (final fingerprint in [
          _fingerprint,
          '${_fingerprint}1',
          _fingerprint,
        ]) {
          final rows = await _readRows(
            repository,
            fingerprint: fingerprint,
          ).first;
          expect(rows, isEmpty);
          expect(
            documentReads,
            0,
            reason: 'payloads inspected for $fingerprint',
          );
        }
      },
    );
  }

  test('reopened 1000-card wallet reads only matched and externally changed documents', () async {
    final oldWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
      () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldWarning,
    );
    final dir = await Directory.systemTemp.createTemp(
      'trafarch-durable-index-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/archive.sqlite');
    final unrelated = _public.replaceAll('23456789', '99999999');
    CardArchiveDocument document(int i, String hex) =>
        _importedTu('card-$i', files: [hex]);
    final setup = AppDatabase(NativeDatabase(file));
    try {
      final saved = CardRepository(setup);
      await saved.importDocuments([
        for (var i = 0; i < 1000; i++)
          document(i, i == 0 ? _public : unrelated),
      ]);
      expect((await _readRows(saved).first).single.card!.id, 'card-0');
    } finally {
      await setup.close();
    }
    final touched = <String>{};
    AppDatabase reopen() => AppDatabase(
      NativeDatabase(
        file,
        setup: (connection) {
          connection.createFunction(
            functionName: 'observe_archive_payload',
            directOnly: false,
            function: (args) {
              touched.add(args.first! as String);
              return args.last;
            },
          );
        },
      ).interceptWith(_ObserveArchivePayload()),
    );
    Future<List<String>> readCard(AppDatabase reader) async => [
      for (final row in await _readRows(CardRepository(reader)).first)
        row.card!.id,
    ];
    final reader = reopen();
    try {
      expect(await readCard(reader), ['card-0']);
      expect(
        touched.length,
        1,
        reason: 'distinct archive documents examined on first read after closing and reopening',
      );
      expect(touched, {'card-0'});
      final writer = sqlite.sqlite3.open(file.path);
      try {
        void replace() => writer.execute(
          'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
          [document(999, _public).encode(), 'card-999'],
        );
        writer.execute('BEGIN');
        replace();
        writer.execute('ROLLBACK');
        touched.clear();
        expect(await readCard(reader), ['card-0']);
        expect(touched, {'card-0'});
        replace();
        touched.clear();
        expect(await readCard(reader), unorderedEquals(['card-0', 'card-999']));
        expect(touched, {'card-0', 'card-999'});
      } finally {
        writer.close();
      }
    } finally {
      await reader.close();
    }
    final offline = sqlite.sqlite3.open(file.path);
    try {
      offline.execute(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [document(777, _public).encode(), 'card-777'],
      );
    } finally {
      offline.close();
    }
    touched.clear();
    final again = reopen();
    try {
      expect(
        await readCard(again),
        unorderedEquals(['card-0', 'card-777', 'card-999']),
      );
      expect(touched, {'card-0', 'card-777', 'card-999'});
    } finally {
      await again.close();
    }
    final damaged = sqlite.sqlite3.open(file.path);
    try {
      damaged.execute('DROP TRIGGER archive_identity_doc_update');
      damaged.execute(
        'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
        [document(999, unrelated).encode(), 'card-999'],
      );
    } finally {
      damaged.close();
    }
    final repaired = reopen();
    try {
      expect(await readCard(repaired), unorderedEquals(['card-0', 'card-777']));
      expect(
        await repaired
            .customSelect(
              "SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='archive_identity_doc_update'",
            )
            .get(),
        hasLength(1),
      );
    } finally {
      await repaired.close();
    }
    touched.clear();
    final clean = reopen();
    try {
      expect(await readCard(clean), unorderedEquals(['card-0', 'card-777']));
      expect(touched, {'card-0', 'card-777'});
    } finally {
      await clean.close();
    }
  });

  test('重建匹配索引与导入共用同一应用的有效身份，时间或身份冲突时不猜测', () async {
    Map<String, dynamic> snapshot(
      int at,
      List<String> files, {
      String number = '01',
    }) => {
      ..._source(files),
      'card': {'card_id': 'source'},
      'apps': [
        {
          'app_id': 1,
          'selected_aid': 'A000000632010105',
          'app_card_number': number,
          'read_at': at,
        },
      ],
    };
    final known = snapshot(2, [_public]);
    final old = snapshot(1, []);
    final different = snapshot(3, [_public.replaceAll('23456789', '99999999')]);
    for (final (id, snapshots) in [
      ('eligible', [known, old]),
      ('newer', [known, snapshot(3, [])]),
      ('undated', [known, snapshot(0, [])]),
      ('different', [known, snapshot(1, [], number: '02')]),
      ('conflicting', [known, different, old]),
      ('newIdentity', [known, different]),
    ]) {
      final document = _document(id, snapshots: snapshots);
      expect(
        tuReaderCardFingerprints(document.cardExtensions)
            .contains(_fingerprint),
        id == 'eligible',
        reason: id,
      );
      // Populate the in-memory fixture through the normal pending-index path.
      await db.into(db.savedCards).insert(document.card);
      await db.customStatement(
        'INSERT INTO archive_documents(card_id,payload_json) VALUES(?,?)',
        [id, document.encode()],
      );
    }
    read.values.clear();
    final rows = await _readRows(repository).first;
    expect(rows.map((r) => r.card!.id), ['eligible']);
    final sent = read.values.whereType<String>().join();
    expect(sent, isNot(contains('private-ledger-conflicting')));
    expect(sent, isNot(contains('private-ledger-different')));
  });

  test('committed replacement, rollback, deletion and undo keep exact import identities', () async {
    final original = _importedTu('replace');
    final changed = _importedTu(
      'replace',
      files: [_public.replaceAll('23456789', '99999999')],
    );
    await repository.importDocuments([original]);
    Future<List<String>> matches() => _matchingIds(repository);
    Future<void> replace(CardArchiveDocument document) => db.customStatement(
      'INSERT OR REPLACE INTO archive_documents(card_id,payload_json) VALUES(?,?)',
      [document.card.id, document.encode()],
    );
    expect(await matches(), ['replace']);
    await expectLater(
      db.transaction(() async {
        await replace(changed);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await matches(), ['replace']);
    await replace(changed);
    expect(await matches(), isEmpty);
    await replace(original);
    expect(await matches(), ['replace']);
    final deletion = (await repository.deleteCardWithUndo('replace'))!;
    expect(await matches(), isEmpty);
    expect(await repository.undoCardDeletion(deletion), isTrue);
    expect(await matches(), ['replace']);
  });

  test('v7 upgrade preserves mixed CU imports, native reverse pairing and external changes', () async {
    final oldWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
      () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldWarning,
    );
    final dir = await Directory.systemTemp.createTemp('trafarch-index-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/archive.sqlite');
    final original = _importedTu('old');
    final cu = _document('old-cu');
    final raw = 'ABCD123400000000000000001234567890ABCDE0${'00' * 10}';
    final mixed = _importedTu(
      'mixed',
      files: [_public.replaceAll('23456789', '99999999')],
    );
    final documents = [
      original,
      _importedCu('old-cu-import', raw),
      cu.copyWith(
        card: cu.card.copyWith(
          sessionDataJson: Value(
            _nativeCu(raw, notes: 'private-capture-old-cu').encode(),
          ),
        ),
      ),
    ];
    final nativeScalar = documents.last.card.sessionDataJson!;
    documents.add(
      mixed.copyWith(
        card: mixed.card.copyWith(sessionDataJson: Value(nativeScalar)),
      ),
    );
    _createV7Archive(file, documents);
    final reader = AppDatabase(NativeDatabase(file).interceptWith(read));
    addTearDown(reader.close);
    final reopened = CardRepository(reader);
    Future<List<String>> matches() => _matchingIds(reopened);
    expect(await matches(), ['old']);
    expect(
      read.values.whereType<String>().any(
        (v) => v.contains('private-capture-old-cu'),
      ),
      isFalse,
    );
    Future<List<String>> reverse() async => [
      for (final row
          in await reopened.watchArchiveRowsForDetail('old-cu-import').first)
        row.card!.id,
    ];
    expect(await reverse(), unorderedEquals(['old-cu-import', 'old-cu']));
    expect(
      (await reader.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      9,
    );
    final canonical = await reader
        .customSelect('SELECT card_id,payload_json FROM archive_documents')
        .get();
    expect(
      {
        for (final row in canonical)
          row.read<String>('card_id'): row.read<String>('payload_json'),
      },
      {for (final doc in documents) doc.card.id: doc.encode()},
    );
    final writer = AppDatabase(NativeDatabase(file));
    addTearDown(writer.close);
    await (writer.update(writer.savedCards)
          ..where((row) => row.id.equals('mixed')))
        .write(const SavedCardsCompanion(customName: Value('dirty mixed')));
    expect(await reverse(), unorderedEquals(['old-cu-import', 'old-cu']));
    await (writer.update(writer.savedCards)
          ..where((row) => row.id.equals('old-cu')))
        .write(const SavedCardsCompanion(sessionDataJson: Value(null)));
    expect(await reverse(), ['old-cu-import']);
    await overwriteArchivePayload(writer, _document('old').encode(), 'old');
    expect(await matches(), isEmpty);
    await overwriteArchivePayload(writer, original.encode(), 'old');
    expect(await matches(), ['old']);
  });

  for (final ambiguous in [false, true]) {
    test(
      'first read looks up eligible imports without reading unrelated ledgers (ambiguous=$ambiguous)',
      () async {
        final other = _public.replaceAll('23456789', '99999999');
        await repository.importDocuments([
          for (final (id, hex) in [
            ('eligible', _public),
            ('other', other),
            if (ambiguous) ('duplicate', _public),
          ])
            _importedTu(
              id,
              fingerprint: 'tu-reader-$id',
              cardType: CardTypes.importedTuReader,
              files: [hex],
            ),
          _importedTu('ineligible'),
        ]);
        read.values.clear();
        await repository.saveIdentity(
          fingerprint: _fingerprint,
          identity: const CardArchiveIdentity(cardType: CardTypes.chinaTunion),
        );
        for (final id in ['other', 'ineligible']) {
          expect(
            read.values.whereType<String>().any(
              (s) => s.contains('private-ledger-$id'),
            ),
            isFalse,
          );
        }
        final cards = await repository.getAllCards();
        final saved = cards.singleWhere(
          (card) => card.cardFingerprint == _fingerprint,
        );
        if (ambiguous) {
          expect(cards, hasLength(5));
          expect(
            cards.where(
              (card) => card.cardFingerprint.startsWith('tu-reader-'),
            ),
            hasLength(3),
          );
        } else {
          expect(cards, hasLength(3));
          expect(saved.id, 'eligible');
          expect(
            (await repository.getArchiveRows(saved.id))
                .importedRecords
                .single['note'],
            'private-ledger-eligible',
          );
        }
      },
    );
  }

  test('pairs the direct card using its stored CU evidence when this read contains only TU', () async {
    final raw = 'ABCD123400000000000000001234567890ABCDE0${'00' * 10}';
    final snapshot = _nativeCu(raw).encode();
    final direct = _document('saved', fingerprint: _fingerprint);
    await repository.importDocuments([
      direct.copyWith(
        card: direct.card.copyWith(sessionDataJson: Value(snapshot)),
      ),
      _importedCu('import-cu', raw),
      _document('unrelated'),
    ]);
    read.values.clear();
    final events = StreamIterator(_readRows(repository));
    addTearDown(events.cancel);
    expect(await events.moveNext(), isTrue);
    expect(
      events.current.map((row) => row.card!.id),
      unorderedEquals(['saved', 'import-cu']),
    );
    expect(
      read.values.whereType<String>().any(
        (s) => s.contains('private-ledger-unrelated'),
      ),
      isFalse,
    );
    await (db.update(db.savedCards)..where((card) => card.id.equals('saved')))
        .write(const SavedCardsCompanion(sessionDataJson: Value(null)));
    expect(await events.moveNext(), isTrue);
    expect(events.current.single.card!.id, 'saved');
  });

  test(
    'hydrates only the direct card and every independently matching import',
    () async {
      final other = _public.replaceAll('23456789', '99999999');
      await repository.importDocuments([
        _document('saved', fingerprint: _fingerprint),
        _importedTu('import-one'),
        _importedTu(
          'import-two',
          files: [_public.toLowerCase().split('').join(' ')],
        ),
        _document(
          'older',
          snapshots: [
            _source([_public]),
            _source([other]),
          ],
        ),
        _importedTu('conflicting', files: [_public, other]),
        _importedTu('other', files: [other]),
        _document('corrupt'),
      ]);
      await db.customStatement(
        "UPDATE archive_documents SET payload_json='broken' WHERE card_id='corrupt'",
      );
      read.values.clear();
      final rows = await _readRows(repository).first;
      expect(
        rows.map((row) => row.card!.id),
        unorderedEquals(['saved', 'import-one', 'import-two']),
      );
      for (final id in ['older', 'conflicting', 'other']) {
        expect(
          read.values.whereType<String>().any(
            (s) => s.contains('private-ledger-$id'),
          ),
          isFalse,
          reason: 'Unrelated archive payload crossed the SQLite boundary',
        );
      }
      final broken = await _readRows(
        repository,
        fingerprint: 'legacy-corrupt',
      ).first;
      expect(broken.single.documentReadIssue, isA<FormatException>());
    },
  );

  test('ignores unrelated updates and publishes changed dirty and legacy batch indexes', () async {
    await repository.importDocuments([
      _document('selected', fingerprint: 'felica:test'),
      _document('unrelated'),
    ]);
    final events = StreamIterator(
      _readRows(repository, fingerprint: 'felica:test'),
    );
    addTearDown(events.cancel);
    expect(await events.moveNext(), isTrue);
    expect(events.current.single.batches, isEmpty);
    final next = events.moveNext();
    final invalidation = read.readSelected = Completer<void>();
    await repository.renameCard('unrelated', 'renamed');
    await invalidation.future.timeout(const Duration(seconds: 5));
    await db
        .into(db.cardReadBatches)
        .insert(
          CardReadBatchesCompanion.insert(
            id: 'first',
            cardId: 'selected',
            cardFingerprint: 'felica:test',
            readAt: 2,
            payloadJson: 'legacy',
          ),
        );
    expect(await next.timeout(const Duration(seconds: 5)), isTrue);
    expect(events.current.single.batches.single.id, 'first');
    expect(
      events.current.single.importedRecords.single['note'],
      'private-ledger-selected',
    );
    await db.customStatement(
      "DELETE FROM archive_documents WHERE card_id='selected'",
    );
    await (db.update(db.cardReadBatches)
          ..where((row) => row.id.equals('first')))
        .write(const CardReadBatchesCompanion(payloadJson: Value('changed')));
    expect(await events.moveNext().timeout(const Duration(seconds: 5)), isTrue);
    expect(events.current.single.batches.single.payloadJson, 'changed');
    expect(events.current.single.importedRecords, isEmpty);
  });

  test('restores a raw CU identity without a primary fingerprint and accepts legacy escaped JSON keys', () async {
    final raw = 'ABCD123400000000000000001234567890ABCDE0${'00' * 10}9000';
    await repository.importDocuments([
      _importedCu('cu', raw, sfi: '21'),
      _document(
        'damaged-evidence',
        snapshots: [
          {
            'apps': ['invalid', null],
            'raw': [true, 'invalid'],
          },
        ],
      ),
    ]);
    await db.customStatement(
      r"""UPDATE archive_documents SET payload_json=replace(payload_json, '"tuReaderDatabase"', '"tuReader\u0044atabase"') WHERE card_id='cu'""",
    );
    final rows = await repository
        .watchArchiveRowsForRead(
          fingerprint: null,
          tuReaderFingerprints: {
            'city_union_raw_issuer:ABCD1234:1234567890ABCDE0',
          },
        )
        .first;
    expect(rows.single.card!.id, 'cu');
    expect(rows.single.importedRecords.single['note'], 'private-ledger-cu');
  });
}

CardArchiveDocument _importedTu(
  String id, {
  List<String> files = const [_public],
  String? fingerprint,
  String cardType = 'china_tunion',
}) => _document(
  id,
  fingerprint: fingerprint,
  cardType: cardType,
  snapshots: [_source(files)],
);

CardArchiveDocument _importedCu(String id, String raw, {Object sfi = 21}) =>
    _document(
      id,
      snapshots: [
        {
          'apps': [
            {'app_id': 7, 'selected_aid': 'A00000000386980701'},
          ],
          'raw': [
            {'app_id': 7, 'rec_no': 0, 'sfi': sfi, 'hex': raw},
          ],
        },
      ],
    );

CardSessionSnapshot _nativeCu(String raw, {String? notes}) =>
    CardSessionSnapshot(
      extensions: {
        'applicationEvidence': [
          {
            'appId': 'cu',
            'confirmed': true,
            'payload': {
              'kind': 'parsed_card',
              'selectedAid': 'A00000000386980701',
              'records': [
                {'sfi': 21, 'rawHex': raw},
              ],
            },
          },
        ],
        'notes': ?notes,
      },
    );

Stream<List<ArchiveRows>> _readRows(
  CardRepository repo, {
  String fingerprint = _fingerprint,
}) => repo.watchArchiveRowsForRead(
  fingerprint: fingerprint,
  tuReaderFingerprints: {},
);

Future<List<String>> _matchingIds(CardRepository repo) async => [
  for (final row in await _readRows(repo).first) row.card!.id,
];

CardArchiveDocument _datedDocument(String id, int readAt) =>
    _document(id).copyWith(
      card: _document(id).card.copyWith(
        lastReadAt: Value(readAt),
        sessionDataJson: const Value('{"private":"unneeded"}'),
      ),
    );
