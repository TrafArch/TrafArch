import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/pending_card_save.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';

class _SaveTrace extends QueryInterceptor {
  int documentWrites = 0;
  int transactions = 0;
  int batchRows = 0;
  bool failNextDocumentWrite = false;
  final selects = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    selects.add(statement);
    final rows = await super.runSelect(executor, statement, args);
    batchRows += rows
        .where(
          (row) => row.containsKey('read_at') && row.containsKey('payload_json'),
        )
        .length;
    return rows;
  }

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    transactions++;
    return super.beginTransaction(parent);
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.startsWith('INSERT INTO archive_documents(')) {
      documentWrites++;
      if (failNextDocumentWrite) {
        failNextDocumentWrite = false;
        throw StateError('simulated storage failure');
      }
    }
    return super.runCustom(executor, statement, args);
  }
}

PendingCardSave _read(String id, int balance) => PendingCardSave(
  pendingSaveId: id,
  readAt: DateTime.fromMillisecondsSinceEpoch(balance),
  fingerprint: 'test:commuter-card',
  identity: const CardArchiveIdentity(cardType: 'test'),
  balanceFen: balance,
  currencyCode: 'CNY',
);

void main() {
  late _SaveTrace trace;
  late AppDatabase db;
  late CardRepository repository;

  ArchiveController controller() {
    final archive = ArchiveController(repository);
    addTearDown(archive.dispose);
    return archive;
  }

  setUp(() async {
    trace = _SaveTrace();
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory().interceptWith(trace),
        closeStreamsSynchronously: true,
      ),
    );
    addTearDown(db.close);
    repository = CardRepository(db);
    await db.customSelect('SELECT 1').get();
    trace.transactions = 0;
  });

  test(
    'each full automatic read commits one complete archive document',
    () async {
      final archive = controller();
      for (final balance in [100, 200]) {
        trace.documentWrites = 0;
        trace.transactions = 0;
        archive.pending = _read('auto-$balance', balance);
        await archive.autoSave();
        expect(archive.pending, isNull);
        expect(
          trace.documentWrites,
          1,
          reason: 'complete JSON writes for $balance',
        );
        expect(trace.transactions, 1, reason: 'transactions for $balance');
      }
      final document = (await repository.exportDocuments()).single;
      expect(document.card.balanceFen, 200);
      expect(document.batches, hasLength(2));
    },
  );

  test('时间相同的等价读取复用原批次及摘要，之后保存不补造旧批次', () async {
    final archive = controller();
    Future<void> save(String attempt, int amount) async {
      archive.pending = PendingCardSave(
        pendingSaveId: attempt,
        readAt: DateTime.fromMillisecondsSinceEpoch(100),
        fingerprint: 'test:shared-clock',
        identity: const CardArchiveIdentity(cardType: 'test'),
        balanceFen: amount,
        currencyCode: 'CNY',
        sessionDataJson: CardSessionSnapshot(
          extensions: {'captureAttemptId': attempt},
        ).encode(),
      );
      expect(await archive.accept(attempt), isTrue);
    }

    await save('original', 300);
    final original = (await repository.exportDocuments()).single;
    final batch = original.batches.single;
    await save('retry', 300);
    final saved = (await repository.exportDocuments()).single;
    expect(archive.committedBatchFor('retry'), batch.id);
    expect(saved.batches, [batch]);
    final history = await ArchiveHistory(repository).load(saved.card.id);
    expect(history.batches.length, 1);
    expect(saved.card.sessionDataJson, batch.payloadJson);
    expect(history.balanceSource!.batchId, batch.id);
    await save('different', 250);
    final changed = (await repository.exportDocuments()).single;
    expect(changed.batches, hasLength(2));
    expect(changed.batches, contains(batch));
    expect(changed.card.balanceFen, 250);
    expect(changed.card.sessionDataJson, contains('different'));
  });

  test('旧卡完整重读复用已核验的流水，匹配前不重复搬运历史批次', () async {
    final archive = controller();
    for (final balance in [100, 200, 300]) {
      archive.pending = _read('auto-$balance', balance);
      await archive.autoSave();
    }
    final before = (await repository.exportDocuments()).single;
    expect(before.batches, hasLength(3));
    trace.batchRows = 0;
    archive.pending = _read('repeat', 300);
    expect(await archive.accept('repeat'), isTrue);
    // One pass to verify ownership and find a replay, one after the write
    // to materialize the final document. A third pass needlessly copies JSON.
    expect(trace.batchRows, lessThanOrEqualTo(6));
    final after = (await repository.exportDocuments()).single;
    expect(after.batches, before.batches);
    expect(archive.committedBatchFor('repeat'), before.batches.first.id);
  });

  test('concurrent skip decisions insert only the winning capture', () async {
    final first = controller()..pending = _read('first', 100);
    final second = controller()..pending = _read('second', 200);
    await Future.wait([
      first.autoSave(policy: ArchiveConflictPolicy.skip),
      second.autoSave(policy: ArchiveConflictPolicy.skip),
    ]);
    final document = (await repository.exportDocuments()).single;
    expect(document.batches, hasLength(1));
    final notices = [first.autoSaveNotice, second.autoSaveNotice];
    expect(notices.where((notice) => notice!.startsWith('已跳过')), hasLength(1));
  });

  test(
    'the save dialog checks the fingerprint without fetching capture JSON',
    () async {
      final archive = controller()..pending = _read('first', 100);
      await archive.autoSave();
      trace.selects.clear();
      expect(await archive.cardExists('test:commuter-card'), isTrue);
      final query = trace.selects.single.toLowerCase();
      expect(query, startsWith('select 1 from saved_cards'));
      expect(query, contains('card_fingerprint'));
      expect(await archive.cardExists('test:other-card'), isFalse);
    },
  );

  test('a named capture rolls back and can be retried as one write', () async {
    final archive = controller()..pending = _read('named', 100);
    trace.failNextDocumentWrite = true;
    final events = <String>[];
    Future<ArchiveSaveResult> save() => archive.savePending(
      'named',
      initialCustomName: '  通勤  ',
      onClaim: () => events.add('claim'),
      onCommitted: () {
        events.add('committed');
        throw StateError('cleanup unavailable');
      },
    );
    final first = save();
    final draining = archive.finishWrites();
    expect(await first, ArchiveSaveResult.failed);
    await draining;
    expect(events, ['claim']);
    expect(archive.pending?.pendingSaveId, 'named');
    expect(await repository.getAllCards(), isEmpty);
    trace.transactions = trace.documentWrites = 0;
    expect(await save(), ArchiveSaveResult.created);
    expect(events, ['claim', 'claim', 'committed']);
    expect(archive.pending, isNull);
    expect(trace.transactions, 1);
    expect(trace.documentWrites, 1);
    expect((await repository.exportDocuments()).single.card.customName, '通勤');

    archive.pending = _read('repeat', 200);
    expect(
      await archive.savePending('repeat', initialCustomName: '第二个名字'),
      ArchiveSaveResult.updated,
    );
    final document = (await repository.exportDocuments()).single;
    expect(document.card.customName, '通勤');
    expect(document.card.balanceFen, 200);
  });

  test('a late balance also checks matching retained import summaries before linking its source', () async {
    final archive = controller();
    final card = _read('late', 200);
    archive.pending = PendingCardSave(
      pendingSaveId: 'partial',
      readAt: DateTime.fromMillisecondsSinceEpoch(300),
      fingerprint: card.fingerprint,
      identity: card.identity,
      sessionDataJson: const CardSessionSnapshot().encode(),
    );
    expect(await archive.accept('partial'), isTrue);
    final base = (await repository.exportDocuments()).single;
    final imported = {
      'format': 'trafarch.card-summary',
      'version': 1,
      'card': {
        ...base.card.toJson(),
        'lastReadAt': 200,
        'balanceFen': 200,
        'currencyCode': 'CNY',
        'sessionDataJson': const CardSessionSnapshot(
          context: ArchiveContext(observedFields: {'balanceFen': true}),
          extensions: {
            'captureAttemptId': 'late',
            'observations': {'balanceFen': 200, 'currencyCode': 'CNY'},
          },
        ).encode(),
      },
      'fieldObservationTimes': {'balanceFen': 200},
    };
    await repository.importDocuments([
      base.copyWith(retainedSummaries: [imported]),
    ]);
    archive.pending = PendingCardSave(
      pendingSaveId: 'late',
      readAt: card.readAt,
      fingerprint: card.fingerprint,
      identity: card.identity,
      balanceFen: 200,
      currencyCode: 'CNY',
      sessionDataJson: const CardSessionSnapshot(
        extensions: {'captureAttemptId': 'late'},
      ).encode(),
    );
    trace.documentWrites = 0;
    expect(await archive.accept('late'), isTrue);
    expect(trace.documentWrites, 1);
    final document = (await repository.exportDocuments()).single;
    final envelope = CardSessionSnapshot.decode(
      document.card.sessionDataJson!,
    )!;
    expect(document.card.lastReadAt, 300);
    expect(document.card.balanceFen, 200);
    expect(document.retainedSummaries.single, imported);
    expect(envelope.extensions.containsKey('retainedBalanceSource'), isFalse);
  });

  test('direct saveIdentity callers receive storage errors and retain the previous document', () async {
    final first = _read('first', 100);
    Future<void> save(int balance) => repository.saveIdentity(
      fingerprint: first.fingerprint,
      identity: first.identity,
      balanceFen: balance,
    );
    await save(100);
    final previous = (await repository.exportDocuments()).single.encode();
    trace.failNextDocumentWrite = true;
    await expectLater(save(200), throwsStateError);
    expect((await repository.getAllCards()).single.balanceFen, 100);
    expect((await repository.exportDocuments()).single.encode(), previous);
  });
}
