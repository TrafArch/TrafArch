import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _withoutStationFixtures = Object();
const _stationFixtures = <String>{
  'assets/data/reference_manifest.json',
  'assets/data/TrafArch_Database_TU.sqlite',
  'assets/data/TrafArch_Database_CU.sqlite',
};

/// Regression tests that exercise a fresh production install must bypass the
/// legacy reference source fixtures and use the real Flutter asset bundle.
Future<T> withoutStationFixtures<T>(Future<T> Function() body) async {
  for (final asset in _stationFixtures) {
    rootBundle.evict(asset);
  }
  try {
    return await runZoned(body, zoneValues: {_withoutStationFixtures: true});
  } finally {
    for (final asset in _stationFixtures) {
      rootBundle.evict(asset);
    }
  }
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final fixtureBytes = <String, ByteData>{};
  final originalHandler = messenger.allMessagesHandler;
  void installStationFixtures() {
    messenger.allMessagesHandler = (channel, handler, message) {
      if (channel == 'flutter/assets' &&
          message != null &&
          Zone.current[_withoutStationFixtures] != true) {
        final asset = utf8.decode(Uint8List.sublistView(message));
        if (_stationFixtures.contains(asset)) {
          return Future.value(
            fixtureBytes.putIfAbsent(
              asset,
              () => ByteData.sublistView(File(asset).readAsBytesSync()),
            ),
          );
        }
      }
      return originalHandler != null
          ? originalHandler(channel, handler, message)
          : handler != null
          ? handler(message)
          : messenger.delegate.send(channel, message);
    };
  }

  setUpAll(installStationFixtures);
  setUp(installStationFixtures);
  await testMain();
}
