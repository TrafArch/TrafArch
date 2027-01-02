part of 'gallery_app.dart';

const _letterScrim = Color(0x47253E49);
const _letterScrimDark = Color(0x99000000);

class _LetterPalette {
  const _LetterPalette({
    required this.paper,
    required this.ink,
    required this.muted,
    required this.title,
    required this.seal,
    required this.rule,
    required this.handle,
    required this.signature,
  });

  factory _LetterPalette.of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  static const light = _LetterPalette(
    paper: Color(0xFFF8F4EA),
    ink: Color(0xFF3B3832),
    muted: Color(0xFF6F685C),
    title: Color(0xFF2F2D28),
    seal: Color(0xFFC44E4D),
    rule: Color(0x337A6A52),
    handle: Color(0xFFD8CDBB),
    signature: Color(0xFF4A4640),
  );

  static const dark = _LetterPalette(
    paper: Color(0xFF2A2722),
    ink: Color(0xFFE8E0D2),
    muted: Color(0xFFB7AFA2),
    title: Color(0xFFF3EBDD),
    seal: Color(0xFFE08A86),
    rule: Color(0x33E8E0D2),
    handle: Color(0xFF5C564C),
    signature: Color(0xFFD9D0C2),
  );

  final Color paper, ink, muted, title, seal, rule, handle, signature;
}

class _AnnualLetterHost extends StatefulWidget {
  const _AnnualLetterHost({
    required this.year,
    required this.snapshot,
    required this.reduceMotion,
    required this.blocked,
    required this.child,
  });

  final int year;
  final AnnualLetterSnapshot snapshot;
  final bool reduceMotion;
  final bool blocked;
  final Widget child;

  @override
  State<_AnnualLetterHost> createState() => _AnnualLetterHostState();
}

class _AnnualLetterHostState extends State<_AnnualLetterHost> {
  (int, int)? _celebrationRevision;

  _GalleryViewState get _view =>
      context.findAncestorStateOfType<_GalleryViewState>()!;

  void _open() {
    if (_celebrationRevision != null || widget.blocked) return;
    final view = _view;
    final first = !view.c.annualLetterOpenedYears.contains(widget.year);
    if (!first || widget.reduceMotion) {
      view.c.openAnnualLetter(widget.snapshot);
      return;
    }
    setState(() => _celebrationRevision = view.widget.navigationRevision());
  }

  void _finishCelebration() {
    final revision = _celebrationRevision;
    if (revision == null) return;
    setState(() => _celebrationRevision = null);
    // The report stays mounted while a city list covers it. A quick round
    // trip also invalidates the delayed open, even on the original report.
    final view = _view;
    if (!view._ownsPageAction(revision)) return;
    view.c.openAnnualLetter(widget.snapshot);
  }

  @override
  void didUpdateWidget(_AnnualLetterHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    final revision = _celebrationRevision;
    if (revision != null &&
        (widget.year != oldWidget.year ||
            widget.blocked ||
            !_view._ownsPageAction(revision))) {
      _celebrationRevision = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final celebrating = _celebrationRevision != null;
    return _AnnualLetterPull(
      read: _view.c.annualLetterOpenedYears.contains(widget.year),
      blocked: widget.blocked || celebrating,
      onOpen: _open,
      child: Stack(
        children: [
          widget.child,
          _AnnualLetterCelebration(
            playing: celebrating,
            reduceMotion: widget.reduceMotion,
            onReady: _finishCelebration,
          ),
        ],
      ),
    );
  }
}

class _AnnualLetterPull extends StatefulWidget {
  const _AnnualLetterPull({
    required this.read,
    required this.blocked,
    required this.onOpen,
    required this.child,
  });

  final bool read;
  final bool blocked;
  final VoidCallback onOpen;
  final Widget child;

  @override
  State<_AnnualLetterPull> createState() => _AnnualLetterPullState();
}

class _AnnualLetterPullState extends State<_AnnualLetterPull>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late final AnimationController _rebound;
  double _distance = 0;
  int? _pointer;
  bool _dragging = false;
  bool _opening = false;
  bool _pullReadyHaptic = false;

  @override
  void initState() {
    super.initState();
    _rebound =
        AnimationController(vsync: this, duration: GalleryMotion.letterRebound)
          ..addListener(() {
            setState(() => _distance = _rebound.value * _reboundStart);
            _syncPullHaptic();
          });
  }

  double _reboundStart = 0;

