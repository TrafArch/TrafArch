import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/suica_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_name_extension.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';

import 'support/test_database.dart';

FelicaReadOutcome _read({
  String? idm = '0102030405060708',
  int? balance = 900,
  bool history = true,
  bool complete = true,
  bool truncatedBlock = false,
}) => FelicaReadOutcome(
  FelicaScanResult(
    cardType: 'suica',
    displayName: 'Suica',
    cardProductType: FelicaCardType.suica,
    idm: idm,
    scannedAt: DateTime(2026, 11, 16),
    wallets: [
      FelicaWallet(
        walletId: 'suica',
        kind: FelicaWalletKind.suicaJpy,
        name: 'Suica',
        currency: 'JPY',
        fractionDigits: 0,
        balanceMinorUnits: balance,
        readState: balance == null
            ? FelicaWalletReadState.failed
            : FelicaWalletReadState.success,
      ),
    ],
    statuses: [
      FelicaReadStatus(
        stage: 'Suica 历史记录',
        state: complete ? FelicaReadState.success : FelicaReadState.failed,
        message: 'test',
      ),
    ],
    transactions: history
        ? [
            const SuicaRecordParser()
                .parseBlock(
                  blockNumber: 0,
                  bytes: [
                    0x16,
                    1,
                    0,
                    0,
                    0x33,
                    0x54,
                    1,
                    1,
                    1,
                    3,
                    0x84,
                    3,
                    0,
                    0,
                    2,
                    if (!truncatedBlock) 0,
                  ],
                )
                .toTransaction(),
          ]
        : [],
  ),
);

AppDependencies _app(AppDatabase database, {_Memory? memory}) {
  final app = AppDependencies(
    database: database,
    memoryPlatform: memory ?? _Memory(),
    bundle: MissingTestAssets(),
    settingsStore: MemorySettingsStore(),
    logger: AppLogger(store: MemoryLogStore()),
  );
  addTearDown(() {
    if (!app.disposed) app.dispose();
  });
  return app;
}

