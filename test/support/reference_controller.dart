import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';

/// Call from setUpAll. Each suite gets an isolated location before its bundle
/// is created. Register cleanup as each resource becomes available.
Future<ReferenceDataController> openTestReference(
  String prefix,
  AssetBundle Function() createBundle,
) async {
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final directory = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() => directory.deleteSync(recursive: true));
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  final reference = ReferenceDataController(createBundle());
  addTearDown(reference.dispose);
  await reference.initialize();
  return reference;
}