  @override
  void didUpdateWidget(_AnnualLetterPull oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.blocked) {
      _reset(immediate: true);
      _opening = false;
    }
  }

  @override
  void dispose() {
    _rebound.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _atBottom {
    if (!_scroll.hasClients) return false;
    final position = _scroll.position;
    return position.pixels >= position.maxScrollExtent - 0.5;
  }

  void _reset({bool immediate = false}) {
    _rebound.stop();
    if (immediate || _distance == 0) {
      _distance = 0;
      _pullReadyHaptic = false;
      return;
    }
    _reboundStart = _distance;
    _rebound.value = 1;
    _rebound.animateTo(0, curve: GalleryMotion.decelerate);
  }

  void _syncPullHaptic() {
    final ready = _distance >= annualLetterPullThreshold;
    if (ready && !_pullReadyHaptic) {
      _pullReadyHaptic = true;
      final hapticEnabled =
          context
              .findAncestorStateOfType<_GalleryViewState>()
              ?.c
              .hapticEnabled ??
          false;
      if (hapticEnabled) HapticFeedback.selectionClick();
    } else if (!ready) {
      _pullReadyHaptic = false;
    }
  }

  void _settle() {
    _dragging = false;
    _pointer = null;
    if (_opening) return;
    if (_distance >= annualLetterPullThreshold) {
      _opening = true;
      widget.onOpen();
      return;
    }
    _reset();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (widget.blocked || _opening) return;
    _pointer = event.pointer;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer || widget.blocked || _opening) return;
    if (!_dragging && event.delta.distance < 1) return;
    _dragging = true;
    _rebound.stop();
    final dy = event.delta.dy;
    if ((dy < 0 && _atBottom) || (dy > 0 && _distance > 0)) {
      setState(() {
        _distance = (_distance - dy).clamp(0, annualLetterPullThreshold + 30);
      });
      _syncPullHaptic();
    }
  }

  void _onPointerEnd(PointerEvent event) {
    if (_pointer != event.pointer) return;
    if (_dragging || _distance > 0) {
      _settle();
    } else {
      _pointer = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _AnnualLetterScroll(
      controller: _scroll,
      distance: _distance,
      read: widget.read,
      onOpen: widget.onOpen,
      child: Listener(
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerEnd,
        onPointerCancel: (_) {
          if (_pointer != null) {
            _reset();
            _pointer = null;
            _dragging = false;
          }
        },
        child: widget.child,
      ),
    );
  }
}

class _AnnualLetterScroll extends InheritedWidget {
  const _AnnualLetterScroll({
    required this.controller,
    required this.distance,
    required this.read,
    required this.onOpen,
    required super.child,
  });

  final ScrollController controller;
  final double distance;
  final bool read;
  final VoidCallback onOpen;

  static _AnnualLetterScroll? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AnnualLetterScroll>();

  @override
  bool updateShouldNotify(_AnnualLetterScroll oldWidget) =>
      controller != oldWidget.controller ||
      distance != oldWidget.distance ||
      read != oldWidget.read;
}

