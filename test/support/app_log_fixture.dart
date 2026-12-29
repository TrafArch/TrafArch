import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';

AppLogger recordingLogger([LogStore? store]) {
  final logger = AppLogger(store: store ?? MemoryLogStore())..enabled = true;
  addTearDown(logger.close);
  return logger;
}

Map exportedGroup(List<Map> groups, String category) =>
    groups.singleWhere((g) => g['category'] == category);
