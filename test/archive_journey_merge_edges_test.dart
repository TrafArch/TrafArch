import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_journey_merge.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_partial_capture_merge.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_card_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

void main() {
  test('独立行程和部分重读只按对应证据找候选，保留所有来源', () {
    final fixture = _MergeFixture();
    final captures = <ArchiveJourney>[];
    final observations = <ArchiveJourneyEntry, ArchiveTransactionObservation>{};
    for (var i = 0; i < 128; i++) {
      final ride = fixture.completed(
        'complete-$i',
        entry: 'in-$i',
        exit: 'out-$i',
      );
      final partial = fixture.exitOnly('extra-$i', i.isEven ? {'out-$i'} : {});
      captures.addAll([ride, partial]);
      for (final event in [...ride.events, ...partial.events]) {
        final key = '${event.role.name}-$i';
        observations[event.payload] = ArchiveTransactionObservation(
          sources: [
            ArchiveRecordSource(event.sourceIds.single, 'trips[0]', 20, null),
          ],
          occurrenceIdentity: key,
          identity: key,
          balanceFen: null,
          balanceIsRecorded: false,
          hasWalletMirror: false,
        );
      }
    }
    final operationKeys = _CountedLookups(fixture.keys);
    final transactions = _CountedLookups(observations);
    final merged = mergeArchiveJourneys(
      captures,
      operationKeys,
      transactionObservations: transactions,
    );
    expect(merged, hasLength(128));
    for (final journey in merged) {
      expect(journey.state, JourneyState.completed);
      final sources = journey.events.map((event) => event.sourceIds.single);
      final suffix = sources.first.split('-').last;
      expect(sources, [
        'complete-$suffix',
        'complete-$suffix',
        'extra-$suffix',
      ]);
    }
    // Count evidence reads rather than setting a device-dependent time limit.
    expect(operationKeys.reads, lessThan(fixture.keys.length * 12));
    expect(transactions.reads, lessThan(observations.length * 12));
  });

  test('同一操作有多个别名时按原始批次顺序合并，再沿别名传递', () {
    final fixture = _MergeFixture();
    final merged = fixture.merge([
      fixture.exitOnly('a', {'z', 'x'}),
      fixture.exitOnly('b', {'x', 'y'}),
      fixture.exitOnly('c', {'z'}),
      fixture.exitOnly('d', {'y'}),
    ]);
    expect(merged.single.events.map((event) => event.sourceIds.single), [
      'a',
      'b',
      'c',
      'd',
    ]);
  });

  test('一个旧余额冲突不能把八次相同出站观察放大为八张重复卡', () {
    for (final conflictFirst in [false, true]) {
      final fixture = _MergeFixture();
      final repeated = [
        for (var i = 0; i < 8; i++)
          fixture.exitOnly('matching-read-$i', {
            'same-raw-exit',
          }, balance: '¥ 12.90'),
      ];
      final conflict = fixture.exitOnly('old-conflicting-balance', {
        'same-raw-exit',
      }, balance: '¥ 17.40');

      final merged = fixture.merge([
        if (conflictFirst) conflict,
        ...repeated,
        if (!conflictFirst) conflict,
      ]);

      expect(merged, hasLength(2));
      expect(
        merged.singleWhere((j) => j.balanceAfterText == '¥ 12.90').events,
        hasLength(8),
      );
      expect(
        merged.singleWhere((j) => j.balanceAfterText == '¥ 17.40').events,
        hasLength(1),
      );
      expect(merged.expand((journey) => journey.events), hasLength(9));
    }
  });

  test('冲突组的未知观察不选边且不阻止两个已知版本各自折叠重复', () {
    final fixture = _MergeFixture();
    final captures = [
      for (var i = 0; i < 4; i++) ...[
        fixture.completed(
          'first-version-$i',
          entry: 'same-entry',
          exit: 'same-exit',
          balance: '¥ 12.90',
        ),
        fixture.completed(
          'second-version-$i',
          entry: 'same-entry',
          exit: 'same-exit',
          balance: '¥ 17.40',
        ),
      ],
      fixture.completed(
        'unknown-version',
        entry: 'same-entry',
        exit: 'same-exit',
      ),
    ];

    final merged = fixture.merge(captures);

    expect(merged, hasLength(3));
    expect(merged.map((j) => j.balanceAfterText).toSet(), {
      '¥ 12.90',
      '¥ 17.40',
      null,
    });
    expect(
      merged
          .where((j) => j.balanceAfterText != null)
          .map((j) => j.events.length),
      everyElement(8),
    );
    expect(
      merged.singleWhere((j) => j.balanceAfterText == null).events,
      hasLength(2),
    );
    expect(merged.expand((journey) => journey.events), hasLength(18));
  });

  test('冲突的未知桥接被分离后不同操作仍不能仅凭相同金额折叠', () {
    final fixture = _MergeFixture();
    final first = fixture.exitOnly('first-operation', {
      'first-exit',
    }, balance: '¥ 12.90');
    final bridge = fixture.exitOnly('unknown-bridge', {
      'first-exit',
      'second-exit',
    });
    final second = fixture.exitOnly('second-operation', {
      'second-exit',
    }, balance: '¥ 12.90');
    final conflict = fixture.exitOnly('conflicting-version', {
      'first-exit',
    }, balance: '¥ 17.40');

    final merged = fixture.merge([first, bridge, second, conflict]);

    expect(merged, hasLength(4));
    expect(merged.map((j) => j.events.length), everyElement(1));
  });

  test('两个结构候选不能先按余额过滤成唯一候选再吸收缺失进站的观察', () {
    final fixture = _MergeFixture();
    final first = fixture.completed(
      'complete-first',
      entry: 'entry-first',
      exit: 'shared-exit',
      balance: '¥ 97.00',
    );
    final second = fixture.completed(
      'complete-second',
      entry: 'entry-second',
      exit: 'shared-exit',
      balance: '¥ 96.00',
    );
    final exitOnly = fixture.exitOnly('partial', {
      'shared-exit',
    }, balance: '¥ 97.00');

    final merged = fixture.merge([first, second, exitOnly]);

    expect(merged, hasLength(3));
    expect(
      merged.where((journey) => journey.state == JourneyState.incomplete),
      hasLength(1),
    );
    expect(
      merged
          .where((journey) => journey.state == JourneyState.completed)
          .map((journey) => journey.events.length),
      everyElement(2),
    );
    expect(merged.expand((journey) => journey.events), hasLength(5));
  });

  test('未知余额的传递关联不能隐藏两端已知余额冲突', () {
    final fixture = _MergeFixture();
    final first = fixture.completed(
      'confirmed-first',
      entry: 'entry-first',
      exit: 'exit-first',
      balance: '¥ 97.00',
    );
    final bridge = fixture.completedWithAliases(
      batch: 'unknown-bridge',
      entryKeys: {'entry-first', 'entry-second'},
      exitKeys: {'exit-first', 'exit-second'},
    );
    final second = fixture.completed(
      'confirmed-second',
      entry: 'entry-second',
      exit: 'exit-second',
      balance: '¥ 96.00',
    );

    final merged = fixture.merge([first, bridge, second]);

    expect(merged, hasLength(3));
    expect(merged.map((journey) => journey.balanceAfterText).toSet(), {
      '¥ 97.00',
      null,
      '¥ 96.00',
    });
    expect(merged.map((journey) => journey.events.length), everyElement(2));
    expect(merged.expand((journey) => journey.events), hasLength(6));
  });

  test('同批次重复进站候选不能拆成单例后逐个并入另一批次的完成行程', () {
    final fixture = _MergeFixture();
    final complete = fixture.completed(
      'complete',
      entry: 'shared-entry',
      exit: 'known-exit',
    );
    final duplicateOne = fixture.entryOnly('ambiguous-capture', {
      'shared-entry',
    });
    final duplicateTwo = fixture.entryOnly('ambiguous-capture', {
      'shared-entry',
    });

    final merged = fixture.merge([complete, duplicateOne, duplicateTwo]);

    expect(merged, hasLength(3));
    expect(
      merged.where((journey) => journey.state == JourneyState.inProgress),
      hasLength(2),
    );
    expect(
      merged
          .singleWhere((journey) => journey.state == JourneyState.completed)
          .events,
      hasLength(2),
    );
    expect(merged.expand((journey) => journey.events), hasLength(4));
  });

  test('含同批次多义证据的完成候选仍参与结构候选计数', () {
    final fixture = _MergeFixture();
    final ambiguousFirst = fixture.completed(
      'ambiguous-completed-capture',
      entry: 'shared-entry',
      exit: 'first-exit',
    );
    final ambiguousSecond = fixture.completed(
      'ambiguous-completed-capture',
      entry: 'shared-entry',
      exit: 'second-exit',
    );
    final clean = fixture.completed(
      'clean-completed-capture',
      entry: 'shared-entry',
      exit: 'third-exit',
    );
    final pending = fixture.entryOnly('partial-capture', {'shared-entry'});

    final merged = fixture.merge([
      ambiguousFirst,
      ambiguousSecond,
      clean,
      pending,
    ]);

    expect(merged, hasLength(4));
    expect(
      merged.where((journey) => journey.state == JourneyState.inProgress),
      hasLength(1),
    );
    expect(
      merged
          .where((journey) => journey.state == JourneyState.completed)
          .map((journey) => journey.events.length),
      everyElement(2),
    );
    expect(merged.expand((journey) => journey.events), hasLength(7));
  });

  test('完成行程的未知余额不能按吸收顺序选取两个冲突余额中的一个', () {
    final fixture = _MergeFixture();
    final complete = fixture.completed(
      'complete-with-unknown-balance',
      entry: 'known-entry',
      exit: 'shared-exit',
    );
    final first = fixture.exitOnly('first-confirmed-exit', {
      'shared-exit',
    }, balance: '¥ 97.00');
    final second = fixture.exitOnly('second-confirmed-exit', {
      'shared-exit',
    }, balance: '¥ 96.00');

    final merged = fixture.merge([complete, first, second]);

    expect(merged, hasLength(3));
    expect(
      merged
          .singleWhere((journey) => journey.state == JourneyState.completed)
          .balanceAfterText,
      isNull,
    );
    expect(
      merged
          .where((journey) => journey.state == JourneyState.incomplete)
          .map((journey) => journey.balanceAfterText)
          .toSet(),
      {'¥ 97.00', '¥ 96.00'},
    );
    expect(merged.expand((journey) => journey.events), hasLength(4));
  });
}

