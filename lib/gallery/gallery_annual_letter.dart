part of 'gallery_app.dart';

const _letterPaper = Color(0xFFF8F4EA);
const _letterInk = Color(0xFF3B3832);
const _letterMuted = Color(0xFF6F685C);
const _letterSeal = Color(0xFFC44E4D);
const _letterScrim = Color(0x47253E49);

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
  var _celebrating = false;

  GalleryController get _c =>
      context.findAncestorStateOfType<_GalleryViewState>()!.c;

  void _open() {
    if (_celebrating || widget.blocked) return;
    final first = !_c.annualLetterOpenedYears.contains(widget.year);
    if (!first || widget.reduceMotion) {
      _c.openAnnualLetter(widget.snapshot);
      return;
    }
    setState(() => _celebrating = true);
  }

  void _finishCelebration() {
    if (!_celebrating) return;
    setState(() => _celebrating = false);
    _c.openAnnualLetter(widget.snapshot);
  }

  @override
  void didUpdateWidget(_AnnualLetterHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.year != oldWidget.year || widget.blocked) {
      _celebrating = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _AnnualLetterPull(
      enabled: true,
      read: _c.annualLetterOpenedYears.contains(widget.year),
      reduceMotion: widget.reduceMotion,
      blocked: widget.blocked || _celebrating,
      onOpen: _open,
      child: Stack(
        children: [
          widget.child,
          _AnnualLetterCelebration(
            playing: _celebrating,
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
    required this.enabled,
    required this.read,
    required this.reduceMotion,
    required this.blocked,
    required this.onOpen,
    required this.child,
  });

  final bool enabled;
  final bool read;
  final bool reduceMotion;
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

  @override
  void initState() {
    super.initState();
    _rebound =
        AnimationController(
          vsync: this,
          duration: GalleryMotion.letterRebound,
        )..addListener(() {
          setState(() => _distance = _rebound.value * _reboundStart);
        });
  }

  double _reboundStart = 0;

  @override
  void didUpdateWidget(_AnnualLetterPull oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.blocked) {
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
      return;
    }
    _reboundStart = _distance;
    _rebound.value = 1;
    _rebound.animateTo(0, curve: GalleryMotion.decelerate);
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
    if (!widget.enabled || widget.blocked || _opening) return;
    _pointer = event.pointer;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer || widget.blocked || _opening) return;
    if (!_dragging && event.delta.distance < 1) return;
    _dragging = true;
    _rebound.stop();
    final dy = event.delta.dy;
    if (dy < 0 && _atBottom) {
      setState(() {
        _distance = (_distance - dy).clamp(0, annualLetterPullThreshold + 30);
      });
    } else if (dy > 0 && _distance > 0) {
      setState(() {
        _distance = (_distance - dy).clamp(0, annualLetterPullThreshold + 30);
      });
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
      onClose: c.back,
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

class _AnnualLetterSheetState extends State<_AnnualLetterSheet> {
  final _letterScroll = ScrollController();
  final _cardScroll = ScrollController();
  final _nickname = TextEditingController();
  final _nicknameFocus = FocusNode();
  AnnualLetterArt? _art;
  Object? _artError;
  bool _artLoading = false;
  bool _saving = false;
  int _saveSerial = 0;
  String? _nicknameError;

  GalleryController get _c =>
      context.findAncestorStateOfType<_GalleryViewState>()!.c;

  @override
  void initState() {
    super.initState();
    _nickname.text = _c.annualLetterNickname;
    _nicknameFocus.addListener(() {
      if (!_nicknameFocus.hasFocus && _c.annualLetterNicknameEditing) {
        _c.update(() => _c.annualLetterNicknameEditing = false);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_c.annualLetterCardMode) unawaited(_ensureArt());
  }

  @override
  void dispose() {
    _saveSerial++;
    _letterScroll.dispose();
    _cardScroll.dispose();
    _nickname.dispose();
    _nicknameFocus.dispose();
    _art?.dispose();
    super.dispose();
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

  Future<void> _save() async {
    final error = annualLetterNicknameError(_nickname.text);
    if (error != null) {
      setState(() => _nicknameError = error);
      return;
    }
    if (_art == null || _saving) return;
    final serial = ++_saveSerial;
    final nickname = normalizeAnnualLetterNickname(_nickname.text);
    final night = _night;
    setState(() => _saving = true);
    try {
      final bytes = await encodeAnnualLetterPng(
        snapshot: widget.snapshot,
        nickname: nickname,
        night: night,
        art: _art!,
      );
      if (!mounted || serial != _saveSerial) return;
      final store =
          _GalleryLiveScope.of(context)?.app.images ??
          const MethodChannelImageDocumentStore();
      final saved = await store.savePng(
        annualLetterFileName(widget.snapshot.year, night: night),
        bytes,
      );
      if (!mounted || serial != _saveSerial) return;
      if (saved != null) {
        context.findAncestorStateOfType<_GalleryViewState>()!._toast(
          '年度总结卡片已保存',
        );
      }
    } on PlatformException {
      if (!mounted || serial != _saveSerial) return;
      context.findAncestorStateOfType<_GalleryViewState>()!._toast(
        '保存失败，请重新选择位置',
        type: GalleryFeedbackType.error,
      );
    } catch (_) {
      if (!mounted || serial != _saveSerial) return;
      context.findAncestorStateOfType<_GalleryViewState>()!._toast(
        '图片生成失败，请重试',
        type: GalleryFeedbackType.error,
      );
    } finally {
      if (mounted && serial == _saveSerial) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final drawer = widget.layout.isDrawer;
    final card = _c.annualLetterCardMode;
    if (card) unawaited(_ensureArt());
    final radius = drawer
        ? const BorderRadius.horizontal(left: Radius.circular(28))
        : const BorderRadius.vertical(top: Radius.circular(28));
    final sheet = Material(
      key: const ValueKey('annual-letter-sheet'),
      color: card ? widget.tokens.raised : _letterPaper,
      shape: RoundedRectangleBorder(borderRadius: radius),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (!drawer)
            const Padding(
              padding: EdgeInsets.only(top: 10, bottom: 4),
              child: Center(
                child: SizedBox(
                  width: 48,
                  height: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color(0xFFD8CDBB),
                      borderRadius: BorderRadius.all(Radius.circular(99)),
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
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.arrow_back_rounded),
                  )
                else
                  const SizedBox(width: 48),
                Expanded(
                  child: Text(
                    card ? '年度总结卡片' : '',
                    style: GalleryTypography.section.copyWith(
                      color: card ? widget.tokens.text : _letterInk,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () {
                    if (card) {
                      _c.back();
                      _c.back();
                    } else {
                      widget.onClose();
                    }
                  },
                  icon: Icon(
                    Icons.close_rounded,
                    color: card ? widget.tokens.text : _letterMuted,
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: card ? _cardBody() : _letterBody()),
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
    final pad = MediaQuery.sizeOf(context).width < 360 ? 16.0 : 26.0;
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
        Text(
          'TRAFARCH · ${snapshot.year}',
          style: const TextStyle(
            color: _letterMuted,
            fontSize: 10,
            letterSpacing: 1.8,
          ),
        ),
        const SizedBox(height: 22),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(
              child: Text(
                '写给这一年\n仍在路上的你',
                style: TextStyle(
                  color: Color(0xFF2F2D28),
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
                    color: _letterSeal.withValues(alpha: 0.56),
                  ),
                ),
                child: const Text(
                  '年末\n见信',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _letterSeal,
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
        const Text(
          '亲爱的朋友：',
          style: TextStyle(
            color: _letterInk,
            fontSize: 16,
            height: 2,
            fontFamily: 'serif',
          ),
        ),
        const SizedBox(height: 16),
        for (final paragraph in [
          annualLetterFirstParagraph(snapshot),
          ...annualLetterBody,
        ]) ...[
          Text(
            paragraph,
            style: const TextStyle(
              color: _letterInk,
              fontSize: 15.5,
              height: 2,
              fontFamily: 'serif',
            ),
          ),
          const SizedBox(height: 18),
        ],
        const Align(
          alignment: Alignment.centerRight,
          child: Text(
            'TrafArch 团队\n敬上',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: Color(0xFF4A4640),
              fontSize: 18,
              height: 1.5,
              fontFamily: 'serif',
            ),
          ),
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
            style: const TextStyle(color: _letterMuted, fontSize: 13),
          ),
        ],
      ],
    );
  }

  Widget _cardBody() {
    final night = _night;
    final nickname = normalizeAnnualLetterNickname(_nickname.text);
    final layout = AnnualLetterCardLayout.measure(
      snapshot: widget.snapshot,
      nickname: nickname,
      night: night,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              for (final nightChoice in [false, true])
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(right: nightChoice ? 0 : 8),
                    child: OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () {
                              _c.update(
                                () => _c.annualLetterNight = nightChoice,
                              );
                              setState(() {});
                            },
                      icon: Icon(
                        night == nightChoice
                            ? Icons.check_rounded
                            : Icons.circle_outlined,
                        size: 18,
                      ),
                      label: Text(nightChoice ? '暗色' : '亮色'),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            controller: _cardScroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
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
                Semantics(
                  label: annualLetterSemantics(widget.snapshot, nickname),
                  image: true,
                  child: AspectRatio(
                    aspectRatio: annualLetterCardWidth / layout.height,
                    child: CustomPaint(
                      painter: _AnnualLetterCardPainter(
                        layout: layout,
                        art: _art!.picture(night),
                        snapshot: widget.snapshot,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              if (_c.annualLetterNicknameEditing)
                TextField(
                  key: const ValueKey('annual-letter-nickname'),
                  controller: _nickname,
                  focusNode: _nicknameFocus,
                  enabled: !_saving,
                  decoration: InputDecoration(
                    labelText: '昵称',
                    hintText: '填写你的昵称',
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
                  onSubmitted: (_) {
                    _nicknameFocus.unfocus();
                    _c.update(() => _c.annualLetterNicknameEditing = false);
                  },
                )
              else
                ListTile(
                  key: const ValueKey('annual-letter-nickname-row'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    annualLetterCardTitle(widget.snapshot.year, nickname),
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: _saving
                      ? null
                      : () {
                          _c.update(
                            () => _c.annualLetterNicknameEditing = true,
                          );
                          _nicknameFocus.requestFocus();
                        },
                ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                key: const ValueKey('annual-letter-save'),
                onPressed: _saving || _art == null || _nicknameError != null
                    ? null
                    : _save,
                child: Text(_saving ? '正在生成…' : '保存图片'),
              ),
            ),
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
    required this.snapshot,
  });

  final AnnualLetterCardLayout layout;
  final ui.Picture art;
  final AnnualLetterSnapshot snapshot;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / annualLetterCardWidth;
    canvas.scale(scale);
    paintAnnualLetterCard(
      canvas: canvas,
      layout: layout,
      art: art,
      snapshot: snapshot,
    );
  }

  @override
  bool shouldRepaint(_AnnualLetterCardPainter oldDelegate) =>
      layout != oldDelegate.layout || art != oldDelegate.art;
}
