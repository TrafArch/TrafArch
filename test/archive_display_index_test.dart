import 'dart:ffi' show IntPtr, sizeOf;
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_display_index.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';

import 'support/archive_fixtures.dart';

CardArchiveDocument _document(String name) => CardArchiveDocument(
  card: SavedCard(
    id: 'stored',
    cardFingerprint: 'test:single',
    cardType: 'china_tunion',
    customName: name,
    identificationSource: 'test',
    createdAt: 1,
    updatedAt: 1,
  ),
  batches: const [],
  fieldObservationTimes: const {},
  extensions: {'opaque': 'x' * 8192},
);

final _data = ArchiveDisplayData(
  identities: const {'test:single', 'other:identity'},
  header: 'preview',
  body: Uint8List.fromList([1, 2, 3]),
  annual: Uint8List.fromList([4, 5]),
);

void main() {
  late Directory temp;
  late File file;
  late AppDatabase db;
  late CardRepository repo;
  late ArchiveDisplayIndex index;
  void connect() {
    db = AppDatabase(NativeDatabase(file));
    repo = CardRepository(db);
    index = ArchiveDisplayIndex(db);
  }

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('trafarch-displays-');
    file = File('${temp.path}/cards.sqlite');
    connect();
    addTearDown(() async {
      await db.close();
      temp.deleteSync(recursive: true);
    });
    await repo.importDocuments([_document('甲')]);
  });

  Future<ArchiveDisplaySource> source() async {
    final key = (await index.pending()).single;
    return (await index.source(key))!;
  }

  test('完整库重新打开时一次核对结构，不逐个重发建表和触发器语句', () async {
    final input = await source();
    await index.publish(input.key, _data);
    await db.close();
    // Drift runs beforeOpen through its own executor, outside interceptWith.
    final log = <String>[];
    final previous = driftRuntimeOptions.debugPrint;
    driftRuntimeOptions.debugPrint = log.add;
    try {
      db = AppDatabase(NativeDatabase(file, logStatements: true));
      expect(await ArchiveDisplayIndex(db).header('stored'), 'preview');
    } finally {
      driftRuntimeOptions.debugPrint = previous;
    }
    expect(log.where((s) => s.contains('CREATE ')), isEmpty);
    final reads = log.where((s) => s.contains('SELECT ')).length;
    expect(reads, inInclusiveRange(2, 3), reason: '结构检查、待修复文档检查和首个卡面查询');
  });

  test('支持文件映射的 64 位连接限量读取，关闭重开后不改变档案', () async {
    final before = (await repo.exportDocuments()).single.encode();
    final comparison = sqlite.sqlite3.open(file.path);
    final available = comparison.select('PRAGMA main.mmap_size=1073741824');
    comparison.close();
    await db.close();
    connect();
    if (sizeOf<IntPtr>() == 8 && available.isNotEmpty) {
      final setting = await db
          .customSelect('PRAGMA main.mmap_size')
          .getSingle();
      expect(setting.data.values.single, available.single.values.single);
    }
    expect((await repo.exportDocuments()).single.encode(), before);
    expect(await index.pending(), hasLength(1));
  });

  test('冷开只需读展示索引，完整备份不包含索引', () async {
    final original = (await repo.exportDocuments()).single.encode();
    final input = await source();
    expect(input.document.decode().card.customName, '甲');
    expect(await index.publish(input.key, _data), isTrue);
    await db.close();
    connect();
    expect(await index.pending(), isEmpty);
    expect((await index.read('stored'))!.body, [1, 2, 3]);
    expect(await index.header('stored'), 'preview');
    expect((await repo.exportDocuments()).single.encode(), original);
  });

  test('升级时可读的旧格式继续可用，曾超限的档案也能重新生成', () async {
    final input = await source();
    await index.publish(input.key, _data);
    await db.customStatement('UPDATE archive_display_index SET format=1');
    await db.close();
    connect();
    expect(await index.pending(), [input.key]);
    expect((await index.read('stored'))!.body, [1, 2, 3]);
    final report = (await index.forReport()).single;
    expect(report.body, isNull);
    expect(report.document?.decode().card.id, 'stored');
    expect(await index.publish(input.key, _data), isTrue);
    expect(await index.pending(), isEmpty);
    await db.customStatement(
      'UPDATE archive_display_index SET format=1, body=NULL, annual=NULL',
    );
    expect(await index.read('stored'), isNull);
    expect((await source()).key, input.key);
    await repo.deleteCard('stored');
    expect(await index.publish(input.key, _data), isFalse);
    expect(await index.pending(), isEmpty);
  });

  test('重复打开已核实的旧详情无需重扫正文，同修订换格式和改档均须重验', () async {
    await repo.importDocuments([
      _document('甲').copyWith(
        importedRecords: const [
          {
            'entry_time': '2026-11-30T23:50:00',
            'amount': '-3.00',
            'currency': 'CNY',
            'source': 'TU 0x1A',
          },
        ],
      ),
    ]);
    final input = await source();
    await index.publish(input.key, _data);
    await db.customStatement('UPDATE archive_display_index SET format=19');
    await db.close();
    final log = <String>[];
    final previous = driftRuntimeOptions.debugPrint;
    driftRuntimeOptions.debugPrint = log.add;
    try {
      db = AppDatabase(NativeDatabase(file, logStatements: true));
      repo = CardRepository(db);
      expect((await repo.displayIndex.read('stored'))?.key, input.key);
      log.clear();
      expect((await repo.displayIndex.read('stored'))?.key, input.key);
      expect(log.where((s) => s.contains('payload_json')), isEmpty);
      await db.customStatement(
        "INSERT INTO archive_identity_keys VALUES('import','other:identity','new')",
      );
      expect(await repo.displayIndex.read('stored'), isNull);
      await db.customStatement(
        "DELETE FROM archive_identity_keys WHERE kind='import'",
      );
      expect((await repo.displayIndex.read('stored'))?.key, input.key);
      await db.customStatement('UPDATE archive_display_index SET format=18');
      expect(await repo.displayIndex.read('stored'), isNull);
      await db.customStatement('UPDATE archive_display_index SET format=19');
      expect((await repo.displayIndex.read('stored'))?.key, input.key);
      await repo.renameCard('stored', '乙');
      expect(await repo.displayIndex.read('stored'), isNull);
      final next = (await repo.displayIndex.pending()).single;
      expect(next.revision, isNot(input.key.revision));
      await repo.displayIndex.publish(next, _data);
      await db.customStatement('UPDATE archive_display_index SET format=19');
      log.clear();
      expect((await repo.displayIndex.read('stored'))?.key, next);
      expect(log.where((s) => s.contains('payload_json')), isNotEmpty);
    } finally {
      driftRuntimeOptions.debugPrint = previous;
    }
  });

  Future<void> expectReplayedAfterUpgrade(String snapshot, int version) async {
    final doc = _document('甲');
    await repo.importDocuments([
      doc.copyWith(
        batches: [
          CardReadBatch(
            id: 'ride',
            cardId: doc.card.id,
            cardFingerprint: doc.card.cardFingerprint,
            readAt: 1,
            parseVersion: 1,
            payloadJson: snapshot,
          ),
        ],
      ),
    ]);
    final input = await source();
    await index.publish(input.key, _data);
    await db.customStatement('UPDATE archive_display_index SET format=?', [
      version,
    ]);
    await db.close();
    connect();
    expect(await index.header('stored'), 'preview');
    expect(await index.read('stored'), isNull);
    expect(await index.pending(), [input.key]);
    final report = (await index.forReport()).single;
    expect(report.body, isNull);
    expect(report.document!.decode().batches.single.payloadJson, snapshot);
    expect(await index.publish(input.key, _data), isTrue);
    expect(await index.pending(), isEmpty);
    expect((await index.read('stored'))!.body, [1, 2, 3]);
  }

  test('途中充值合并升级后立即重算旧票据和年度统计，保留卡面与原始交易', () async {
    final snapshot = CardSessionSnapshot(
      trips: [
        for (final (sequence, minute, type, amount) in [
          (11, 38, '消费', 540),
          (3, 18, '充值', 5000),
          (10, 0, '消费', 0),
        ])
          TransitTrip(
            time: DateTime.utc(2026, 10, 27, 8, minute),
            amountFen: amount,
            overdraftLimitFen: 0,
            isConsume: type == '消费',
            typeName: type,
            sequence: sequence,
            terminalId: '000001',
            appTypeName: '城市轨道交通',
            isEntry: sequence == 10,
            rideStatusName: sequence == 10
                ? '进站'
                : sequence == 11
                ? '出站'
                : null,
          ),
      ],
    ).encode();
    await expectReplayedAfterUpgrade(snapshot, 9);
  });

  test('升级期间含 CU 流水的旧详情先核对镜像，卡面仍可直接使用', () async {
    final snapshot = CardSessionSnapshot(
      extensions: {
        'cuProjection': captureCuProjection([
          capturedCuConsumption(
            sfi: 0x18,
            recordNumber: 1,
            carrier: 2,
            location: ReferenceMatch(ReferenceMatchStatus.unknown, const []),
          ),
        ]),
      },
    ).encode();
    await expectReplayedAfterUpgrade(snapshot, 13);
    await expectReplayedAfterUpgrade(snapshot, 15);
    await expectReplayedAfterUpgrade(snapshot, 19);
  });

  test('只有 TU 过程记录的兼容详情不重载原档，存在钱包关联时须先核对扣款日', () async {
    final cycle = TUnionTripRecord(
      typeCode: 6,
      terminalId: '0000300089000340',
      appTypeCode: 2,
      lineStationCode: '00010002000300',
      amountFen: 200,
      balanceFen: 9000,
      time: DateTime(2026, 10, 1),
    );
    String capture([TransitTrip? wallet]) =>
        CardSessionSnapshot(processTrips: [cycle], trips: [?wallet]).encode();
    final doc = _document('甲');
    await repo.importDocuments([
      doc.copyWith(
        batches: [
          CardReadBatch(
            id: 'solo',
            cardId: doc.card.id,
            cardFingerprint: doc.card.cardFingerprint,
            readAt: 1,
            parseVersion: 1,
            payloadJson: capture(),
          ),
        ],
      ),
    ]);
    final input = await source();
    await index.publish(input.key, _data);
    await db.customStatement('UPDATE archive_display_index SET format=17');
    expect((await index.read('stored'))?.key, input.key);
    expect(await index.pending(), [input.key]);

    for (final byKey in [true, false]) {
      await repo.deleteCard('stored');
      final wallet = TransitTrip(
        time: DateTime(2026, 10, 2),
        sequence: 2,
        amountFen: 300,
        overdraftLimitFen: 0,
        isConsume: true,
        typeName: '消费',
        terminalId: '300089000340',
        displayProcessKey: byKey ? cycleDisplayKey(cycle) : null,
        matchedProcessTrip: byKey ? null : cycle,
      );
      await expectReplayedAfterUpgrade(capture(wallet), 17);
    }
  });

  test('旧版岭南通双钱包详情重新核对短读身份', () async {
    final snapshot = CardSessionSnapshot(
      extensions: const {
        'lingnanTong': {
          'cardNumber': '',
          'observations': {
            'lnt.appyConfirmed': true,
            'lnt.ticlConfirmed': true,
          },
        },
      },
    ).encode();
    await expectReplayedAfterUpgrade(snapshot, 14);
    await expectReplayedAfterUpgrade(snapshot, 16);
  });

  test('裁剪出站列的字段档案升级后立即重算日期，保留进站原文', () async {
    const row = {
      'entry_time': '2026-11-30T23:50:00',
      'amount': '-3.00',
      'currency': 'CNY',
      'source': 'TU 0x1A',
    };
    await repo.importDocuments([
      _document('甲').copyWith(importedRecords: [row]),
    ]);
    final input = await source();
    await index.publish(input.key, _data);
    await db.customStatement('UPDATE archive_display_index SET format=18');
    await db.close();
    connect();
    expect(await index.header('stored'), 'preview');
    expect(await index.read('stored'), isNull);
    expect(await index.pending(), [input.key]);
    final report = (await index.forReport()).single;
    expect(report.body, isNull);
    expect(report.document!.decode().importedRecords.single, row);
  });

  test('旧登记规则升级时补齐单笔记录，保留有效大卡修订，空卡仍直接读取', () async {
    final key = (await source()).key;
    await index.publish(key, _data);
    await repo.importDocuments([
      for (final id in ['one', 'empty'])
        CardArchiveDocument(
          card: _document(id).card
              .copyWith(id: id, cardFingerprint: 'small:$id'),
          batches: const [],
          fieldObservationTimes: const {},
          importedRecords: [
            if (id == 'one') {'amount': '2.50'},
          ],
        ),
    ]);
    expect((await index.pending()).single.id, 'one');
    await db.customStatement(
      "DELETE FROM archive_display_index WHERE card_id='one'",
    );
    await db.customStatement('DROP INDEX archive_display_pending_v2');
    await db.customStatement(
      'CREATE INDEX archive_display_pending ON archive_display_index(format,card_id)',
    );
    await db.close();
    connect();
    expect((await index.pending()).single.id, 'one');
    expect((await index.read('stored'))!.key, key);
  });

  test('另一连接等长同时间改写后拒绝旧结果，包括迟到的后台写入', () async {
    final old = await source();
    await index.publish(old.key, _data);
    final sql = sqlite.sqlite3.open(file.path);
    try {
      sql.execute('UPDATE archive_documents SET payload_json=?', [
        _document('乙').encode(),
      ]);
    } finally {
      sql.close();
    }
    expect(await index.read('stored'), isNull);
    expect(await index.header('stored'), isNull);
    expect(await index.publish(old.key, _data), isFalse);
    expect(await index.source(old.key), isNull);
    expect((await source()).document.decode().card.customName, '乙');
  });

  test('标脏、回滚、删除与同 ID 重建受原事务约束', () async {
    final old = await source();
    await index.publish(old.key, _data);
    await expectLater(
      db.transaction(() async {
        await db.customStatement("UPDATE saved_cards SET custom_name='乙'");
        expect(await index.read('stored'), isNull);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await index.header('stored'), 'preview');
    await db.customStatement("UPDATE saved_cards SET custom_name='乙'");
    expect(await index.read('stored'), isNull);
    expect(await index.pending(), isEmpty);
    await repo.refreshDocument('stored');
    final refreshed = await source();
    expect(refreshed.document.decode().card.customName, '乙');
    await repo.deleteCard('stored');
    expect(await index.pending(), isEmpty);
    await repo.importDocuments([_document('丙')]);
    expect(await index.publish(refreshed.key, _data), isFalse);
    expect(await index.read('stored'), isNull);
  });

  test('出现待核对或关联导入时不使用单卡投影', () async {
    final input = await source();
    await index.publish(input.key, _data);
    await db.customStatement(
      "INSERT INTO archive_import_pending VALUES('new')",
    );
    expect(await index.read('stored'), isNull);
    await db.customStatement('DELETE FROM archive_import_pending');
    await db.customStatement(
      "INSERT INTO archive_identity_keys VALUES('import','other:identity','new')",
    );
    expect(await index.read('stored'), isNull);
    expect((await index.forReport()).single.body, isNull);
    await db.customStatement(
      "DELETE FROM archive_identity_keys WHERE kind='import'",
    );
    expect((await index.forReport()).single.body, [4, 5]);
  });

  test('年度足迹只传输所需列，同一快照包含未索引档案，损坏投影可重建', () async {
    final input = await source();
    await index.publish(input.key, _data);
    await repo.importDocuments([
      CardArchiveDocument(
        card: _document('小卡').card
            .copyWith(id: 'tiny', cardFingerprint: 'test:tiny'),
        batches: const [],
        fieldObservationTimes: const {},
      ),
    ]);
    final report = await repo.reportInput();
    expect(report.indexed.single.body, [4, 5]);
    expect(report.decodeRows().single.card?.id, 'tiny');
    await index.invalidate(input.key);
    expect(await index.read('stored'), isNull);
    expect(await index.pending(), [input.key]);
    expect((await repo.reportInput()).decodeRows(), hasLength(2));
    await index.publish(input.key, _data);
    expect((await index.read('stored'))!.body, [1, 2, 3]);
  });

  test('8 版升级和失效触发器缺失时重新登记，不使用可能错过的旧结果', () async {
    final original = (await repo.exportDocuments()).single.encode();
    await db.close();
    final old = sqlite.sqlite3.open(file.path);
    try {
      old.execute('DROP TABLE archive_display_index');
      old.execute('PRAGMA user_version=8');
    } finally {
      old.close();
    }
    connect();
    final input = await source();
    expect(input.document.decode().encode(), original);
    await index.publish(input.key, _data);
    await db.close();
    final damaged = sqlite.sqlite3.open(file.path);
    try {
      damaged.execute('DROP TRIGGER archive_display_update');
      damaged.execute('UPDATE archive_documents SET payload_json=?', [
        _document('乙').encode(),
      ]);
    } finally {
      damaged.close();
    }
    connect();
    expect(await index.read('stored'), isNull);
    expect((await source()).document.decode().card.customName, '乙');
  });
}
