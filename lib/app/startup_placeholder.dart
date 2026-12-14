import 'dart:async';

import 'package:flutter/widgets.dart';

/// Keep the native launch surface until the consent decision and the live
/// theme are ready. Each pending stage owns exactly one deferral, even if the
/// tree is disposed before the corresponding read completes.
class StartupPlaceholder extends StatefulWidget {
  const StartupPlaceholder({super.key});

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
  void dispose() {
    // Release after finalizeTree, not during drawFrame. The next pending
    // stage, if any, has already acquired its own deferral by this point.
    scheduleMicrotask(WidgetsBinding.instance.allowFirstFrame);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