/// These journeys have already been paired inside distinct original captures.
/// Literal operation witnesses isolate the later display merge from parsing.
class _CountedLookups<K, V> extends MapView<K, V> {
  _CountedLookups(super.map);

  int reads = 0;

  @override
  V? operator [](Object? key) {
    reads++;
    return super[key];
  }
}

class _MergeFixture {
  final keys = <ArchiveJourneyEntry, Set<String>>{};

  List<ArchiveJourney> merge(List<ArchiveJourney> captures) =>
      mergeArchiveJourneys(captures, keys);

  ArchiveJourney completed(
    String batch, {
    required String entry,
    required String exit,
    String? balance,
  }) => completedWithAliases(
    batch: batch,
    entryKeys: {entry},
    exitKeys: {exit},
    balance: balance,
  );

  ArchiveJourney completedWithAliases({
    required String batch,
    required Set<String> entryKeys,
    required Set<String> exitKeys,
    String? balance,
  }) {
    final entry = _event(batch, JourneyEventRole.entry, entryKeys);
    final exit = _event(batch, JourneyEventRole.exit, exitKeys);
    return JourneyPresentation(
      events: [entry, exit],
      mode: TripModeFilter.rail,
      state: JourneyState.completed,
      start: entry.endpoint,
      end: exit.endpoint,
      duration: const Duration(minutes: 30),
      amountText: '-¥ 3.00',
      balanceAfterText: balance,
    );
  }

