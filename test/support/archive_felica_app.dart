import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'test_database.dart';

/// The test owns the database and may reopen it or restore a previous session.
AppDependencies felicaArchiveApp(AppDatabase db, {ArchiveRecovery? memory}) {
  final app = AppDependencies(
    database: db,
    memoryPlatform: memory ?? ArchiveRecovery(),
    bundle: MissingTestAssets(),
    settingsStore: MemorySettingsStore(),
    logger: AppLogger(store: MemoryLogStore()),
  );
  addTearDown(() {
    if (!app.disposed) app.dispose();
  });
  return app;
}

class ArchiveRecovery implements MemoryPlatform {
  String? _text;
  @override
  void listen(Future<bool> Function(bool kill) handler) {}
  @override
  void dispose() {}
  @override
  Future<String?> readRecovery() async => _text;
  @override
  Future<void> clearRecovery() async => _text = null;
  @override
  Future<void> writeRecovery(String content) async => _text = content;
}
