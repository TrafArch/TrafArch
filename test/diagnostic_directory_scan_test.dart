import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';

// Count actual enumerations, including any re-scans of an already resolved path.
class _ObservedDirectory extends Fake implements Directory {
  _ObservedDirectory(this.directory);

  final Directory directory;
  int scans = 0;

  Future<T> observe<T>(Future<T> Function() action) => IOOverrides.runZoned(
    action,
    createDirectory: (path) {
      expect(path, directory.path);
      return this;
    },
  );

  @override
  Future<bool> exists() => directory.exists();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    expect(followLinks, isFalse);
    scans++;
    return directory.list(recursive: recursive, followLinks: followLinks);
  }
}

class _UnavailableLogStore extends FileLogStore {
  _UnavailableLogStore(Directory dir) : super(directory: () async => dir);

  @override
  Future<LogSnapshot> readWithIntegrity(String id) async =>
      throw const FileSystemException('cannot read');

  @override
  Future<void> delete(String id) async =>
      throw const FileSystemException('cannot delete');
}

String _line(int day, int sequence) {
  final event = DiagnosticEvent(
    sessionId: 'scan-$day',
    sequence: sequence,
    at: DateTime.utc(2026, 12, day),
    elapsedMicros: sequence,
    type: sequence == 0 ? 'session_start' : 'session_end',
    level: DiagnosticSeverity.info,
    data: sequence == 0 ? {'kind': 'scan'} : {'outcome': 'success'},
  );
  return '${jsonEncode(event.toJson())}\n';
}

void main() {
  late Directory dir;
  late Directory root;
  late _ObservedDirectory observed;
  late FileLogStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('trafarch-log-scan-');
    addTearDown(() => dir.delete(recursive: true));
    root = await Directory('${dir.path}/trafarch_diagnostics_v1').create();
    observed = _ObservedDirectory(root);
    store = FileLogStore(directory: () async => dir);
  });

  test('30 个会话只扫描一次目录，按分段序号合并并按会话时间倒序', () async {
    for (var day = 1; day <= 30; day++) {
      await File('${root.path}/scan-$day.000001.jsonl')
          .writeAsString(_line(day, 1));
      await File('${root.path}/scan-$day.000000.jsonl')
          .writeAsString(_line(day, 0));
    }
    final logger = AppLogger(store: store);
    addTearDown(logger.close);

    final sessions = await observed.observe(() => logger.readSessions());
    expect(sessions.map((s) => s.id), [
      for (var day = 30; day > 0; day--) 'scan-$day',
    ]);
    expect(sessions.every((s) => !s.incomplete), isTrue);
    expect(sessions.first.raw, _line(30, 0) + _line(30, 1));
    expect(observed.scans, 1);

    await File('${root.path}/scan-1.000001.jsonl').delete();
    final selected = await observed.observe(
      () => logger.readSessions(ids: {'scan-1'}),
    );
    expect(selected.single.raw, _line(1, 0));
    expect(selected.single.incomplete, isTrue);
    expect(observed.scans, 2);
  });

  test('启动清理多组分段只扫描一次，按最新分段判定保留且忽略无关文件', () async {
    for (var day = 1; day <= 4; day++) {
      for (var part = 0; part <= 1; part++) {
        final file = File('${root.path}/scan-$day.00000$part.jsonl');
        await file.writeAsString(_line(day, part));
        await file.setLastModified(
          DateTime.utc(2026, 12, day == 1 && part == 1 ? 20 : day),
        );
      }
    }
    final unrelated = await File('${root.path}/scan-2.000000.jsonl.bak')
        .create();
    final logger = AppLogger(
      store: store,
      now: () => DateTime.utc(2026, 12, 21),
    );
    addTearDown(logger.close);
    final removed = <String>[];
    final subscription = logger.prunedSessions.listen(removed.add);
    addTearDown(subscription.cancel);

    await observed.observe(logger.prune);
    await Future<void>.delayed(Duration.zero);
    expect(removed, ['scan-2', 'scan-3', 'scan-4']);
    expect(await unrelated.exists(), isTrue);
    expect((await store.entries()).single.id, 'scan-1');
    expect(await store.read('scan-1'), _line(1, 0) + _line(1, 1));
    expect(observed.scans, 1);
  });

  test('复用分段不绕过自定义存储的读取失败和删除失败', () async {
    final file = await File('${root.path}/scan-1.000000.jsonl')
        .writeAsString(_line(1, 0));
    final logger = AppLogger(store: _UnavailableLogStore(dir), maxSessions: 0);
    addTearDown(logger.close);
    final results = <DiagnosticCleanup>[];
    final subscription = logger.cleanupResults.listen(results.add);
    addTearDown(subscription.cancel);

    final session = (await logger.readSessions(includeUnreadable: true)).single;
    expect(session.readFailed, isTrue);
    expect(session.bytes, await file.length());
    expect(session.modifiedAt, await file.lastModified());
    expect(session.hasExportContent, isFalse);
    await expectLater(
      logger.readSessions(),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(logger.prune(), throwsA(isA<FileSystemException>()));
    await Future<void>.delayed(Duration.zero);
    expect(results, [(id: 'scan-1', deleted: false)]);
    expect(await file.exists(), isTrue);
  });
}