  ArchiveJourney entryOnly(String batch, Set<String> keys) {
    final entry = _event(batch, JourneyEventRole.entry, keys);
    return JourneyPresentation(
      events: [entry],
      mode: TripModeFilter.rail,
      state: JourneyState.inProgress,
      start: entry.endpoint,
    );
  }

  ArchiveJourney exitOnly(String batch, Set<String> keys, {String? balance}) {
    final exit = _event(batch, JourneyEventRole.exit, keys);
    return JourneyPresentation(
      events: [exit],
      mode: TripModeFilter.rail,
      state: JourneyState.incomplete,
      end: exit.endpoint,
      amountText: '-¥ 3.00',
      balanceAfterText: balance,
    );
  }

  JourneyEvent<ArchiveJourneyEntry> _event(
    String batch,
    JourneyEventRole role,
    Set<String> operationKeys,
  ) {
    final time = DateTime.utc(
      2026,
      10,
      31,
      14,
      role == JourneyEventRole.entry ? 0 : 30,
    );
    final entry = TripCardPresentation<ArchiveRecordKind>(
      info: TripEntryInfo(
        sourceLabel: '0x18 交易明细',
        title: '$batch ${role.name}',
        isConsume: true,
      ),
      source: ArchiveRecordKind.transaction,
      mode: TripModeFilter.rail,
      dateText: '2026-10-31',
      remote: false,
    );
    keys[entry] = operationKeys;
    return JourneyEvent(
      payload: entry,
      mode: TripModeFilter.rail,
      role: role,
      endpoint: JourneyEndpoint(time: time),
      scopeKey: 'same-captured-wallet-clock',
      sourceIds: {batch},
      cityCode: '1000',
      evidenceSource: JourneyEvidenceSource.transaction,
    );
  }
}