Future<void> _complete(
  AppDependencies app,
  FelicaReadOutcome outcome,
  String attempt,
  DateTime time,
) async {
  app.scan.outcome = outcome;
  await app.scan.onCompleted!(outcome, attempt, time, () => true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('部分读取后重试原时刻的余额读取，保留原始批次和整日元来源', () async {
    final app = _app(testDatabase());
    await app.init();
    final repo = app.cardRepository;
    Future<void> save(String attempt, int ms, int? amount) async {
      await _complete(
        app,
        _read(balance: amount),
        attempt,
        DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      );
      expect(await app.acceptPendingSave(attempt), isTrue);
    }

    await save('original', 100, 900);
    await save('partial', 200, null);
    final original = (await repo.exportDocuments()).single;
    expect(original.card.balanceText, 'JP￥900');
    await save('retry', 100, 900);
    final retried = (await repo.exportDocuments()).single;
    expect(retried.card.balanceText, 'JP￥900');
    expect(retried.card.sessionDataJson, original.card.sessionDataJson);
    expect(retried.batches, original.batches);
    final history = await ArchiveHistory(repo).load(retried.card.id);
    expect(history.balanceText, retried.card.balanceText);
    expect(history.balanceSource!.batchId, original.batches.last.id);
    expect(history.balanceSource!.observedAt, 100);
    expect(history.batches, hasLength(2));
    await save('next', 300, 800);
    final changed = (await repo.exportDocuments()).single;
    expect(changed.batches, hasLength(3));
    await save('retry-partial', 200, null);
    final late = (await repo.exportDocuments()).single;
    expect(late.batches.map((b) => b.readAt), [300, 200, 100]);
    expect(late.batches, changed.batches);
    expect(late.card.balanceText, 'JP￥800');
  });

  test('补存旧的部分读取不引用未来余额，重试不会重复入批', () async {
    final app = _app(testDatabase());
    await app.init();
    final repo = app.cardRepository;
    Future<void> save(String attempt, int at, int? balance) async {
      await _complete(
        app,
        _read(balance: balance),
        attempt,
        DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      );
      expect(await app.acceptPendingSave(attempt), isTrue);
    }

    await save('partial', 100, null);
    await save('measured', 200, 900);
    final first = (await repo.exportDocuments()).single;
    await save('retry', 100, null);
    final retry = (await repo.exportDocuments()).single;
    expect(retry.batches.map((b) => b.readAt), [200, 100]);
    expect(retry.batches, first.batches);
    expect(retry.card, first.card);
    expect(retry.card.balanceText, 'JP￥900');

    await _complete(
      app,
      _read(balance: null, history: false),
      'different',
      DateTime.fromMillisecondsSinceEpoch(100, isUtc: true),
    );
    expect(await app.acceptPendingSave('different'), isTrue);
    final changed = (await repo.exportDocuments()).single;
    expect(changed.batches, hasLength(3));
    final added = changed.batches.singleWhere((b) => !first.batches.contains(b));
    expect(added.payloadJson, isNot(contains('"retainedBalanceSource"')));
    expect(changed.card, first.card);
  });

  test('合并独立备份时同刻或较新一次漏读余额，摘要与详情都保留原日元精度', () async {
    final app = _app(testDatabase());
    final repo = app.cardRepository;
    await app.init();
    Future<CardArchiveDocument> capture(int ms, int? amount) async {
      await _complete(
        app,
        _read(balance: amount),
        'independent-$ms-$amount',
        DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      );
      expect(await app.acceptPendingSave('independent-$ms-$amount'), isTrue);
      final doc = (await repo.exportDocuments()).single;
      await repo.deleteCard(doc.card.id);
      return doc;
    }

    final measured = await capture(100, 900);
    final simultaneous = await capture(100, null);
    final latest = await capture(200, null);
    for (final (first, incoming, current) in [
      (measured, latest, latest),
      (latest, measured, latest),
      (simultaneous, measured, simultaneous),
      (measured, simultaneous, measured),
    ]) {
      await repo.importDocuments([first]);
      await repo.importDocuments([incoming]);
      final doc = (await repo.exportDocuments()).single;
      final history = await ArchiveHistory(repo).load(doc.card.id);
      expect(history.latestObservedFields['balanceFen'], current == measured);
      expect(history.balanceText, 'JP￥900');
      expect(doc.card.balanceText, history.balanceText);
      expect(doc.card.lastReadAt, current.card.lastReadAt);
      expect(history.batches, hasLength(2));
      expect(history.balanceSource!.observedAt, 100);
      expect(history.balanceSource!.batchId, measured.batches.single.id);
      expect(
        doc.batches.map((b) => b.payloadJson),
        unorderedEquals([
          first.batches.single.payloadJson,
          incoming.batches.single.payloadJson,
        ]),
      );
      await repo.importDocuments([incoming]);
      expect((await repo.exportDocuments()).single.toJson(), doc.toJson());
      await repo.deleteCard(doc.card.id);
    }
  });

  test('晚保存的同内容重读按余额观察时间更新日元来源，较早一笔不会回退', () async {
    final app = _app(testDatabase());
    await app.init();
    Future<void> read(int ms, {bool partial = false}) async {
      await _complete(
        app,
        partial ? _read(balance: null) : _read(),
        'read-$ms',
        DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      );
      expect(await app.acceptPendingSave('read-$ms'), isTrue);
    }

    await read(100);
    final repo = app.cardRepository;
    final original = (await repo.exportDocuments()).single;
    await read(300, partial: true);
    for (final at in [200, 150]) {
      await read(at);
      final doc = (await repo.exportDocuments()).single;
      final history = await ArchiveHistory(repo).load(doc.card.id);
      expect(doc.card.lastReadAt, 300);
      expect(history.latestObservedFields['balanceFen'], isFalse);
      expect(doc.card.balanceText, 'JP￥900');
      expect(history.balanceText, doc.card.balanceText);
      expect(history.balanceSource!.observedAt, 200);
      expect(history.balanceSource!.batchId, original.batches.single.id);
      expect(
        history.balanceSnapshot!.extensions['captureAttemptId'],
        'read-200',
      );
      final full = doc.batches.where((b) => b.readAt < 300).single;
      expect(full.readAt, 100);
      expect(full.payloadJson, history.balanceSource!.payloadJson);
      expect(doc.batches.map((b) => b.readAt), unorderedEquals([100, 300]));
      expect(history.batches, hasLength(2));
      // The attempt ID alone cannot hide a genuinely different envelope.
      final changed = ArchiveHistory.project(
        ArchiveRows(
          card: doc.card,
          batches: [
            for (final batch in doc.batches)
              if (batch.readAt == 300)
                batch.copyWith(
                  payloadJson: jsonEncode({
                    ...jsonDecode(batch.payloadJson) as Map,
                    'futureEvidence': 'kept',
                  }),
                )
              else
                batch,
          ],
        ),
      );
      expect(changed.batches, hasLength(3));
    }
  });

  test('部分读取已复用旧批次时，晚到余额只更新摘要，不增加一次虚假读取', () async {
    final app = _app(testDatabase());
    await app.init();
    final repo = app.cardRepository;
    Future<void> save(int ms, int? balance) async {
      await _complete(
        app,
        _read(balance: balance),
        'capture-$ms',
        DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      );
      expect(await app.acceptPendingSave('capture-$ms'), isTrue);
    }

    await save(100, 900);
    await save(200, null);
    await save(300, null);
    final original = (await repo.exportDocuments()).single;
    expect(original.batches.map((b) => b.readAt), [200, 100]);
    await save(250, 900);
    final history = await ArchiveHistory(repo).load(original.card.id);
    expect(history.card!.lastReadAt, 300);
    expect(history.balanceSource!.observedAt, 250);
    expect(history.balanceText, 'JP￥900');
    expect(history.batches.map((b) => b.readAt), [200, 100]);
    await save(400, 850);
    final updated = (await repo.exportDocuments()).single;
    expect(updated.batches.map((b) => b.readAt), [400, 200, 100]);
    expect(updated.batches[1], original.batches.first);
    expect(updated.card.balanceText, 'JP￥850');
  });

  Future<void> saveTruncated(AppDependencies app, int at, int? balance) async {
    await _complete(
      app,
      _read(balance: balance, truncatedBlock: true),
      'capture-$at',
      DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
    );
    expect(await app.acceptPendingSave('capture-$at'), isTrue);
  }

  test('交替读出和漏读相同余额时，来源重读不增加部分读取批次', () async {
    final app = _app(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await saveTruncated(app, 100, 900);
    await saveTruncated(app, 200, null);
    final first = (await repo.exportDocuments()).single;
    await saveTruncated(app, 300, 900);
    await saveTruncated(app, 400, null);
    final replay = (await repo.exportDocuments()).single;
    expect(replay.batches.map((b) => b.readAt), [200, 100]);
    expect(replay.batches.map((b) => b.id), first.batches.map((b) => b.id));
    final history = await ArchiveHistory(repo).load(first.card.id);
    expect(history.balanceSource!.observedAt, 300);
    expect(history.balanceText, 'JP￥900');
    expect(projectArchiveRecords([history]), hasLength(2));
    final partial = jsonDecode(replay.batches.first.payloadJson) as Map;
    final source = partial['retainedBalanceSource'] as Map;
    final original = jsonDecode(source['payloadJson'] as String) as Map;
    final identity = CardSessionSnapshot.contentIdentity;
    final expected = identity(replay.batches.first.payloadJson);
    expect(expected, isNotNull);
    for (final changed in [
      {'batchId': 'another-batch'},
      {'payloadJson': jsonEncode({...original, 'futureEvidence': true})},
      {'observedAt': null},
    ]) {
      final raw = jsonEncode({
        ...partial,
        'retainedBalanceSource': {...source, ...changed},
      });
      expect(identity(raw), isNot(expected));
    }
    await repo.importDocuments([first]);
    final merged = (await repo.exportDocuments()).single;
    expect(merged.batches, replay.batches);
    expect(merged.card.sessionDataJson, replay.card.sessionDataJson);
    await saveTruncated(app, 500, 850);
    await saveTruncated(app, 600, null);
    final changed = (await repo.exportDocuments()).single;
    expect(changed.batches.map((b) => b.readAt), [600, 500, 200, 100]);
    expect(changed.card.balanceText, 'JP￥850');
  });

  test('余额来源更新过的摘要转入保留摘要后，不再重复展示和导出不完整块', () async {
    final app = _app(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await saveTruncated(app, 100, 900);
    await saveTruncated(app, 300, null);
    await saveTruncated(app, 200, 850);
    final earlier = (await repo.exportDocuments()).single;
    expect(earlier.card.balanceText, 'JP￥850');
    expect(earlier.batches, hasLength(3));
    await repo.deleteCard(earlier.card.id);
    await saveTruncated(app, 400, 800);
    final later = (await repo.exportDocuments()).single;
    await repo.deleteCard(later.card.id);
    for (final (first, second) in [(earlier, later), (later, earlier)]) {
      await repo.importDocuments([first]);
      await repo.importDocuments([second]);
      final merged = (await repo.exportDocuments()).single;
      final summary = merged.retainedSummaries.single;
      final card = summary['card'] as Map<String, dynamic>;
      expect(card['sessionDataJson'], earlier.card.sessionDataJson);
      expect(
        merged.batches.map((b) => b.payloadJson),
        unorderedEquals([
          ...earlier.batches.map((b) => b.payloadJson),
          later.batches.single.payloadJson,
        ]),
      );
      final history = await ArchiveHistory(repo).load(merged.card.id);
      expect(history.balanceText, 'JP￥800');
      expect(history.batches.map((b) => b.readAt), [400, 300, 200, 100]);
      expect(projectArchiveRecords([history]), hasLength(4));
      for (final uncertain in [
        {
          ...summary,
          'fieldObservationTimes': {'balanceFen': 199},
        },
        {
          ...summary,
          'card': {...card, 'balanceFen': 900},
        },
        {
          ...summary,
          'card': {...card, 'currencyCode': 'CNY'},
        },
        {
          ...summary,
          'card': {
            ...card,
            'sessionDataJson': jsonEncode({
              ...jsonDecode(earlier.card.sessionDataJson!) as Map,
              'otherObservation': 1,
            }),
          },
        },
      ]) {
        final projected = ArchiveHistory.project(
          ArchiveRows(
            card: merged.card,
            batches: merged.batches,
            retainedSummaries: [uncertain],
          ),
        );
        expect(projected.batches, hasLength(5));
      }
      expect((await repo.exportDocuments()).single.encode(), merged.encode());
      await repo.deleteCard(merged.card.id);
    }
  });

  for (final partial in [false, true]) {
    test('同一备份重读后双向合并保留整日元，重读后再部分读取=$partial', () async {
      final a = _app(testDatabase());
      final b = _app(testDatabase());
      await a.init();
      await b.init();
      Future<void> read(
        AppDependencies app,
        int ms, {
        bool partial = false,
      }) async {
        final attempt = 'suica-$ms';
        await _complete(
          app,
          partial ? _read(balance: null) : _read(),
          attempt,
          DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
        );
        expect(await app.acceptPendingSave(attempt), isTrue);
      }

      await read(a, 100);
      final original = (await a.cardRepository.exportDocuments()).single;
      await b.cardRepository.importDocuments([original]);
      await read(b, 200);
      if (partial) await read(b, 250, partial: true);
      await read(a, 300, partial: true);
      final local = (await a.cardRepository.exportDocuments()).single;
      final remote = (await b.cardRepository.exportDocuments()).single;
      final replay = remote.batches.singleWhere((b) => b.readAt == 100);
      expect(replay.id, original.batches.single.id);
      expect(replay.readAt, 100);
      expect(replay.payloadJson, isNot(original.batches.single.payloadJson));
      for (final (app, other) in [(a, remote), (b, local)]) {
        final repo = app.cardRepository;
        await repo.importDocuments([other]);
        final doc = (await repo.exportDocuments()).single;
        final history = await ArchiveHistory(repo).load(doc.card.id);
        expect(history.balanceText, 'JP￥900');
        expect(doc.card.balanceText, history.balanceText);
        expect(history.balanceSource!.observedAt, 200);
        expect(history.balanceSource!.payloadJson, replay.payloadJson);
        expect(history.balanceSource!.batchId, replay.id);
        expect(doc.card.lastReadAt, 300);
        expect(history.latestObservedFields['balanceFen'], isFalse);
        expect(doc.batches, hasLength(partial ? 3 : 2));
        expect(history.batches, hasLength(doc.batches.length));
        if (!partial) {
          final retained = doc.retainedSummaries.singleWhere(
            (summary) => summary['card']['sessionDataJson'] == replay.payloadJson,
          );
          final uncertain = ArchiveHistory.project(
            ArchiveRows(
              card: doc.card,
              batches: doc.batches,
              retainedSummaries: [
                {
                  ...retained,
                  'fieldObservationTimes': {
                    ...retained['fieldObservationTimes'] as Map,
                    'balanceFen': 199,
                  },
                },
              ],
            ),
          );
          expect(uncertain.batches, hasLength(3));
        }
        expect(projectSuicaArchive(history).records, hasLength(1));
        expect(
          doc.batches,
          contains(local.batches.singleWhere((b) => b.readAt == 300)),
        );
        expect(
          doc.batchExtensions[replay.id]?.values,
          contains(original.batches.single.payloadJson),
        );
        await repo.importDocuments([other]);
        expect((await repo.exportDocuments()).single.toJson(), doc.toJson());
        await read(app, 400, partial: true);
        final after = await ArchiveHistory(repo).load(doc.card.id);
        expect(after.balanceText, 'JP￥900');
        expect(after.balanceSource!.observedAt, 200);
      }
    });
  }

  test('Suica saves integer yen, frozen journeys and explicit identity across reopen and backup', () async {
    final directory = await Directory.systemTemp.createTemp(
      'trafarch-suica-archive-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/archive.sqlite');
    final db = AppDatabase(NativeDatabase(file));
    var closed = false;
    addTearDown(() async {
      if (!closed) await db.close();
    });
    final app = _app(db);
    await app.init();
    await _complete(app, _read(), 'suica-one', DateTime(2026, 11, 16, 10));
    final pending = app.pendingCardSave;
    expect(pending, isNotNull);
    expect(pending!.fingerprint, 'felica:suica:idm:0102030405060708');
    expect(pending.cardNumber, isNull);
    expect(pending.balanceFen, 900);
    final snapshot = CardSessionSnapshot.decode(pending.sessionDataJson!)!;
    expect(snapshot.context.minorUnitDigits, 0);
    expect(snapshot.context.currencyCode, 'JPY');
    expect((snapshot.extensions['suica'] as Map)['records'], hasLength(1));
    expect(await app.acceptPendingSave('suica-one'), isTrue);
    final saved = (await app.cardRepository.getAllCards()).single;
    await app.cardRepository.renameCard(saved.id, '日本旅行');
    await _complete(
      app,
      _read(balance: null, history: false, complete: false),
      'partial',
      DateTime(2026, 11, 16, 11),
    );
    expect(app.pendingCardSave!.balanceFen, isNull);
    expect(app.pendingCardSave!.transactionCount, isNull);
    expect(await app.acceptPendingSave('partial'), isTrue);
    app.dispose();
    await db.close();
    closed = true;
    final reopened = AppDatabase(NativeDatabase(file));
    var reopenedClosed = false;
    addTearDown(() async {
      if (!reopenedClosed) await reopened.close();
    });
    final repository = CardRepository(reopened);
    final cards = await repository.getAllCards();
    expect(cards, hasLength(1));
    expect(cards.single.customName, '日本旅行');
    expect(cards.single.balanceFen, 900);
    expect(cards.single.cardNumber, isNull);
    final history = await ArchiveHistory(repository).load(cards.single.id);
    expect(history.balanceText, 'JP￥900');
    expect(history.batches, hasLength(2));
    final documents = await repository.exportDocuments();
    await reopened.close();
    reopenedClosed = true;
    final target = CardRepository(testDatabase());
    await target.importDocuments(documents);
    final imported = (await target.getAllCards()).single;
    final importedHistory = await ArchiveHistory(target).load(imported.id);
    expect(importedHistory.balanceText, 'JP￥900');
    expect(
      importedHistory.batches.map((b) => b.decoded.rawJson),
      history.batches.map((b) => b.decoded.rawJson),
    );
  });

  test(
    'invalid or absent IDm cannot create a Suica archive identity',
    () async {
      final app = _app(testDatabase());
      await app.init();
      for (final idm in [
        null,
        '',
        '0000000000000000',
        '0102',
        '010203040506070Z',
        'XX0102030405060708',
      ]) {
        app.archive.clearSession();
        await _complete(
          app,
          _read(idm: idm),
          'invalid',
          DateTime(2026, 11, 16),
        );
        expect(app.pendingCardSave, isNull, reason: '$idm');
      }
    },
  );

  test('different IDm creates separate cards and successful empty history observes zero', () async {
    final app = _app(testDatabase());
    await app.init();
    for (final idm in ['0102030405060708', '0102030405060709']) {
      await _complete(
        app,
        _read(idm: idm, history: false),
        idm,
        DateTime(2026, 11, 16),
      );
      expect(app.pendingCardSave, isNotNull);
      expect(app.pendingCardSave!.transactionCount, 0);
      expect(await app.acceptPendingSave(idm), isTrue);
    }
    expect(await app.cardRepository.getAllCards(), hasLength(2));
  });
}

class _Memory implements MemoryPlatform {
  String? text;
  @override
  void listen(Future<bool> Function(bool kill) handler) {}
  @override
  void dispose() {}
  @override
  Future<String?> readRecovery() async => text;
  @override
  Future<void> clearRecovery() async {
    text = null;
  }

  @override
  Future<void> writeRecovery(String content) async {
    text = content;
  }
}
