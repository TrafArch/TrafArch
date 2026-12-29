import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';

/// Installed packages and runtime copies must stay in the current test's directory.
void setSupportPath(Future<String?> Function(MethodCall)? lookup) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, lookup);
}

void useTemporarySupport(String prefix) {
  final temp = Directory.systemTemp.createTempSync(prefix);
  setSupportPath((_) async => temp.path);
  addTearDown(() {
    setSupportPath(null);
    temp.deleteSync(recursive: true);
  });
}

ReferenceDataController testReferences([AssetBundle? assets]) {
  final controller = ReferenceDataController(assets ?? rootBundle);
  addTearDown(controller.dispose);
  return controller;
}

String fixtureHash(List<int> bytes) => sha256.convert(bytes).toString();

void expectActive(
  ({int revision, String? sha256}) actual,
  int revision,
  String? digest,
) {
  expect(actual, (revision: revision, sha256: digest));
}

void expectCached(
  CachedReferenceRevision actual,
  int revision,
  String? digest, {
  required bool available,
}) {
  expect(actual, (revision: revision, sha256: digest, available: available));
}

Future<void> installFixture(
  ActivateVisualRevision install,
  int revision,
  Uint8List bytes, {
  String? digest,
}) => install(
  revision: revision,
  sha256: digest ?? fixtureHash(bytes),
  sqliteBytes: bytes,
);

Future<void> installStations(
  ReferenceDataController controller,
  String protocol,
  int revision,
  Uint8List bytes, {
  String? digest,
}) => controller.activateVisualReference(
  protocol,
  revision: revision,
  sha256: digest ?? fixtureHash(bytes),
  sqliteBytes: bytes,
);

/// Edit only the test's disposable SQLite copy, closing it before any reread.
void editFixtureSql(File copy, String statement) {
  final db = sqlite3.open(copy.path);
  try {
    db.execute(statement);
  } finally {
    db.close();
  }
}

/// Pass through metadata unchanged. Subclasses control reads and race windows.
abstract class ObservedFixtureFile extends Fake implements File {
  ObservedFixtureFile(this.file);
  final File file;

  @override
  String get path => file.path;
  @override
  Directory get parent => file.parent;
  @override
  File get absolute => file.absolute;
  @override
  Uri get uri => file.uri;
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<int> length() => file.length();
  @override
  Future<FileStat> stat() => file.stat();
}
