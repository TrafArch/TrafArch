import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// Redirect the platform cache lookup to a directory owned by this test.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Cache extends PathProviderPlatform {
  _Cache(this.root, this.beforeSupport);
  final Directory root;
  final Future<void> Function()? beforeSupport;

  @override
  Future<String?> getTemporaryPath() async => root.path;

  @override
  Future<String?> getApplicationSupportPath() async {
    if (beforeSupport != null) await beforeSupport!();
    return root.path;
  }
}

Directory pickedImageCache({Future<void> Function()? beforeSupport}) {
  final previous = PathProviderPlatform.instance;
  final root = Directory.systemTemp.createTempSync('trafarch-picker-test-');
  PathProviderPlatform.instance = _Cache(root, beforeSupport);
  addTearDown(() {
    PathProviderPlatform.instance = previous;
    root.deleteSync(recursive: true);
  });
  return Directory.fromUri(root.uri.resolve('qr_picked/'))..createSync();
}
