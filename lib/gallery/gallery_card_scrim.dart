part of 'gallery_app.dart';

const _faceImageMatte = Color(0xff242424);

/// One offstage layout at a time per surface. The view uses the same width,
/// text scale, crop and field bounds as the card that will replace it.
class _FacePreparation extends ValueNotifier<GalleryCard?> {
  _FacePreparation({required this.wallet}) : super(null);

  final bool wallet;
  Completer<void>? _pending;

  Future<void> prepare(GalleryCard card) {
    final bytes = card.image;
    if (bytes == null) return Future.value();
    final crop = wallet ? card.listCrop : card.detailCrop;
    if (imageCache.statusForKey(MemoryImage(bytes)).keepAlive &&
        _FaceInkMemory.read(_FaceInkMemory.key(bytes, crop, wallet)) != null) {
      return Future.value();
    }
    final ready = Completer<void>();
    _pending?.complete();
    _pending = ready;
    value = card;
    return ready.future;
  }

  void finish(GalleryCard card) {
    if (value != card || _pending == null) return;
    _pending!.complete();
    _pending = null;
    value = null;
  }

  @override
  void dispose() {
    _pending?.complete();
    _pending = null;
    super.dispose();
  }
}

extension _GalleryFacePreparation on _GalleryViewState {
  Widget _prepareCardLayout(_FacePreparation slot) => Positioned(
    left: 0,
    right: 0,
    top: 0,
    child: Offstage(
      child: ExcludeFocus(
        child: TickerMode(
          enabled: false,
          child: GalleryReadingSurface(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ValueListenableBuilder(
                valueListenable: slot,
                builder: (_, card, _) {
                  if (card == null) return const SizedBox.shrink();
                  return KeyedSubtree(
                    key: ObjectKey(card),
                    child: _withFaceInk(
                      card,
                      (ink) => slot.wallet
                          ? _walletSurfaceContent(
                              card,
                              ink,
                              'wallet',
                              (_) => const SizedBox(width: 44, height: 48),
                              null,
                            )
                          : _homeFace(card, ink),
                      wallet: slot.wallet,
                      onPrepared: () => slot.finish(card),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

enum _FaceField { title, amount, number, date, handle, badge }

typedef _FaceViewport = ({
  Size size,
  double? sourceAspect,
  double scale,
  double x,
  double y,
  bool wallet,
  Rect? title,
  Rect? amount,
  Rect? number,
  Rect? date,
  Rect? handle,
  Rect? badge,
});

typedef _FaceSample = ({
  int width,
  int height,
  double aspect,
  Float32List luminance,
});

typedef _FaceFeatures = ({
  double overall,
  double title,
  double body,
  bool separated,
});

double _faceLinearChannel(double value) => value <= .04045
    ? value / 12.92
    : math.pow((value + .055) / 1.055, 2.4).toDouble();

double _faceSrgbChannel(double value) => value <= .0031308
    ? value * 12.92
    : 1.055 * math.pow(value, 1 / 2.4).toDouble() - .055;

_FaceSample _measureFaceSample(
  ({Uint8List rgba, int width, int height, double aspect}) input,
) {
  final luminance = Float32List(input.width * input.height);
  final rgba = input.rgba;
  for (var i = 0; i < luminance.length; i++) {
    final pixel = i * 4;
    final matte = (1 - rgba[pixel + 3] / 255) * _faceImageMatte.r;
    final r = rgba[pixel] / 255 + matte;
    final g = rgba[pixel + 1] / 255 + matte;
    final b = rgba[pixel + 2] / 255 + matte;
    luminance[i] =
        .2126 * _faceLinearChannel(r) +
        .7152 * _faceLinearChannel(g) +
        .0722 * _faceLinearChannel(b);
  }
  return (
    width: input.width,
    height: input.height,
    aspect: input.aspect,
    luminance: luminance,
  );
}

Future<_FaceSample?> _decodeFaceSample(Uint8List bytes) async {
  try {
    final buffer = await ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ImageDescriptor.encoded(buffer);
      try {
        const longestEdge = 192;
        final scale = math.min(
          1.0,
          longestEdge / math.max(descriptor.width, descriptor.height),
        );
        final codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (descriptor.width * scale).round()),
          targetHeight: math.max(1, (descriptor.height * scale).round()),
        );
        try {
          final frame = await codec.getNextFrame();
          try {
            final image = frame.image;
            final data = await image.toByteData(
              format: ImageByteFormat.rawRgba,
            );
            if (data == null) return null;
            return await compute(_measureFaceSample, (
              rgba: data.buffer.asUint8List(
                data.offsetInBytes,
                data.lengthInBytes,
              ),
              width: image.width,
              height: image.height,
              aspect: descriptor.width / descriptor.height,
            ), debugLabel: 'card image luminance');
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  } catch (_) {
    return null;
  }
}

// The visible crop sets one wash for the whole image. Individual fields
// contribute only to the choice of light or dark foreground.
class _FaceDistribution {
  final _histogram = List<int>.filled(64, 0);
  int _count = 0;
  double _sum = 0;

  void add(double value) {
    _histogram[(value * 63).round()]++;
    _count++;
    _sum += value;
  }

  double _percentile(double p) {
    var n = (_count * p).ceil();
    for (var i = 0; i < 64; i++) {
      n -= _histogram[i];
      if (n <= 0) return _faceSrgbChannel(i / 63);
    }
    return 1;
  }

  double get brightness => _count == 0
      ? 0
      : .4 * _faceSrgbChannel(_sum / _count) +
            .3 * _percentile(.5) +
            .15 * (_percentile(.1) + _percentile(.9));
}

_FaceFeatures _measureFaceViewport(
  ({_FaceSample sample, _FaceViewport viewport}) input,
) {
  final sample = input.sample;
  final v = input.viewport;
  final image = _faceImageRect(
    v.size,
    Size(v.sourceAspect ?? sample.aspect, 1),
    GalleryFaceCrop(scale: v.scale, offsetX: v.x, offsetY: v.y),
  );
  final sx = sample.width / image.width;
  final sy = sample.height / image.height;
  final overall = _FaceDistribution();
  final title = _FaceDistribution();
  final body = _FaceDistribution();
  void sampleRect(Rect? rect, _FaceDistribution group) {
    if (rect == null) return;
    final x0 = ((rect.left - image.left) * sx).floor().clamp(
      0,
      sample.width - 1,
    );
    final x1 = ((rect.right - image.left) * sx).ceil().clamp(
      x0 + 1,
      sample.width,
    );
    final y0 = ((rect.top - image.top) * sy).floor().clamp(
      0,
      sample.height - 1,
    );
    final y1 = ((rect.bottom - image.top) * sy).ceil().clamp(
      y0 + 1,
      sample.height,
    );
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        group.add(sample.luminance[y * sample.width + x]);
      }
    }
  }

  sampleRect(Offset.zero & v.size, overall);
  sampleRect(v.title, title);
  sampleRect(v.amount, body);
  sampleRect(v.number, body);
  sampleRect(v.date, body);
  // Sample the dots without the surrounding touch target.
  if (v.handle case final handle?) {
    sampleRect(
      Rect.fromCenter(center: handle.center, width: 20, height: 24),
      body,
    );
  }
  sampleRect(v.badge, body);
  return (
    overall: overall.brightness,
    title: title.brightness,
    body: body.brightness,
    separated:
        !v.wallet &&
        v.amount != null &&
        v.title != null &&
        v.amount!.top - v.title!.bottom >= 48,
  );
}

// Debug counters only; no image data, keys or per-frame work.
@visibleForTesting
({int samples, int viewports}) get debugFaceAnalysisCounts => (
  samples: _FaceAnalysisCache._sampleCount,
  viewports: _FaceAnalysisCache._viewportCount,
);

// The weak image identity also joins work evicted during a fast scroll.
// It must not retain the sample or results once the last request finishes.
class _FaceImageKey {
  _FaceAnalysisCache? inFlight;
}

class _FaceAnalysisCache {
  _FaceAnalysisCache(this._key);

  final _FaceImageKey _key;
  static int _sampleCount = 0;
  static int _viewportCount = 0;
  static const _version = 2;
  static const _maxImages = 16;
  static const _maxViewports = 12;

  // The resolver, previews and projections share an immutable byte buffer.
  // Use its identity without holding on to encoded private images in the LRU.
  static final _imageIds = Expando<_FaceImageKey>();
  static final _images = <(int, _FaceImageKey), _FaceAnalysisCache>{};

  /// The immutable buffer's identity, shared with the remount memory below.
  static Object identityOf(Uint8List bytes) =>
      _imageIds[bytes] ??= _FaceImageKey();

  static _FaceAnalysisCache forImage(Uint8List bytes) {
    final id = _imageIds[bytes] ??= _FaceImageKey();
    final key = (_version, id);
    final entry = _images.remove(key) ?? id.inFlight ?? _FaceAnalysisCache(id);
    _images[key] = entry;
    if (_images.length > _maxImages) _images.remove(_images.keys.first);
    return entry;
  }

  Future<_FaceSample?>? _sample;
  final _results = <_FaceViewport, _FaceFeatures>{};
  final _pending = <_FaceViewport, Future<_FaceFeatures?>>{};

  bool hasResult(_FaceViewport viewport) => _results.containsKey(viewport);

  _FaceFeatures result(_FaceViewport viewport) {
    final result = _results.remove(viewport)!;
    _results[viewport] = result;
    return result;
  }

  Future<_FaceSample?> _loadSample(Uint8List bytes) async {
    final sample = await _decodeFaceSample(bytes);
    assert(++_sampleCount > 0);
    // Release a failed decode once, before any waiting viewport resumes.
    // The next explicit request can retry without a per-frame retry loop.
    if (sample == null) _sample = null;
    return sample;
  }

  Future<_FaceFeatures?> analyze(Uint8List bytes, _FaceViewport viewport) {
    if (hasResult(viewport)) return Future.value(result(viewport));
    return _pending.putIfAbsent(viewport, () async {
      _key.inFlight = this;
      _FaceFeatures? features;
      try {
        final sample = await (_sample ??= _loadSample(bytes));
        if (sample != null) {
          features = await compute(_measureFaceViewport, (
            sample: sample,
            viewport: viewport,
          ), debugLabel: 'card image crop luminance');
          assert(++_viewportCount > 0);
        }
      } catch (_) {
        // An unavailable sample or worker result uses the normal fallback.
      } finally {
        _pending.remove(viewport);
        if (_pending.isEmpty) _key.inFlight = null;
      }
      if (features == null) return null;
      _results[viewport] = features;
      if (_results.length > _maxViewports) _results.remove(_results.keys.first);
      return features;
    });
  }
}

/// Reuse the last colours on the first frame after remounting the same crop.
/// Only brightness statistics are retained, never the image or widget keys.
class _FaceInkMemory {
  // Reserve both the wallet and home crop for every startup candidate.
  static const walletPreloadLimit = 8;
  static const _limit = walletPreloadLimit * 2;
  static final _entries = <Object, _FaceFeatures>{};

  static Object key(Uint8List bytes, GalleryFaceCrop crop, bool wallet) => (
    _FaceAnalysisCache.identityOf(bytes),
    wallet,
    crop.scale,
    crop.offsetX,
    crop.offsetY,
  );

  static _FaceFeatures? read(Object key) {
    final value = _entries.remove(key);
    if (value != null) _entries[key] = value;
    return value;
  }

  static void write(Object key, _FaceFeatures? features) {
    _entries.remove(key);
    if (features == null) return;
    _entries[key] = features;
    if (_entries.length > _limit) _entries.remove(_entries.keys.first);
  }
}

class _FaceInk {
  _FaceInk(this.keys, this.darkTitle, this.darkBody, this.overlayAlpha);
  final Map<_FaceField, GlobalKey> keys;
  final bool darkTitle, darkBody;
  final double overlayAlpha;
  Color get title => darkTitle
      ? GalleryCardFace.imageDarkForeground
      : GalleryCardFace.imageForeground;
  Color get primary => darkBody
      ? GalleryCardFace.imageDarkForeground
      : GalleryCardFace.imageForeground;
  Color get secondary => darkBody
      ? GalleryCardFace.imageDarkSecondary
      : GalleryCardFace.imageSecondaryForeground;

  Widget scrim(BuildContext context) {
    Widget layer(double alpha) => ColoredBox(
      key: const ValueKey('face-image-scrim'),
      color: Colors.black.withValues(alpha: alpha),
    );
    final duration = GalleryMotion.duration(context, GalleryMotion.cardScrim);
    if (duration == Duration.zero) return layer(overlayAlpha);
    return TweenAnimationBuilder<double>(
      key: ValueKey((darkTitle, darkBody)),
      duration: duration,
      curve: GalleryMotion.cardScrimCurve,
      tween: Tween<double>(end: overlayAlpha),
      builder: (context, value, _) => layer(value),
    );
  }
}

Widget _faceRegion(_FaceInk? ink, _FaceField field, Widget child) {
  if (ink == null) return child;
  final target = KeyedSubtree(key: ink.keys[field], child: child);
  return field == _FaceField.title || field == _FaceField.amount
      ? Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          heightFactor: 1,
          child: target,
        )
      : target;
}

Widget _withFaceInk(
  GalleryCard card,
  Widget Function(_FaceInk? ink) builder, {
  bool wallet = false,
  VoidCallback? onPrepared,
}) {
  final bytes = card.image;
  if (bytes == null) return builder(null);
  final size = card.imageSize;
  final hasSize = size != null && size.isFinite && !size.isEmpty;
  return _AdaptiveFace(
    bytes: bytes,
    wallet: wallet,
    onPrepared: onPrepared,
    sourceAspect: hasSize ? size.aspectRatio : null,
    crop: !hasSize
        ? const GalleryFaceCrop()
        : wallet
        ? card.listCrop
        : card.detailCrop,
    builder: builder,
  );
}

class _AdaptiveFace extends StatefulWidget {
  const _AdaptiveFace({
    required this.bytes,
    required this.wallet,
    required this.crop,
    required this.sourceAspect,
    required this.builder,
    this.onPrepared,
  });
  final Uint8List bytes;
  final GalleryFaceCrop crop;
  final double? sourceAspect;
  final bool wallet;
  final VoidCallback? onPrepared;
  final Widget Function(_FaceInk? ink) builder;
  @override
  State<_AdaptiveFace> createState() => _AdaptiveFaceState();
}

class _AdaptiveFaceState extends State<_AdaptiveFace> {
  final _keys = {for (final field in _FaceField.values) field: GlobalKey()};
  Timer? _debounce;
  bool _scheduled = false;
  _FaceViewport? _viewport;
  _FaceFeatures? _features;
  _FaceInk? _ink;
  GalleryCardImageStyle? _style;
  late Object _memoryKey;

  @override
  void initState() {
    super.initState();
    _seedMemory();
  }

  void _seedMemory() {
    _memoryKey = _FaceInkMemory.key(widget.bytes, widget.crop, widget.wallet);
    _features = _FaceInkMemory.read(_memoryKey);
  }

  @override
  void didUpdateWidget(_AdaptiveFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.bytes, oldWidget.bytes) ||
        oldWidget.crop != widget.crop ||
        oldWidget.wallet != widget.wallet) {
      _debounce?.cancel();
      _viewport = null;
      _ink = null;
      _seedMemory();
    }
  }

  void _scheduleMeasure() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null ||
          !box.hasSize ||
          box.size.isEmpty ||
          !box.size.isFinite) {
        return;
      }
      Rect? bounds(_FaceField field) {
        final child =
            _keys[field]?.currentContext?.findRenderObject() as RenderBox?;
        if (child == null || !child.hasSize) return null;
        final rect = MatrixUtils.transformRect(
          child.getTransformTo(box),
          Offset.zero & child.size,
        ).intersect(Offset.zero & box.size);
        return rect.isEmpty || !rect.isFinite ? null : rect;
      }

      final crop = widget.crop;
      final viewport = (
        // Debug RenderBox.size retains its owner, which cannot cross isolates.
        size: Size(box.size.width, box.size.height),
        sourceAspect: widget.sourceAspect,
        scale: crop.scale.clamp(1.0, 4.0),
        x: crop.offsetX.clamp(-1.0, 1.0),
        y: crop.offsetY.clamp(-1.0, 1.0),
        wallet: widget.wallet,
        title: bounds(_FaceField.title),
        amount: bounds(_FaceField.amount),
        number: bounds(_FaceField.number),
        date: bounds(_FaceField.date),
        handle: bounds(_FaceField.handle),
        badge: bounds(_FaceField.badge),
      );
      if (viewport == _viewport) return;
      _viewport = viewport;
      _debounce?.cancel();
      final bytes = widget.bytes;
      final cache = _FaceAnalysisCache.forImage(bytes);
      void apply(_FaceFeatures? features) {
        if (!mounted ||
            !identical(bytes, widget.bytes) ||
            viewport != _viewport) {
          return;
        }
        _FaceInkMemory.write(_memoryKey, features);
        if (_features == features) return;
        setState(() {
          _features = features;
          _ink = null;
        });
      }

      final onPrepared = widget.onPrepared;
      if (onPrepared != null) {
        // The image widget and this precache join the same MemoryImage decode.
        // An offstage layout is already settled, so skip the drag debounce.
        unawaited(() async {
          final decoded = precacheImage(
            MemoryImage(bytes),
            context,
            onError: (_, _) {},
          );
          final features = await cache.analyze(bytes, viewport);
          await decoded;
          if (!mounted || viewport != _viewport) return;
          _FaceInkMemory.write(_memoryKey, features);
          onPrepared();
        }());
        return;
      }
      if (cache.hasResult(viewport)) {
        apply(cache.result(viewport));
        return;
      }
      _debounce = Timer(GalleryMotion.instant, () async {
        // The LRU may have rotated while this viewport was debouncing.
        apply(
          await _FaceAnalysisCache.forImage(bytes).analyze(bytes, viewport),
        );
      });
    });
  }

  _FaceInk _resolve(GalleryCardImageStyle style) {
    final f = _features;
    final global =
        style.overlayAlpha + style.range * ((f?.overall ?? .5) * 2 - 1);
    final top = (f?.title ?? 0) * (1 - global),
        bottom = (f?.body ?? 0) * (1 - global);
    final split = f != null && f.separated && (top - bottom).abs() > .34;
    // Compare the correction for a representative tone with each ink.
    bool preferDark(double tone) {
      final minLight = _faceSrgbChannel(
        (GalleryCardFace.imageDarkSecondary.computeLuminance() + .05) * 4.5 -
            .05,
      );
      final maxDark = _faceSrgbChannel(
        (GalleryCardFace.imageSecondaryForeground.computeLuminance() + .05) /
                4.5 -
            .05,
      );
      if (tone >= minLight) return true;
      if (tone <= maxDark) return false;
      return (minLight - tone) / (1 - tone) < (tone - maxDark) / tone;
    }

    final common = preferDark(.35 * top + .65 * bottom);
    final darkTitle = split ? preferDark(top) : common,
        darkBody = split ? preferDark(bottom) : common;
    return _FaceInk(_keys, darkTitle, darkBody, global);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleMeasure();
    final style = Theme.of(context).extension<GalleryTokens>()!.cardImageStyle;
    if (_style != style) {
      _style = style;
      _ink = null;
    }
    final ink = _ink ??= _resolve(style);
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _scheduleMeasure();
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.axis == Axis.horizontal) _scheduleMeasure();
            return false;
          },
          child: widget.builder(ink),
        ),
      ),
    );
  }
}