class _AnnualLetterFooter extends StatelessWidget {
  const _AnnualLetterFooter({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = _AnnualLetterScroll.maybeOf(context);
    final distance = scope?.distance ?? 0;
    final read = scope?.read ?? false;
    final onOpen = scope?.onOpen ?? () {};
    final progress = (distance / annualLetterPullThreshold).clamp(0.0, 1.0);
    final percent = (progress * 100).floor();
    final ready = distance >= annualLetterPullThreshold;
    final pulling = distance > 0;
    final title = read
        ? '来自 TrafArch 团队的年末问候'
        : ready
        ? '松手，打开这封年末来信'
        : distance >= annualLetterPullHint
        ? '再用一点力，就能收到来信'
        : '继续向上拉，看看年末有没有来信';
    final detail = read
        ? '再读一次'
        : pulling
        ? '打开概率 $percent%'
        : '打开来信';
    final t = Theme.of(context).extension<GalleryTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Column(
        children: [
          CustomPaint(
            painter: _DashedLinePainter(t.line),
            child: const SizedBox(width: double.infinity, height: 1),
          ),
          const SizedBox(height: 22),
          Semantics(
            liveRegion: pulling,
            label: pulling ? '$title，打开概率 $percent%' : title,
            child: SizedBox(
              width: 62,
              height: 62,
              child: CustomPaint(
                painter: _LetterRingPainter(
                  progress: read ? 1 : progress,
                  track: t.line,
                  color: t.action,
                  fill: t.raised,
                ),
                child: Center(
                  child: Icon(
                    ready || read
                        ? Icons.auto_awesome
                        : Icons.keyboard_arrow_up_rounded,
                    color: t.action,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: GalleryTypography.body.copyWith(color: t.text),
          ),
          const SizedBox(height: 4),
          Text(
            pulling && !read ? detail : '',
            style: GalleryTypography.caption.copyWith(color: t.muted),
          ),
          TextButton(
            key: const ValueKey('annual-letter-open'),
            onPressed: onOpen,
            child: Text(read ? '再读一次' : '打开来信'),
          ),
        ],
      ),
    );
  }
}

class _LetterRingPainter extends CustomPainter {
  const _LetterRingPainter({
    required this.progress,
    required this.track,
    required this.color,
    required this.fill,
  });

  final double progress;
  final Color track;
  final Color color;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - 3) / 2;
    canvas.drawCircle(center, radius, Paint()..color = fill);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -1.5708,
      progress * 6.2832,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_LetterRingPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      track != oldDelegate.track ||
      color != oldDelegate.color;
}

class _LetterRuledText extends StatelessWidget {
  const _LetterRuledText(
    this.text, {
    required this.style,
    required this.rule,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle style;
  final Color rule;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    var effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle = effectiveStyle.copyWith(fontWeight: FontWeight.bold);
    }
    effectiveStyle = effectiveStyle.copyWith(inherit: false);
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    const heightBehavior = TextHeightBehavior();
    return CustomPaint(
      painter: _LetterRulePainter(
        color: rule,
        text: TextSpan(text: text, style: effectiveStyle),
        textScaler: textScaler,
        textDirection: direction,
        locale: locale,
        textAlign: textAlign,
      ),
      child: Text(
        text,
        style: effectiveStyle,
        textAlign: textAlign,
        textScaler: textScaler,
        textDirection: direction,
        locale: locale,
        textHeightBehavior: heightBehavior,
        textWidthBasis: TextWidthBasis.parent,
      ),
    );
  }
}

class _LetterRulePainter extends CustomPainter {
  const _LetterRulePainter({
    required this.color,
    required this.text,
    required this.textScaler,
    required this.textDirection,
    required this.locale,
    required this.textAlign,
  });

  final Color color;
  final TextSpan text;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final Locale? locale;
  final TextAlign textAlign;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    final paragraph = TextPainter(
      text: text,
      textScaler: textScaler,
      textDirection: textDirection,
      locale: locale,
      textAlign: textAlign,
      textHeightBehavior: const TextHeightBehavior(),
    )..layout(minWidth: size.width, maxWidth: size.width);
    // Measure each block with the same settings as its Text so paragraph
    // spacing, fallback fonts and accessibility scaling cannot shift the rules.
    for (final line in paragraph.computeLineMetrics()) {
      final y = math.min(
        line.baseline + textScaler.scale(3),
        size.height - 0.5,
      );
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    paragraph.dispose();
  }

  @override
  bool shouldRepaint(_LetterRulePainter oldDelegate) =>
      color != oldDelegate.color ||
      text != oldDelegate.text ||
      textScaler != oldDelegate.textScaler ||
      textDirection != oldDelegate.textDirection ||
      locale != oldDelegate.locale ||
      textAlign != oldDelegate.textAlign;
}

class _LetterTrainPainter extends CustomPainter {
  _LetterTrainPainter({required this.animation, required this.letter})
    : super(repaint: animation);

  final Animation<double> animation;
  final _LetterPalette letter;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Paint()
      ..color = letter.muted
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    final rail = Paint()
      ..color = letter.rule
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, 60), Offset(size.width, 60), rail);
    canvas.drawLine(Offset(0, 63), Offset(size.width, 63), rail);

    const carriageWidth = 100.0;
    const trainWidth = carriageWidth * 3;
    final progress = GalleryMotion.letterTrainCurve.transform(animation.value);
    final x = lerpDouble(-trainWidth - 12, size.width + 12, progress)!;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(x, 0);
    for (var car = 0; car < 3; car++) {
      canvas.save();
      canvas.translate(car * carriageWidth, 0);
      final body = Path();
      if (car == 2) {
        body
          ..moveTo(0, 18)
          ..lineTo(74, 18)
          ..quadraticBezierTo(84, 18, 89, 28)
          ..lineTo(98, 44)
          ..quadraticBezierTo(102, 52, 92, 52)
          ..lineTo(0, 52)
          ..close();
      } else {
        body.addRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(0, 18, 94, 34),
            const Radius.circular(4),
          ),
        );
        canvas.drawLine(const Offset(94, 45), const Offset(100, 45), outline);
      }
      canvas.drawPath(
        body,
        Paint()..color = Color.lerp(letter.paper, letter.muted, 0.12)!,
      );
      canvas.drawPath(body, outline);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(18, 13, 43, 5),
          const Radius.circular(2),
        ),
        Paint()..color = letter.muted.withValues(alpha: 0.45),
      );
      canvas.save();
      canvas.clipPath(body);
      canvas.drawRect(
        const Rect.fromLTWH(0, 43, 100, 4),
        Paint()..color = letter.seal,
      );
      for (final window in [8.0, 34.0, 60.0]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(window, 24, 18, 12),
            const Radius.circular(2),
          ),
          Paint()..color = letter.ink.withValues(alpha: 0.8),
        );
      }
      for (final door in [30.0, 56.0]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(door, 22, 4, 29),
            const Radius.circular(1),
          ),
          outline,
        );
      }
      if (car == 2) {
        canvas.drawPath(
          Path()
            ..moveTo(81, 25)
            ..lineTo(86, 27)
            ..lineTo(93, 39)
            ..lineTo(83, 37)
            ..close(),
          Paint()..color = letter.ink.withValues(alpha: 0.8),
        );
        canvas.drawCircle(
          const Offset(95, 46),
          1.8,
          Paint()..color = const Color(0xFFF4D69C),
        );
      }
      canvas.restore();
      for (final wheel in [17.0, 75.0]) {
        canvas.drawCircle(Offset(wheel, 55), 4, Paint()..color = letter.muted);
      }
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LetterTrainPainter oldDelegate) =>
      animation != oldDelegate.animation || letter != oldDelegate.letter;
}

