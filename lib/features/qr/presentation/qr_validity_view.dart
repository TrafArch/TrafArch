import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../protocols/transit/qr/jt_t1179_qr_parser.dart';

/// Refresh the displayed window at its two boundaries, including after resume.
class QrValidityView extends StatefulWidget {
  const QrValidityView({
    super.key,
    required this.qr,
    required this.builder,
    this.now = DateTime.now,
  });
  final JtT1179QrData qr;
  final Widget Function(QrValidity) builder;
  final DateTime Function() now;

  @override
  State<QrValidityView> createState() => _QrValidityViewState();
}

class _QrValidityViewState extends State<QrValidityView>
    with WidgetsBindingObserver {
  Timer? _boundary;
  late QrValidity _validity;

  void _schedule() {
    _boundary?.cancel();
    final now = widget.now();
    _validity = widget.qr.validityAt(now);
    final next = switch (_validity) {
      QrValidity.pending => widget.qr.generationTimeUtc,
      QrValidity.valid => widget.qr.qrValidUntilUtc,
      QrValidity.expired => null,
    };
    if (next != null) {
      _boundary = Timer(next.difference(now), () => setState(_schedule));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  @override
  void didUpdateWidget(QrValidityView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(_schedule);
  }

  @override
  void dispose() {
    _boundary?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_validity);
}
