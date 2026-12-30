import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../shared/presentation/system_bars.dart';

/// A post-frame callback alone can run while the splash is still covering
/// the app. Wait for submission without requesting extra frames while blocked.
Future<void> waitForStartupFrame(bool Function() active) {
  final binding = WidgetsBinding.instance;
  final ready = Completer<void>();
  void check(Duration _) {
    if (active() && !binding.sendFramesToEngine) {
      binding.addPostFrameCallback(check);
    } else {
      ready.complete();
    }
  }

  binding.addPostFrameCallback(check);
  return ready.future;
}

/// Keep the native launch surface until the consent decision and the live
/// theme are ready. Each pending stage owns exactly one deferral, even if the
/// tree is disposed before the corresponding read completes.
class StartupPlaceholder extends StatefulWidget {
  const StartupPlaceholder({super.key, this.background});

  /// After a fresh consent the system splash has already gone away.
  final Color? background;

  @override
  State<StartupPlaceholder> createState() => _StartupPlaceholderState();
}

class _StartupPlaceholderState extends State<StartupPlaceholder> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.deferFirstFrame();
  }

  @override
  void activate() {
    super.activate();
    WidgetsBinding.instance.deferFirstFrame();
  }

  @override
  void deactivate() {
    // Replacement happens during build, before the decision to submit this
    // frame. Another placeholder can still acquire its own deferral. Waiting
    // for dispose would miss the first fully painted home or consent frame.
    WidgetsBinding.instance.allowFirstFrame();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.background;
    if (background == null) return const SizedBox.shrink();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: gallerySystemBars(background),
      child: ColoredBox(color: background, child: const SizedBox.expand()),
    );
  }
}