class _DashedLinePainter extends CustomPainter {
  const _DashedLinePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    const dash = 5.0;
    const gap = 4.0;
    var x = 0.0;
    while (x < size.width) {
      canvas.drawLine(
        Offset(x, 0),
        Offset(math.min(x + dash, size.width), 0),
        paint,
      );
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(_DashedLinePainter oldDelegate) =>
      color != oldDelegate.color;
}

class _AnnualLetterCelebration extends StatefulWidget {
  const _AnnualLetterCelebration({
    required this.playing,
    required this.reduceMotion,
    required this.onReady,
  });

  final bool playing;
  final bool reduceMotion;
  final VoidCallback onReady;

  @override
  State<_AnnualLetterCelebration> createState() =>
      _AnnualLetterCelebrationState();
}

class _AnnualLetterCelebrationState extends State<_AnnualLetterCelebration>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  Timer? _open;
  Timer? _clear;
  var _serial = 0;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(
      vsync: this,
      duration: GalleryMotion.letterConfettiClear,
    );
  }

  @override
  void didUpdateWidget(_AnnualLetterCelebration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing && !oldWidget.playing) _start();
    if (!widget.playing && oldWidget.playing) _stop();
  }

  void _start() {
    final serial = ++_serial;
    if (widget.reduceMotion) {
      widget.onReady();
      return;
    }
    _clock.forward(from: 0);
    _open = Timer(GalleryMotion.letterConfettiOpen, () {
      if (serial == _serial) widget.onReady();
    });
    _clear = Timer(GalleryMotion.letterConfettiClear, () {
      if (serial == _serial && mounted) setState(() {});
    });
  }

  void _stop() {
    _serial++;
    _open?.cancel();
    _clear?.cancel();
    _clock.stop();
  }

  @override
  void dispose() {
    _stop();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.playing || widget.reduceMotion) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _clock,
        builder: (context, _) => CustomPaint(
          painter: _ConfettiPainter(_clock.value),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _ConfettiPainter extends CustomPainter {
  const _ConfettiPainter(this.t);
  final double t;

  static const _colors = [
    Color(0xFFD98E6C),
    Color(0xFFE5BD6C),
    Color(0xFF6B9FBA),
    Color(0xFF9DBD83),
    Color(0xFFD16C70),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final origin = Offset(size.width / 2, size.height * 0.42);
    for (var i = 0; i < 48; i++) {
      final delay = (i % 12) / 12 * 0.12;
      final local = ((t * 0.94) - delay).clamp(0.0, 1.0);
      if (local <= 0) continue;
      final angle = i * 0.73;
      final radius = 60 + (i * 17) % 170;
      final dx = math.cos(angle) * radius * local;
      final dy = math.sin(angle) * radius * local + 40 * local * local;
      final paint = Paint()
        ..color = _colors[i % _colors.length].withValues(alpha: 1 - local);
      canvas.save();
      canvas.translate(origin.dx + dx, origin.dy + dy);
      canvas.rotate(angle + local);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(-3, -8, 6, 16),
          const Radius.circular(99),
        ),
        paint,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter oldDelegate) => t != oldDelegate.t;
}

extension _GalleryAnnualLetter on _GalleryViewState {
  Widget _annualLetterSheet() {
    final snapshot = c.annualLetterSnapshot;
    if (snapshot == null) {
      return const SizedBox.shrink();
    }
    return _AnnualLetterSheet(
      snapshot: snapshot,
      tokens: t,
      reduceMotion: _reduceMotion,
      layout: _GalleryModalLayout.resolve(context, GalleryOverlay.annualLetter),
      onClose: c.closeAnnualLetter,
    );
  }
}

class _AnnualLetterSheet extends StatefulWidget {
  const _AnnualLetterSheet({
    required this.snapshot,
    required this.tokens,
    required this.reduceMotion,
    required this.layout,
    required this.onClose,
  });

  final AnnualLetterSnapshot snapshot;
  final GalleryTokens tokens;
  final bool reduceMotion;
  final _GalleryModalLayout layout;
  final VoidCallback onClose;

  @override
  State<_AnnualLetterSheet> createState() => _AnnualLetterSheetState();
}

enum _CardExport { share, save }

class _AnnualLetterSheetState extends State<_AnnualLetterSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _train;
  final _letterScroll = ScrollController();
  final _cardScroll = ScrollController();
  final _nickname = TextEditingController();
  final _nicknameFocus = FocusNode();
  AnnualLetterArt? _art;
  Object? _artError;
  bool _artLoading = false;
  _CardExport? _exporting;
  Completer<void>? _pendingExport;
  late final GalleryController _owner;
  String? _nicknameError;

  GalleryController get _c =>
      context.findAncestorStateOfType<_GalleryViewState>()!.c;

  @override
  void initState() {
    super.initState();
    _train = AnimationController(
      vsync: this,
      duration: GalleryMotion.letterTrain,
      value: widget.reduceMotion ? 0.5 : 0,
    );
    if (!widget.reduceMotion) _train.forward();
    final controller = _c;
    _owner = controller..addListener(_checkExport);
    _nickname.text = controller.annualLetterNickname;
    _nicknameError = annualLetterNicknameError(_nickname.text);
    _nicknameFocus.addListener(() {
      final editing = _nicknameFocus.hasFocus;
      if (controller.overlay != GalleryOverlay.annualLetter ||
          !controller.annualLetterCardMode ||
          controller.annualLetterNicknameEditing == editing) {
        return;
      }
      controller.update(() => controller.annualLetterNicknameEditing = editing);
    });
  }

  @override
  void didUpdateWidget(_AnnualLetterSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_nicknameFocus.hasFocus && !_c.annualLetterNicknameEditing) {
      _nicknameFocus.unfocus();
    }
    if (widget.reduceMotion != oldWidget.reduceMotion) {
      _train.stop();
      _train.value = widget.reduceMotion ? 0.5 : 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_c.annualLetterCardMode && _artError == null) unawaited(_ensureArt());
  }

  @override
  void dispose() {
    _owner.removeListener(_checkExport);
    _cancelExport();
    _train.dispose();
    _letterScroll.dispose();
    _cardScroll.dispose();
    _nickname.dispose();
    _nicknameFocus.dispose();
    _art?.dispose();
    super.dispose();
  }

  void _checkExport() {
    if (_owner.overlay != GalleryOverlay.annualLetter ||
        !_owner.annualLetterCardMode ||
        !identical(_owner.annualLetterSnapshot, widget.snapshot)) {
      _cancelExport();
    }
  }

  void _cancelExport() {
    final request = _pendingExport;
    if (request == null) return;
    // The same sheet can immediately switch back to the card. The old
    // encoder and document callback must not affect that new request.
    _pendingExport = null;
    _exporting = null;
    request.complete();
  }

  Future<void> _ensureArt() async {
    if (_art != null || _artLoading) return;
    setState(() {
      _artLoading = true;
      _artError = null;
    });
    try {
      final art = await loadAnnualLetterArtPair();
      if (!mounted) {
        art.dispose();
        return;
      }
      setState(() {
        _art = art;
        _artLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _artError = error;
        _artLoading = false;
      });
    }
  }

  bool get _night {
    final chosen = _c.annualLetterNight;
    if (chosen != null) return chosen;
    return Theme.of(context).brightness == Brightness.dark;
  }

  Future<void> _exportCard(_CardExport action) async {
    final error = annualLetterNicknameError(_nickname.text);
    if (error != null) {
      setState(() => _nicknameError = error);
      return;
    }
    if (_art == null || _exporting != null) return;
    final nickname = normalizeAnnualLetterNickname(_nickname.text);
    final night = _night;
    final cancelled = _pendingExport = Completer<void>();
    setState(() => _exporting = action);
    var failure = '图片生成失败，请重试';
    try {
      final bytes = await encodeAnnualLetterPng(
        snapshot: widget.snapshot,
        nickname: nickname,
        night: night,
        art: _art!,
      );
      if (!mounted || cancelled.isCompleted || !_c.annualLetterCardMode) {
        return;
      }
      final store =
          _GalleryLiveScope.of(context)?.app.images ??
          const MethodChannelImageDocumentStore();
      final name = annualLetterFileName(widget.snapshot.year, night: night);
      if (action == _CardExport.share) {
        failure = '无法打开分享，请稍后重试';
        if (store is CancellableImageDocumentStore) {
          await store.sharePng(name, bytes, cancelled: cancelled.future);
        } else {
          await store.sharePng(name, bytes);
        }
        return;
      }
      // Once the system picker owns this save, the user can finish it there.
      _pendingExport = null;
      failure = '保存失败，请重新选择位置';
      final saved = await store.savePng(name, bytes);
      if (!mounted) return;
      if (saved != null) {
        context.findAncestorStateOfType<_GalleryViewState>()!._toast(
          '年度总结卡片已保存',
        );
      }
    } catch (_) {
      if (!mounted || cancelled.isCompleted) return;
      context.findAncestorStateOfType<_GalleryViewState>()!._toast(
        failure,
        type: GalleryFeedbackType.error,
      );
    } finally {
      if (mounted && !cancelled.isCompleted) {
        _pendingExport = null;
        setState(() => _exporting = null);
      }
    }
  }

  bool _stackExportActions(BuildContext context, double width) {
    final font = Theme.of(context).textTheme.labelLarge?.fontSize ?? 14;
    final scaled = MediaQuery.textScalerOf(context).scale(font);
    return width < 2 * (52 + 5 * scaled) + 12;
  }

  Widget _exportActions(bool stack) {
    final enabled =
        _exporting == null && _art != null && _nicknameError == null;
    final style = FilledButton.styleFrom(
      minimumSize: const Size(0, 48),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      iconSize: 20,
    );
    final share = FilledButton.tonalIcon(
      key: const ValueKey('annual-letter-share'),
      style: style,
      onPressed: enabled ? () => _exportCard(_CardExport.share) : null,
      icon: const Icon(Icons.share_outlined),
      label: Text(_exporting == _CardExport.share ? '正在生成…' : '一键分享'),
    );
    final save = FilledButton.icon(
      key: const ValueKey('annual-letter-save'),
      style: style,
      onPressed: enabled ? () => _exportCard(_CardExport.save) : null,
      icon: const Icon(Icons.save_alt_rounded),
      label: Text(_exporting == _CardExport.save ? '正在生成…' : '保存图片'),
    );
    if (stack) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [share, const SizedBox(height: 12), save],
      );
    }
    return Row(
      children: [
        Expanded(child: share),
        const SizedBox(width: 12),
        Expanded(child: save),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final drawer = widget.layout.isDrawer;
    final card = _c.annualLetterCardMode;
    if (card && _artError == null) unawaited(_ensureArt());
    final radius = drawer
        ? const BorderRadius.horizontal(left: Radius.circular(28))
        : const BorderRadius.vertical(top: Radius.circular(28));
    final letter = _LetterPalette.of(context);
    final sheet = Material(
      key: const ValueKey('annual-letter-sheet'),
      color: card ? widget.tokens.raised : letter.paper,
      shape: RoundedRectangleBorder(borderRadius: radius),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (!drawer)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Center(
                child: SizedBox(
                  width: 48,
                  height: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: card ? widget.tokens.line : letter.handle,
                      borderRadius: const BorderRadius.all(Radius.circular(99)),
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
            child: Row(
              children: [
                if (card)
                  IconButton(
                    tooltip: '返回来信',
                    onPressed: () {
                      _nicknameFocus.unfocus();
                      _c.exitAnnualLetterCard();
                    },
                    icon: const Icon(Icons.arrow_back_rounded),
                  )
                else
                  const SizedBox(width: 48),
                Expanded(
                  child: Text(
                    card ? '年度总结卡片' : '',
                    style: GalleryTypography.section.copyWith(
                      color: card ? widget.tokens.text : letter.ink,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () {
                    _nicknameFocus.unfocus();
                    widget.onClose();
                  },
                  icon: Icon(
                    Icons.close_rounded,
                    color: card ? widget.tokens.text : letter.muted,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: card ? LayoutBuilder(builder: _cardBody) : _letterBody(),
          ),
        ],
      ),
    );

    return Align(
      alignment: drawer ? Alignment.centerRight : Alignment.bottomCenter,
      child: SizedBox(
        width: drawer ? widget.layout.drawerWidth : null,
        height: drawer
            ? double.infinity
            : MediaQuery.sizeOf(context).height * 0.9,
        child: sheet,
      ),
    );
  }

  Widget _letterBody() {
    final snapshot = widget.snapshot;
    final letter = _LetterPalette.of(context);
    final pad = MediaQuery.sizeOf(context).width < 360 ? 16.0 : 26.0;
    final bodyStyle = TextStyle(
      color: letter.ink,
      fontSize: 15.5,
      height: 2,
      fontFamily: 'serif',
    );
    return ListView(
      key: const ValueKey('annual-letter-scroll'),
      controller: _letterScroll,
      padding: EdgeInsets.fromLTRB(
        pad,
        8,
        pad,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        ExcludeSemantics(
          child: RepaintBoundary(
            child: CustomPaint(
              key: const ValueKey('annual-letter-train'),
              painter: _LetterTrainPainter(animation: _train, letter: letter),
              size: const Size(double.infinity, 76),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'TRAFARCH · ${snapshot.year}',
          style: TextStyle(
            color: letter.muted,
            fontSize: 10,
            letterSpacing: 1.8,
          ),
        ),
        const SizedBox(height: 22),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                '写给这一年\n仍在路上的你',
                style: TextStyle(
                  color: letter.title,
                  fontSize: 28,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'serif',
                ),
              ),
            ),
            Transform.rotate(
              angle: 0.12,
              child: Container(
                width: 58,
                height: 58,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: letter.seal.withValues(alpha: 0.56),
                  ),
                ),
                child: Text(
                  '年末\n见信',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: letter.seal,
                    fontSize: 13,
                    height: 1.2,
                    fontFamily: 'serif',
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        Column(
          key: const ValueKey('annual-letter-rules'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _LetterRuledText(
              annualLetterSalutation,
              style: bodyStyle.copyWith(fontSize: 16),
              rule: letter.rule,
            ),
            const SizedBox(height: 16),
            for (final paragraph in [
              annualLetterFirstParagraph(snapshot),
              ...annualLetterBody,
            ]) ...[
              _LetterRuledText(
                annualLetterIndented(paragraph),
                style: bodyStyle,
                rule: letter.rule,
              ),
              const SizedBox(height: 18),
            ],
            _LetterRuledText(
              annualLetterIndented(annualLetterClosing),
              style: bodyStyle,
              rule: letter.rule,
            ),
            _LetterRuledText(
              annualLetterClosingSalute,
              style: bodyStyle,
              rule: letter.rule,
            ),
            const SizedBox(height: 18),
            _LetterRuledText(
              '$annualLetterSignature\n$annualLetterSignatureHonorific\n${annualLetterDate(snapshot.year)}',
              textAlign: TextAlign.right,
              rule: letter.rule,
              style: TextStyle(
                color: letter.signature,
                fontSize: 18,
                height: 1.5,
                fontFamily: 'serif',
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        SizedBox(
          height: 48,
          child: FilledButton(
            key: const ValueKey('annual-letter-make-card'),
            onPressed: () {
              _c.enterAnnualLetterCard();
              unawaited(_ensureArt());
            },
            child: const Text('生成卡片'),
          ),
        ),
        if (snapshot.coverageNote != null) ...[
          const SizedBox(height: 12),
          Text(
            snapshot.coverageNote!,
            style: TextStyle(color: letter.muted, fontSize: 13),
          ),
        ],
      ],
    );
  }

  Widget _cardBody(BuildContext context, BoxConstraints constraints) {
    final night = _night;
    final nickname = normalizeAnnualLetterNickname(_nickname.text);
    final layout = AnnualLetterCardLayout.measure(
      snapshot: widget.snapshot,
      nickname: nickname,
      night: night,
    );
    final stack = _stackExportActions(context, constraints.maxWidth - 32);
    // Keep the field in the same list when the keyboard leaves too little
    // height for the mode selector, export buttons and a usable viewport.
    final bottom = MediaQuery.paddingOf(context).bottom;
    const modeHeight = 36 + 2 * 4 + 8;
    final actionsHeight = (stack ? 2 * 48 + 12 : 48) + 12;
    final scrollControls =
        constraints.maxHeight < modeHeight + actionsHeight + bottom + 72;
    final mode = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 410),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: widget.tokens.canvas,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: widget.tokens.line),
            ),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(
                children: [
                  for (final nightChoice in [false, true])
                    Expanded(
                      child: _AnnualLetterModeButton(
                        label: nightChoice ? '夜间' : '昼间',
                        selected: night == nightChoice,
                        enabled: _exporting == null,
                        tokens: widget.tokens,
                        onTap: () {
                          _c.update(() => _c.annualLetterNight = nightChoice);
                          setState(() {});
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final actions = _exportActions(stack);
    return Column(
      children: [
        if (!scrollControls)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: mode,
          ),
        Expanded(
          key: const ValueKey('annual-letter-card-viewport'),
          child: ListView(
            controller: _cardScroll,
            padding: EdgeInsets.fromLTRB(16, 0, 16, scrollControls ? 0 : 16),
            children: [
              // Preserve the index of the focused field while resizing.
              if (scrollControls) mode else const SizedBox.shrink(),
              if (_artLoading)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('正在载入卡面')),
                )
              else if (_artError != null)
                Column(
                  children: [
                    const Text('卡面加载失败'),
                    TextButton(
                      onPressed: () {
                        _art?.dispose();
                        _art = null;
                        unawaited(_ensureArt());
                      },
                      child: const Text('重试'),
                    ),
                  ],
                )
              else if (_art != null)
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 410),
                    child: Semantics(
                      label: annualLetterSemantics(widget.snapshot, nickname),
                      image: true,
                      child: AspectRatio(
                        aspectRatio: annualLetterCardWidth / layout.height,
                        child: CustomPaint(
                          painter: _AnnualLetterCardPainter(
                            layout: layout,
                            art: _art!.picture(night),
                            icon: _art!.icon,
                            snapshot: widget.snapshot,
                            cutout: widget.tokens.raised,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('annual-letter-nickname'),
                controller: _nickname,
                focusNode: _nicknameFocus,
                enabled: _exporting == null,
                decoration: InputDecoration(
                  labelText: '昵称（选填）',
                  hintText: '输入昵称，预览会同步更新',
                  errorText: _nicknameError,
                  suffixIcon: _nickname.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除昵称',
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () {
                            _nickname.clear();
                            _c.annualLetterNickname = '';
                            setState(() => _nicknameError = null);
                          },
                        ),
                ),
                onChanged: (value) {
                  _c.annualLetterNickname = value;
                  setState(() {
                    _nicknameError = annualLetterNicknameError(value);
                  });
                },
                onSubmitted: (_) => _nicknameFocus.unfocus(),
              ),
              if (scrollControls)
                Padding(
                  padding: EdgeInsets.only(top: 16, bottom: 12 + bottom),
                  child: actions,
                ),
            ],
          ),
        ),
        if (!scrollControls)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: actions,
            ),
          ),
      ],
    );
  }
}

class _AnnualLetterCardPainter extends CustomPainter {
  const _AnnualLetterCardPainter({
    required this.layout,
    required this.art,
    required this.icon,
    required this.snapshot,
    required this.cutout,
  });

  final AnnualLetterCardLayout layout;
  final ui.Picture art;
  final ui.Image icon;
  final AnnualLetterSnapshot snapshot;
  final Color cutout;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / annualLetterCardWidth;
    canvas.scale(scale);
    paintAnnualLetterCard(
      canvas: canvas,
      layout: layout,
      art: art,
      icon: icon,
      snapshot: snapshot,
      cutout: cutout,
    );
  }

  @override
  bool shouldRepaint(_AnnualLetterCardPainter oldDelegate) =>
      layout != oldDelegate.layout ||
      art != oldDelegate.art ||
      icon != oldDelegate.icon ||
      cutout != oldDelegate.cutout;
}

class _AnnualLetterModeButton extends StatelessWidget {
  const _AnnualLetterModeButton({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final GalleryTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? tokens.surface : Colors.transparent,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(11),
        child: SizedBox(
          height: 36,
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: selected ? tokens.text : tokens.muted,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
