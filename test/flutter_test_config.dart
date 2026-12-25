import 'dart:async';

import 'package:transit_card_analyzer/gallery/gallery_feedback.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  GalleryFeedbackHost.debugAnimateCountdown = false;
  await testMain();
}
