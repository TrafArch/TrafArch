import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_record_count.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/suica_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_name_extension.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';

import 'support/archive_felica_app.dart';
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
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await _saveSuica(app, 100, 900, attempt: 'original');
    await _saveSuica(app, 200, null, attempt: 'partial');
    final original = (await repo.exportDocuments()).single;
    expect(original.card.balanceText, 'JP￥900');
    await _saveSuica(app, 100, 900, attempt: 'retry');
    final retried = (await repo.exportDocuments()).single;
    expect(retried.card.balanceText, 'JP￥900');
    expect(retried.card.sessionDataJson, original.card.sessionDataJson);
    expect(retried.batches, original.batches);
    final history = await ArchiveHistory(repo).load(retried.card.id);
    expect(history.balanceText, retried.card.balanceText);
    expect(history.balanceSource!.batchId, original.batches.last.id);
    expect(history.balanceSource!.observedAt, 100);
    expect(history.batches, hasLength(2));
    await _saveSuica(app, 300, 800, attempt: 'next');
    final changed = (await repo.exportDocuments()).single;
    expect(changed.batches, hasLength(3));
    await _saveSuica(app, 200, null, attempt: 'retry-partial');
    final late = (await repo.exportDocuments()).single;
    expect(late.batches.map((b) => b.readAt), [300, 200, 100]);
    expect(late.batches, changed.batches);
    expect(late.card.balanceText, 'JP￥800');
  });

  test('补存旧的部分读取不引用未来余额，重试不会重复入批', () async {
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await _saveSuica(app, 100, null, attempt: 'partial');
    await _saveSuica(app, 200, 900, attempt: 'measured');
    final first = (await repo.exportDocuments()).single;
    await _saveSuica(app, 100, null, attempt: 'retry');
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
    final added = changed.batches.singleWhere(
      (b) => !first.batches.contains(b),
    );
    expect(added.payloadJson, isNot(contains('"retainedBalanceSource"')));
    expect(changed.card, first.card);
  });

  test('合并独立备份时同刻或较新一次漏读余额，摘要与详情都保留原日元精度', () async {
    final app = felicaArchiveApp(testDatabase());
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
    final app = felicaArchiveApp(testDatabase());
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
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await _saveSuica(app, 100, 900);
    await _saveSuica(app, 200, null);
    await _saveSuica(app, 300, null);
    final original = (await repo.exportDocuments()).single;
    expect(original.batches.map((b) => b.readAt), [200, 100]);
    await _saveSuica(app, 250, 900);
    final history = await ArchiveHistory(repo).load(original.card.id);
    expect(history.card!.lastReadAt, 300);
    expect(history.balanceSource!.observedAt, 250);
    expect(history.balanceText, 'JP￥900');
    expect(history.batches.map((b) => b.readAt), [200, 100]);
    await _saveSuica(app, 400, 850);
    final updated = (await repo.exportDocuments()).single;
    expect(updated.batches.map((b) => b.readAt), [400, 200, 100]);
    expect(updated.batches[1], original.batches.first);
    expect(updated.card.balanceText, 'JP￥850');
  });

  test('同批次重读前后两份备份往返合并，不完整块只展示和导出一次', () async {
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;
    await _saveSuica(app, 100, 900, truncated: true);
    final older = (await repo.exportDocuments()).single;
    await _saveSuica(app, 200, 900, truncated: true);
    final newer = (await repo.exportDocuments()).single;
    expect(newer.batches.single.id, older.batches.single.id);
    expect(newer.card.sessionDataJson, isNot(older.card.sessionDataJson));
    for (final (first, next) in [(older, newer), (newer, older)]) {
      await repo.deleteCard(newer.card.id);
      await repo.importDocuments([first]);
      await repo.importDocuments([next]);
      final merged = (await repo.exportDocuments()).single;
      expect(merged.batches, newer.batches);
      final retained = merged.retainedSummaries.single;
      expect(retained['card']['sessionDataJson'], older.card.sessionDataJson);
      final roundTrip = CardArchiveDocument.decode(merged.encode());
      await repo.importDocuments([roundTrip]);
      await repo.importDocuments([next]);
      expect((await repo.exportDocuments()).single.encode(), merged.encode());
      final history = await ArchiveHistory(repo).load(merged.card.id);
      expect(projectArchiveRecords([history]), hasLength(1));
      expect(ArchiveRecordCount.fromHistory(history).savedRecordCount, 1);
      expect(history.batches.single.id, newer.batches.single.id);
      expect(history.balanceText, 'JP￥900');

      final batch = merged.batches.single;
      for (final other in [
        batch.copyWith(id: 'independent'),
        batch.copyWith(readAt: 99),
        batch.copyWith(parseVersion: batch.parseVersion + 1),
        batch.copyWith(
          payloadJson: jsonEncode({
            ...jsonDecode(batch.payloadJson) as Map,
            'futureEvidence': 'kept',
          }),
        ),
      ]) {
        final distinct = ArchiveHistory.project(
          ArchiveRows(
            card: merged.card,
            batches: [other],
            retainedSummaries: [retained],
          ),
        );
        expect(
          distinct.batches.where((b) => b.origin == 'imported_summary'),
          hasLength(1),
        );
      }
    }
  });

  test('同批次重读后再次合并，旧摘要需要原批次凭证和自身实测时间', () async {
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;
    await _saveSuica(app, 100, 900, truncated: true);
    await _saveSuica(app, 200, 900, truncated: true);
    final previous = (await repo.exportDocuments()).single;
    await _saveSuica(app, 300, 900, truncated: true);
    await repo.importDocuments([previous]);
    final merged = (await repo.exportDocuments()).single;
    final history = await ArchiveHistory(repo).load(merged.card.id);
    expect(projectArchiveRecords([history]), hasLength(1));
    final retained = merged.retainedSummaries.single;
    final link = retained['sourceBatch'] as Map;
    final legacy = Map.of(retained)..remove('sourceBatch');
    for (final uncertain in [
      legacy,
      {
        ...retained,
        'sourceBatch': {...link, 'version': 2},
      },
      {
        ...retained,
        'sourceBatch': {...link, 'future': true},
      },
      {
        ...retained,
        'fieldObservationTimes': {
          ...retained['fieldObservationTimes'] as Map,
          'balanceFen': 199,
        },
      },
    ]) {
      final history = ArchiveHistory.project(
        ArchiveRows.fromDocument(
          merged.copyWith(retainedSummaries: [uncertain]),
        ),
      );
      expect(projectArchiveRecords([history]), hasLength(2));
    }
    // An older app stored the summary without the link. Restoring the source
    // backup again supplies the proof regardless of which one arrives first.
    final unlinked = merged.copyWith(retainedSummaries: [legacy]);
    for (final (first, next) in [(unlinked, previous), (previous, unlinked)]) {
      await repo.deleteCard(merged.card.id);
      await repo.importDocuments([first]);
      await repo.importDocuments([next]);
      await repo.importDocuments([unlinked]);
      final restored = await ArchiveHistory(repo).load(merged.card.id);
      expect(projectArchiveRecords([restored]), hasLength(1));
      expect((await repo.exportDocuments()).single.retainedSummaries, [
        retained,
      ]);
    }
    final extended = {
      ...legacy,
      'extra': {'unknown': '0012'},
    };
    await repo.importDocuments([
      merged.copyWith(retainedSummaries: [extended]),
    ]);
    final preserved = (await repo.exportDocuments()).single;
    expect(preserved.retainedSummaries, unorderedEquals([retained, extended]));
  });

  for (final local in [true, false]) {
    test('旧备份中已有的保留摘要在${local ? '本地重读' : '再次合并'}后仍只计一次', () async {
      final app = felicaArchiveApp(testDatabase());
      await app.init();
      final repo = app.cardRepository;
      await _saveSuica(app, 100, 900, truncated: true);
      final original = (await repo.exportDocuments()).single;
      await _saveSuica(app, 200, 800, truncated: true);
      await repo.importDocuments([original]);
      final saved = (await repo.exportDocuments()).single;
      final summary = Map.of(saved.retainedSummaries.single)
        ..remove('sourceBatch')
        ..['legacy'] = '0001';
      final legacy = saved.copyWith(retainedSummaries: [summary]);
      final id = saved.card.id;

      Future<void> verify() async {
        final doc = (await repo.exportDocuments()).single;
        expect(doc.batches, hasLength(2));
        final history = await ArchiveHistory(repo).load(id);
        expect(projectArchiveRecords([history]).length, 2);
        expect(ArchiveRecordCount.fromHistory(history).savedRecordCount, 2);
        final retained = doc.retainedSummaries.singleWhere(
          (s) => s['legacy'] == '0001',
        );
        expect(Map.of(retained)..remove('sourceBatch'), summary);
      }

      await repo.deleteCard(id);
      await repo.importDocuments([legacy]);
      await verify();
      if (local) {
        await _saveSuica(app, 300, 900, truncated: true);
        await verify();
        return;
      }

      await repo.deleteCard(id);
      await repo.importDocuments([original]);
      await _saveSuica(app, 400, 900, truncated: true);
      final replay = (await repo.exportDocuments()).single;
      for (final (first, next) in [(legacy, replay), (replay, legacy)]) {
        await repo.deleteCard(id);
        await repo.importDocuments([first]);
        await repo.importDocuments([next]);
        await verify();
        await repo.importDocuments([legacy]);
        await verify();
      }
      final batch = original.batches.single;
      for (final uncertain in [
        legacy.copyWith(
          batches: [
            ...legacy.batches,
            batch.copyWith(id: 'independent', readAt: 101),
          ],
        ),
        legacy.copyWith(
          batches: [
            for (final b in legacy.batches)
              if (b.id != batch.id) b,
          ],
        ),
        legacy.copyWith(
          retainedSummaries: [
            {
              ...summary,
              'sourceBatch': {'version': 2, 'unrecognized': '0012'},
            },
          ],
        ),
      ]) {
        await repo.deleteCard(id);
        await repo.importDocuments([uncertain]);
        await repo.importDocuments([replay]);
        final doc = (await repo.exportDocuments()).single;
        expect(
          doc.retainedSummaries.singleWhere((s) => s['legacy'] == '0001'),
          uncertain.retainedSummaries.single,
        );
        final history = await ArchiveHistory(repo).load(id);
        expect(projectArchiveRecords([history]).length, doc.batches.length + 1);
      }
    });
  }

  test('交替读出和漏读相同余额时，来源重读不增加部分读取批次', () async {
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await _saveSuica(app, 100, 900, truncated: true);
    await _saveSuica(app, 200, null, truncated: true);
    final first = (await repo.exportDocuments()).single;
    await _saveSuica(app, 300, 900, truncated: true);
    await _saveSuica(app, 400, null, truncated: true);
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
      {
        'payloadJson': jsonEncode({...original, 'futureEvidence': true}),
      },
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
    final restored = await ArchiveHistory(repo).load(merged.card.id);
    expect(projectArchiveRecords([restored]), hasLength(2));
    await _saveSuica(app, 500, 850, truncated: true);
    await _saveSuica(app, 600, null, truncated: true);
    final changed = (await repo.exportDocuments()).single;
    expect(changed.batches.map((b) => b.readAt), [600, 500, 200, 100]);
    expect(changed.card.balanceText, 'JP￥850');
  });

  test('余额来源更新过的摘要转入保留摘要后，不再重复展示和导出不完整块', () async {
    final app = felicaArchiveApp(testDatabase());
    await app.init();
    final repo = app.cardRepository;

    await _saveSuica(app, 100, 900, truncated: true);
    await _saveSuica(app, 300, null, truncated: true);
    await _saveSuica(app, 200, 850, truncated: true);
    final earlier = (await repo.exportDocuments()).single;
    expect(earlier.card.balanceText, 'JP￥850');
    expect(earlier.batches, hasLength(3));
    await repo.deleteCard(earlier.card.id);
    await _saveSuica(app, 400, 800, truncated: true);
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
      final a = felicaArchiveApp(testDatabase());
      final b = felicaArchiveApp(testDatabase());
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
            (summary) =>
                summary['card']['sessionDataJson'] == replay.payloadJson,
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
    final app = felicaArchiveApp(db);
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
      final app = felicaArchiveApp(testDatabase());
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

  test('Suica 恢复现场中的指纹与 IDm 冲突时保留证据，禁止覆盖另一张卡', () async {
    final db = testDatabase();
    final first = felicaArchiveApp(db);
    await first.init();
    await _complete(first, _read(), 'original', DateTime(2026, 11, 16));
    expect(await first.acceptPendingSave('original'), isTrue);
    final saved = (await first.cardRepository.exportDocuments()).single;
    final next = DateTime(2026, 11, 17);
    await _complete(
      first,
      _read(idm: '0102030405060709', balance: 1300),
      'new',
      next,
    );
    final card = first.pendingCardSave!;
    final capture = RecoveryCapture(
      readAt: next,
      pending: card,
      snapshotJson: card.sessionDataJson,
      canSave: true,
      summary: const {'cardName': 'Suica'},
      frames: const [{'kind': 'felica_frame'}],
    );
    final text = RecoveryState(
      savedAt: DateTime.now(),
      tab: 0,
      capture: capture,
      qrBytes: const [1, 2, 3],
    ).encode();
    expect(RecoveryState.decode(text).capture!.canSave, isTrue);
    first.dispose();
    final wire = jsonDecode(text);
    wire['capture']['pending']['fingerprint'] = saved.card.cardFingerprint;
    final memory = ArchiveRecovery();
    await memory.writeRecovery(jsonEncode(wire));
    final restored = felicaArchiveApp(db, memory: memory);
    await restored.init();
    final result = await restored.saveRecoveredCapture(
      conflictPolicy: ArchiveConflictPolicy.overwrite,
    );
    final after = (await restored.cardRepository.exportDocuments()).single;
    expect(after.card.balanceFen, 900);
    expect(after.batches, saved.batches);
    expect(result, ArchiveSaveResult.stale);
    expect(restored.recoveredCapture?.canSave, isFalse);
    expect(restored.recoveredCapture?.pending, isNull);
    expect(restored.recoveredCapture?.snapshotJson, card.sessionDataJson);
    expect(restored.recoveredCapture?.frames, capture.frames);
    expect(restored.qrRaw, [1, 2, 3]);
  });

  test('different IDm creates separate cards and successful empty history observes zero', () async {
    final app = felicaArchiveApp(testDatabase());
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

Future<void> _saveSuica(
  AppDependencies app,
  int ms,
  int? balance, {
  String? attempt,
  bool truncated = false,
}) async {
  final id = attempt ?? 'capture-$ms';
  await _complete(
    app,
    _read(balance: balance, truncatedBlock: truncated),
    id,
    DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
  );
  expect(await app.acceptPendingSave(id), isTrue);
}
