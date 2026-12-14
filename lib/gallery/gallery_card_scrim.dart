part of 'gallery_app.dart';

const _faceImageMatte = Color(0xff242424);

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
  Float32List luma,
});

typedef _FacePatch = ({
  Rect rect,
  double darkest,
  double brightest,
  bool title,
});
typedef _FaceFeatures = ({
  double overall,
  double title,
  double body,
  bool separated,
  List<_FacePatch> patches,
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
  final luma = Float32List(luminance.length);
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
    // Weighted sRGB is a conservative lower bound when blending toward white.
    luma[i] = .2126 * r + .7152 * g + .0722 * b;
  }
  return (
    width: input.width,
    height: input.height,
    aspect: input.aspect,
    luminance: luminance,
    luma: luma,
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

// Choose ink from the distribution under the text, not the brightest pixel
// anywhere in a full-width band. Only the nearby patch needs peak protection.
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
  final patches = <_FacePatch>[];
  void sampleRect(Rect rect, _FaceDistribution group, {bool protect = true}) {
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
    var low = 1.0, high = 0.0;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final i = y * sample.width + x;
        group.add(sample.luminance[i]);
        if (protect) {
          low = math.min(low, sample.luma[i]);
          high = math.max(high, sample.luminance[i]);
        }
      }
    }
    if (protect) {
      patches.add((
        rect: rect,
        darkest: low,
        brightest: high,
        title: group == title,
      ));
    }
  }

  sampleRect(Offset.zero & v.size, overall, protect: false);
  void field(Rect? bounds, _FaceDistribution group) {
    if (bounds == null) return;
    for (double x = bounds.left; x < bounds.right; x += 12) {
      for (double y = bounds.top; y < bounds.bottom; y += 12) {
        sampleRect(
          Rect.fromLTRB(
            x,
            y,
            math.min(bounds.right, x + 12),
            math.min(bounds.bottom, y + 12),
          ),
          group,
        );
      }
    }
  }

  field(v.title, title);
  field(v.amount, body);
  field(v.number, body);
  field(v.date, body);
  // Protect the dots, not the surrounding touch target.
  if (v.handle case final handle?) {
    field(Rect.fromCenter(center: handle.center, width: 20, height: 24), body);
  }
  field(v.badge, body);
  return (
    overall: overall.brightness,
    title: title.brightness,
    body: body.brightness,
    separated:
        !v.wallet &&
        v.amount != null &&
        v.title != null &&
        // Allow the two inks only when neither halo reaches the other text.
        v.amount!.top - v.title!.bottom >= 48,
    patches: patches,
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
  static Object identityOf(Uint8List bytes) => _imageIds[bytes] ??= _FaceImageKey();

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

/// The last protection resolved for an unchanged image and crop. A face that
/// remounts (page refresh, tab return) paints the same mask on its first frame
/// instead of showing bare artwork until the post-frame measure returns.
class _FaceInkMemory {
  static const _limit = 8;
  static final _entries =
      <Object, ({_FaceViewport viewport, _FaceFeatures? features})>{};

  static Object key(Uint8List bytes, GalleryFaceCrop crop, bool wallet) => (
    _FaceAnalysisCache.identityOf(bytes),
    wallet,
    crop.scale,
    crop.offsetX,
    crop.offsetY,
  );

  static ({_FaceViewport viewport, _FaceFeatures? features})? read(Object key) {
    final value = _entries.remove(key);
    if (value != null) _entries[key] = value;
    return value;
  }

  static void write(
    Object key,
    _FaceViewport viewport,
    _FaceFeatures? features,
  ) {
    _entries.remove(key);
    _entries[key] = (viewport: viewport, features: features);
    if (_entries.length > _limit) _entries.remove(_entries.keys.first);
  }
}

// Signed mesh: white behind dark ink, black behind light ink. A six-dp
// lattice gives a smooth 2-D falloff without a blur layer or additive halos.
class _FaceMask {
  _FaceMask(this.global, this.size, this.columns, this.rows, this.alpha);
  final double global;
  final Size size;
  final int columns, rows;
  final Float32List alpha;

  static _FaceMask resolve(
    double global,
    Size size,
    List<_FacePatch> patches,
    bool darkTitle,
    bool darkBody,
  ) {
    final columns = (size.width / 6).ceil().clamp(1, 160);
    final rows = (size.height / 6).ceil().clamp(1, 160);
    final values = Float32List((columns + 1) * (rows + 1));
    final dx = size.width / columns, dy = size.height / rows;
    final whiteLimit =
        (GalleryCardFace.imageSecondaryForeground.computeLuminance() + .05) /
            4.5 -
        .05;
    final blackLimit = _faceSrgbChannel(
      (GalleryCardFace.imageDarkSecondary.computeLuminance() + .05) * 4.5 - .05,
    );
    for (final patch in patches) {
      final dark = patch.title ? darkTitle : darkBody;
      final low = patch.darkest * (1 - global);
      final needed = dark
          ? (low >= blackLimit ? 0.0 : (blackLimit - low) / (1 - low))
          : (patch.brightest <= whiteLimit
                ? 0.0
                : 1 -
                      _faceSrgbChannel(whiteLimit / patch.brightest) /
                          (1 - global));
      if (needed <= 0) continue;
      final amount = (needed + 1 / 255).clamp(0.0, 1.0);
      // All four vertices around a text pixel must provide its minimum.
      final rect = patch.rect.inflate(math.max(dx, dy));
      const feather = 34.0;
      final left = math.max(0, ((rect.left - feather) / dx).floor());
      final right = math.min(columns, ((rect.right + feather) / dx).ceil());
      final top = math.max(0, ((rect.top - feather) / dy).floor());
      final bottom = math.min(rows, ((rect.bottom + feather) / dy).ceil());
      for (var y = top; y <= bottom; y++) {
        final vy = math.max(
          0.0,
          math.max(rect.top - y * dy, y * dy - rect.bottom),
        );
        for (var x = left; x <= right; x++) {
          final vx = math.max(
            0.0,
            math.max(rect.left - x * dx, x * dx - rect.right),
          );
          final distance = math.sqrt(vx * vx + vy * vy) / feather;
          if (distance >= 1) continue;
          final a = amount * (1 - distance * distance * (3 - 2 * distance));
          final index = y * (columns + 1) + x;
          if (a > values[index].abs()) values[index] = dark ? a : -a;
        }
      }
    }
    return _FaceMask(global, size, columns, rows, values);
  }
}

class _FaceMaskTween extends Tween<_FaceMask> {
  _FaceMaskTween({required super.end});
  @override
  _FaceMask lerp(double t) {
    final a = begin!, b = end!;
    if (a.size != b.size) return b;
    final values = Float32List(b.alpha.length);
    for (var i = 0; i < values.length; i++) {
      values[i] = lerpDouble(a.alpha[i], b.alpha[i], t)!;
    }
    return _FaceMask(
      lerpDouble(a.global, b.global, t)!,
      b.size,
      b.columns,
      b.rows,
      values,
    );
  }
}

class _FaceProtectionPainter extends CustomPainter {
  _FaceProtectionPainter(this.mask);
  final _FaceMask mask;
  @override
  void paint(Canvas canvas, Size size) {
    if (!mask.alpha.any((a) => a != 0)) return;
    // Keep the per-frame buffers flat: no Offset/Color/List per vertex.
    final stride = mask.columns + 1;
    final points = Float32List(mask.alpha.length * 2);
    final colors = Int32List(mask.alpha.length);
    // The 160 x 160 grid cap also keeps every index within 16 bits.
    final indices = Uint16List(mask.columns * mask.rows * 6);
    var index = 0;
    for (var y = 0; y <= mask.rows; y++) {
      for (var x = 0; x <= mask.columns; x++) {
        final i = y * stride + x;
        points[2 * i] = x * size.width / mask.columns;
        points[2 * i + 1] = y * size.height / mask.rows;
        final a = mask.alpha[i];
        colors[i] = ((a.abs() * 255).round() << 24) | (a > 0 ? 0xffffff : 0);
        if (x < mask.columns && y < mask.rows) {
          indices[index++] = i;
          indices[index++] = i + 1;
          indices[index++] = i + stride;
          indices[index++] = i + stride;
          indices[index++] = i + 1;
          indices[index++] = i + stride + 1;
        }
      }
    }
    final mesh = ui.Vertices.raw(
      ui.VertexMode.triangles,
      points,
      colors: colors,
      indices: indices,
    );
    canvas.drawVertices(mesh, BlendMode.dst, Paint());
    mesh.dispose();
  }

  @override
  bool shouldRepaint(_FaceProtectionPainter oldDelegate) =>
      oldDelegate.mask != mask;
}

class _FaceInk {
  _FaceInk(this.keys, this.darkTitle, this.darkBody, this.mask);
  final Map<_FaceField, GlobalKey> keys;
  final bool darkTitle, darkBody;
  final _FaceMask? mask;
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
    Widget layer(_FaceMask? value) => ColoredBox(
      key: const ValueKey('face-image-scrim'),
      color: Colors.black.withValues(alpha: value?.global ?? 0),
      child: value == null
          ? null
          : CustomPaint(painter: _FaceProtectionPainter(value)),
    );
    final duration = GalleryMotion.duration(context, GalleryMotion.cardScrim);
    if (mask == null || duration == Duration.zero) return layer(mask);
    // A polarity change must replace ink and protection atomically rather
    // than animating through grey-on-grey text.
    return TweenAnimationBuilder<_FaceMask>(
      key: ValueKey((darkTitle, darkBody)),
      duration: duration,
      curve: GalleryMotion.cardScrimCurve,
      tween: _FaceMaskTween(end: mask!),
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
}) {
  final bytes = card.image;
  if (bytes == null) return builder(null);
  final size = card.imageSize;
  final hasSize = size != null && size.isFinite && !size.isEmpty;
  return _AdaptiveFace(
    bytes: bytes,
    wallet: wallet,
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
  });
  final Uint8List bytes;
  final GalleryFaceCrop crop;
  final double? sourceAspect;
  final bool wallet;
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
  Object? _memoryKey;
  ({_FaceViewport viewport, _FaceFeatures? features})? _remembered;

  @override
  void initState() {
    super.initState();
    _seedMemory();
  }

  void _seedMemory() {
    _memoryKey = _FaceInkMemory.key(widget.bytes, widget.crop, widget.wallet);
    _remembered = _FaceInkMemory.read(_memoryKey!);
  }

  @override
  void didUpdateWidget(_AdaptiveFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.bytes, oldWidget.bytes) ||
        oldWidget.crop != widget.crop ||
        oldWidget.wallet != widget.wallet) {
      _debounce?.cancel();
      _features = null;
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
      // Remember the geometry immediately; a remount can protect its very
      // first frame while the sample is still resolving.
      _remember(viewport, _features);
      _debounce?.cancel();
      final bytes = widget.bytes;
      final cache = _FaceAnalysisCache.forImage(bytes);
      void apply(_FaceFeatures? features) {
        if (!mounted ||
            !identical(bytes, widget.bytes) ||
            viewport != _viewport) {
          return;
        }
        _remember(viewport, features);
        setState(() {
          _features = features;
          _ink = null;
        });
      }

      if (cache.hasResult(viewport)) {
        final cached = cache.result(viewport);
        _remember(viewport, cached);
        apply(cached);
        return;
      }
      // Hold the last valid contrast while a crop gesture is in progress.
      if (_ink?.mask == null) {
        setState(() => _ink = null);
      }
      _debounce = Timer(GalleryMotion.instant, () async {
        // The LRU may have rotated while this viewport was debouncing.
        apply(
          await _FaceAnalysisCache.forImage(bytes).analyze(bytes, viewport),
        );
      });
    });
  }

  void _remember(_FaceViewport viewport, _FaceFeatures? features) {
    final key = _memoryKey;
    if (key == null) return;
    _remembered = (viewport: viewport, features: features);
    _FaceInkMemory.write(key, viewport, features);
  }

  _FaceInk _resolve(GalleryCardImageStyle style) {
    // Before the post-frame measure runs, reuse the mask resolved for the same
    // image and crop so a remount never paints bare artwork first.
    final reused = _viewport == null ? _remembered : null;
    final v = _viewport ?? reused?.viewport;
    if (v == null) return _FaceInk(_keys, false, false, null);
    final f = _viewport == null ? reused?.features : _features;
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
    // Until the sample arrives (or decoding fails), protect only the fields.
    final patches =
        f?.patches ??
        [
          for (final rect in [
            v.title,
            v.amount,
            v.number,
            v.date,
            v.handle,
            v.badge,
          ])
            if (rect != null)
              (
                rect: rect,
                darkest: 0.0,
                brightest: 1.0,
                title: rect == v.title,
              ),
        ];
    return _FaceInk(
      _keys,
      darkTitle,
      darkBody,
      _FaceMask.resolve(global, v.size, patches, darkTitle, darkBody),
    );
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
