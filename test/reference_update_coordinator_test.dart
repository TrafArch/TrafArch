import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';

void main() {
  test(
    'startup and manual share one round; a failed stream does not stop it',
    () async {
      final ready = Completer<void>();
      final calls = <ReferenceUpdateStream>[];
      const order = [
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.cu,
        ReferenceUpdateStream.visuals,
        ReferenceUpdateStream.busTu,
      ];
      final updates = ReferenceUpdateCoordinator((stream) async {
        calls.add(stream);
        return switch (stream) {
          ReferenceUpdateStream.tu => throw const VisualUpdateException(
            VisualUpdateFailure.gateway,
          ),
          ReferenceUpdateStream.cu => VisualUpdateResult.upToDate,
          ReferenceUpdateStream.visuals => VisualUpdateResult.updated,
          ReferenceUpdateStream.busTu => VisualUpdateResult.upToDate,
        };
      }, prepare: () => ready.future);
      addTearDown(updates.dispose);

      final startup = updates.checkAtStartup();
      final manual = updates.check();
      expect(updates.check(), same(manual));
      await Future<void>.delayed(Duration.zero);
      expect(calls, isEmpty);
      ready.complete();
      final report = await manual;
      expect(report.map((entry) => entry.message), [
        'TU：更新服务暂不可用',
        'CU：已是最新',
        '视觉库：已更新',
        '公交库：已是最新',
      ]);
      await startup;
      expect(updates.pendingAutomaticReport, same(report));
      expect(report.map((entry) => entry.status), [
        ReferenceUpdateStatus.failed,
        ReferenceUpdateStatus.upToDate,
        ReferenceUpdateStatus.updated,
        ReferenceUpdateStatus.upToDate,
      ]);
      updates.acknowledgeAutomaticReport(List.of(report));
      expect(updates.pendingAutomaticReport, same(report));
      updates.acknowledgeAutomaticReport(report);
      await updates.checkAtStartup();
      expect(updates.pendingAutomaticReport, isNull);
      expect(calls, order);
      await updates.check();
      expect(calls, [...order, ...order]);
    },
  );

  for (final displayed in [false, true]) {
    test(
      'manual visibility controls suppression of automatic result: $displayed',
      () async {
        final updates = ReferenceUpdateCoordinator(
          (_) async => VisualUpdateResult.updated,
        );
        addTearDown(updates.dispose);
        final startup = updates.checkAtStartup();
        final owner = Object();
        updates.beginManualPresentation(owner);
        final report = await updates.check();
        await startup;
        expect(updates.pendingAutomaticReport, isNull);
        updates.endManualPresentation(
          owner,
          displayed: displayed ? report : null,
        );
        expect(
          updates.pendingAutomaticReport,
          displayed ? isNull : same(report),
        );
      },
    );
  }

  test('startup stays silent unless a stream was actually updated', () async {
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream == ReferenceUpdateStream.tu) {
        throw const VisualUpdateException(VisualUpdateFailure.gateway);
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    expect(updates.pendingAutomaticReport, isNull);
  });

  test('successful TU is available while CU is still running', () async {
    final cuStarted = Completer<void>();
    final finishCu = Completer<void>();
    final installed = <ReferenceUpdateStream>{};
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        if (stream == ReferenceUpdateStream.cu) {
          cuStarted.complete();
          await finishCu.future;
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        if (stream == ReferenceUpdateStream.visuals) {
          throw const VisualUpdateException(
            VisualUpdateFailure.invalidDownload,
          );
        }
        if (stream == ReferenceUpdateStream.busTu) {
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        installed.add(stream);
        return (
          result: VisualUpdateResult.updated,
          revision: 1,
          releaseNotes: null,
        );
      },
      readCache: (stream) async => (
        revision: installed.contains(stream) ? 1 : 0,
        sha256: null,
        available:
            installed.contains(stream) ||
            stream == ReferenceUpdateStream.visuals,
      ),
    );
    addTearDown(updates.dispose);
    final startup = updates.checkAtStartup();
    await cuStarted.future;
    expect(installed, {ReferenceUpdateStream.tu});
    expect(updates.pendingAutomaticReport, isNull);
    finishCu.complete();
    await startup;
    final report = updates.pendingAutomaticReport!;
    expect(report.map((entry) => entry.available), [true, false, true, false]);
    expect(report[1].message, contains('暂无可用资料'));
    expect(report[2].message, contains('保留现有资料'));
    expect(report[3].message, '公交库：更新服务暂不可用，暂无可用资料');
  });

  test('等待展示的启动报告在手动重试后移除已恢复的失败提示，保留有效更新说明', () async {
    var startup = true;
    final notes = ReferenceReleaseNotes(summary: '调整站点名称', items: const []);
    final updates = ReferenceUpdateCoordinator.withDetails(
      (stream) async {
        if (stream == ReferenceUpdateStream.visuals ||
            startup && stream == ReferenceUpdateStream.cu) {
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        final installed = startup && stream == ReferenceUpdateStream.tu;
        return (
          result: installed
              ? VisualUpdateResult.updated
              : VisualUpdateResult.upToDate,
          revision: 7,
          releaseNotes: installed ? notes : null,
        );
      },
      readCache: (stream) async => (
        revision: 7,
        sha256: null,
        available: startup && stream == ReferenceUpdateStream.visuals,
      ),
    );
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    final original = updates.pendingAutomaticReport!;
    expect(original[1].message, contains('暂无可用资料'));
    expect(original[2].available, isTrue);
    startup = false;
    final owner = Object();
    updates.beginManualPresentation(owner);
    final manual = await updates.checkManually();
    expect(manual[1].status, ReferenceUpdateStatus.upToDate);
    updates.endManualPresentation(owner, displayed: manual);
    final pending = updates.pendingAutomaticReport!;
    expect(pending.first.releaseNotes, same(notes));
    final failures = pending.where(
      (entry) => entry.status == ReferenceUpdateStatus.failed,
    );
    expect(failures.map((entry) => entry.stream), [
      ReferenceUpdateStream.visuals,
    ]);
    expect(failures.single.available, isFalse);
    updates.acknowledgeAutomaticReport(original);
    expect(updates.pendingAutomaticReport, same(pending));
  });

  test('等待展示的启动报告不再把手动复查时已无法使用的公交库报为已更新', () async {
    var missing = false;
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      final bus = stream == ReferenceUpdateStream.busTu;
      if (bus && missing) {
        throw const VisualUpdateException(VisualUpdateFailure.gateway);
      }
      return (
        result: bus ? VisualUpdateResult.updated : VisualUpdateResult.upToDate,
        revision: 1,
        releaseNotes: null,
      );
    }, readCache: (_) async => (revision: 1, sha256: null, available: false));
    addTearDown(updates.dispose);
    await updates.checkAtStartup();
    expect(updates.pendingAutomaticReport, isNotNull);
    missing = true;
    final manual = await updates.checkManually();
    expect(manual.last.available, isFalse);
    expect(updates.pendingAutomaticReport, isNull);
  });

  test('disposing the app stops remaining streams', () async {
    final entered = Completer<void>();
    final pending = Completer<VisualUpdateResult>();
    final calls = <ReferenceUpdateStream>[];
    final updates = ReferenceUpdateCoordinator((stream) {
      calls.add(stream);
      entered.complete();
      return pending.future;
    });
    final check = updates.check();
    await entered.future;
    updates.dispose();
    pending.complete(VisualUpdateResult.upToDate);
    await check;
    expect(calls, [ReferenceUpdateStream.tu]);
  });

  test(
    'a later round cannot announce an automatic result for superseded streams',
    () async {
      final changing = {
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.visuals,
      };
      final updates = ReferenceUpdateCoordinator(
        (stream) async => changing.contains(stream)
            ? VisualUpdateResult.updated
            : VisualUpdateResult.upToDate,
      );
      addTearDown(updates.dispose);
      await updates.checkAtStartup();
      final automatic = updates.pendingAutomaticReport;
      expect(automatic, isNotNull);
      changing.clear();
      await updates.check();
      expect(updates.pendingAutomaticReport, same(automatic));
      changing.add(ReferenceUpdateStream.visuals);
      await updates.check();
      expect(updates.pendingAutomaticReport!.map((entry) => entry.stream), [
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.cu,
        ReferenceUpdateStream.busTu,
      ]);
      changing.add(ReferenceUpdateStream.tu);
      await updates.check();
      expect(updates.pendingAutomaticReport, isNull);
    },
  );
}
