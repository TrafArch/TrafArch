part of 'gallery_app.dart';

const _faceImageMatte = Color(0xff242424);
const _faceImageTextShadows = [
  Shadow(color: Color(0x73000000), offset: Offset(0, 1), blurRadius: 3),
];

typedef _FaceViewport = ({
  double aspect,
  double? sourceAspect,
  double scale,
  double x,
  double y,
  bool wallet,
});

typedef _FaceLuminance = ({double mean, double percentile, double peak});
typedef _FaceLocalLuminance = ({
  _FaceLuminance title,
  _FaceLuminance balance,
  _FaceLuminance information,
});
typedef _FaceFeatures = ({_FaceLuminance overall, _FaceLocalLuminance local});
typedef _FaceSample = ({
  int width,
  int height,
  double aspect,
  Float32List luminance,
  _FaceLuminance overall,
});

// Normalized text bands on the full face and compact wallet surfaces. Sample
// across the width to include wrapped text and the wallet's trailing metadata.
const _fullFaceBands = [(0.0, .36), (.56, .82), (.76, 1.0)];
const _walletFaceBands = [(0.0, .42), (.32, .64), (.64, 1.0)];

double _faceLinearChannel(double value) => value <= .04045
    ? value / 12.92
    : math.pow((value + .055) / 1.055, 2.4).toDouble();

double _faceSrgbChannel(double value) => value <= .0031308
    ? value * 12.92
    : 1.055 * math.pow(value, 1 / 2.4).toDouble() - .055;

_FaceLuminance _summarizeFaceLuminance(
  Float32List luminance,
  int stride,
  int left,
  int top,
  int right,
  int bottom,
  double percentile,
) {
  const buckets = 64;
  final histogram = List<int>.filled(buckets, 0);
  var total = 0.0;
  var peak = 0.0;
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      final value = luminance[y * stride + x];
      total += value;
      peak = math.max(peak, value);
      histogram[(value * (buckets - 1)).round()]++;
    }
  }
  final count = (right - left) * (bottom - top);
  final rank = (count * percentile).ceil();
  var seen = 0;
  var bucket = 0;
  while ((seen += histogram[bucket]) < rank) {
    bucket++;
  }
  return (mean: total / count, percentile: bucket / (buckets - 1), peak: peak);
}

_FaceSample _measureFaceSample(
  ({Uint8List rgba, int width, int height, double aspect}) input,
) {
  final luminance = Float32List(input.width * input.height);
  final rgba = input.rgba;
  for (var i = 0; i < luminance.length; i++) {
    final pixel = i * 4;
    // The engine returns premultiplied sRGB. Match the neutral backing used
    // for translucent artwork and image load failures.
    final matte = (1 - rgba[pixel + 3] / 255) * _faceImageMatte.r;
    luminance[i] =
        .2126 * _faceLinearChannel(rgba[pixel] / 255 + matte) +
        .7152 * _faceLinearChannel(rgba[pixel + 1] / 255 + matte) +
        .0722 * _faceLinearChannel(rgba[pixel + 2] / 255 + matte);
  }
  return (
    width: input.width,
    height: input.height,
    aspect: input.aspect,
    luminance: luminance,
    overall: _summarizeFaceLuminance(
      luminance,
      input.width,
      0,
      0,
      input.width,
      input.height,
      .75,
    ),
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

_FaceFeatures _measureFaceViewport(
  ({_FaceSample sample, _FaceViewport viewport}) input,
) {
  final sample = input.sample;
  final viewport = input.viewport;
  final window = Size(viewport.aspect, 1);
  final image = _faceImageRect(
    window,
    Size(viewport.sourceAspect ?? sample.aspect, 1),
    GalleryFaceCrop(
      scale: viewport.scale,
      offsetX: viewport.x,
      offsetY: viewport.y,
    ),
  );
  final widthScale = sample.width / image.width;
  final heightScale = sample.height / image.height;
  final left = (-image.left * widthScale).floor().clamp(0, sample.width - 1);
  final right = ((window.width - image.left) * widthScale).ceil().clamp(
    left + 1,
    sample.width,
  );
  _FaceLuminance band((double, double) band) {
    final top = ((band.$1 - image.top) * heightScale).floor().clamp(
      0,
      sample.height - 1,
    );
    final bottom = ((band.$2 - image.top) * heightScale).ceil().clamp(
      top + 1,
      sample.height,
    );
    return _summarizeFaceLuminance(
      sample.luminance,
      sample.width,
      left,
      top,
      right,
      bottom,
      .90,
    );
  }

  final bands = viewport.wallet ? _walletFaceBands : _fullFaceBands;
  return (
    overall: sample.overall,
    local: (
      title: band(bands[0]),
      balance: band(bands[1]),
      information: band(bands[2]),
    ),
  );
}

class _FaceAnalysisCache {
  static const _version = 1;
  static const _maxImages = 16;
  static const _maxViewports = 12;

  // The resolver, previews and projections share an immutable byte buffer.
  // Use its identity without holding on to encoded private images in the LRU.
  static final _imageIds = Expando<Object>();
  static final _images = <(int, Object), _FaceAnalysisCache>{};

  static _FaceAnalysisCache forImage(Uint8List bytes) {
    final key = (_version, _imageIds[bytes] ??= Object());
    final entry = _images.remove(key) ?? _FaceAnalysisCache();
    _images[key] = entry;
    if (_images.length > _maxImages) _images.remove(_images.keys.first);
    return entry;
  }

  Future<_FaceSample?>? _sample;
  final _results = <_FaceViewport, _FaceFeatures?>{};
  final _pending = <_FaceViewport, Future<_FaceFeatures?>>{};

  bool hasResult(_FaceViewport viewport) => _results.containsKey(viewport);

  _FaceFeatures? result(_FaceViewport viewport) {
    final result = _results.remove(viewport);
    _results[viewport] = result;
    return result;
  }

  Future<_FaceFeatures?> analyze(Uint8List bytes, _FaceViewport viewport) {
    if (hasResult(viewport)) return Future.value(result(viewport));
    return _pending.putIfAbsent(viewport, () async {
      _FaceFeatures? features;
      try {
        final sample = await (_sample ??= _decodeFaceSample(bytes));
        if (sample != null) {
          features = await compute(_measureFaceViewport, (
            sample: sample,
            viewport: viewport,
          ), debugLabel: 'card image crop luminance');
        }
      } catch (_) {
        // An unavailable sample or worker result uses the normal fallback.
      } finally {
        _pending.remove(viewport);
      }
      _results[viewport] = features;
      if (_results.length > _maxViewports) _results.remove(_results.keys.first);
      return features;
    });
  }
}

double _faceScrimCorrection(
  double lightness,
  double low,
  double high,
  double limit,
) {
  final t = ((lightness - low) / (high - low)).clamp(0.0, 1.0);
  return limit * (2 * t * t * (3 - 2 * t) - 1);
}

double _combineFaceScrim(double global, double local) =>
    1 - (1 - global) * (1 - local);

double _faceContrastAlpha(double backgroundPeak) {
  const target = 4.5;
  final foreground = GalleryCardFace.imageSecondaryForeground
      .computeLuminance();
  final limit = (foreground + .05) / target - .05;
  if (backgroundPeak <= limit) return 0;
  // For sRGB source-over black, using white attenuation is conservative for
  // saturated channels too. Reserve one 8-bit alpha step for quantization.
  return 1 - _faceSrgbChannel(limit / backgroundPeak) + 1 / 255;
}

LinearGradient _faceScrimGradient(
  GalleryCardImageStyle style,
  _FaceFeatures? features,
  bool wallet,
) {
  final overall = features?.overall;
  final global =
      style.overlayAlpha +
      (overall == null
          ? 0
          : _faceScrimCorrection(
              _faceSrgbChannel(.75 * overall.mean + .25 * overall.percentile),
              .22,
              .78,
              .05,
            ));
  double textAlpha(double base, _FaceLuminance? region) {
    final correction = region == null
        ? 0.0
        : _faceScrimCorrection(
            _faceSrgbChannel(.4 * region.mean + .6 * region.percentile),
            .25,
            .80,
            .08,
          );
    final styled = _combineFaceScrim(
      global,
      (base + correction).clamp(0.0, 1.0),
    );
    // A bounded local floor protects text even on white images, including
    // while analysis is pending. It leaves the global and middle layers alone.
    return math
        .max(styled, _faceContrastAlpha(region?.peak ?? 1))
        .clamp(0.0, .76);
  }

  final top = textAlpha(style.topAlpha, features?.local.title);
  final balance = textAlpha(style.bottomAlpha, features?.local.balance);
  final info = textAlpha(style.bottomAlpha, features?.local.information);
  final middle = _combineFaceScrim(global, style.middleAlpha);
  final stops = wallet
      ? const [0.0, .26, .32, .42, .58, .64, .72, 1.0]
      : const [0.0, .36, .46, .49, .56, .72, .76, .82, 1.0];
  final alphas = wallet
      ? [
          top,
          top,
          math.max(top, balance),
          math.max(top, balance),
          balance,
          math.max(balance, info),
          info,
          info,
        ]
      : [
          top,
          top,
          middle,
          middle,
          balance,
          balance,
          math.max(balance, info),
          info,
          info,
        ];
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [for (final alpha in alphas) Colors.black.withValues(alpha: alpha)],
    stops: stops,
  );
}

class _FaceImageScrim extends StatefulWidget {
  const _FaceImageScrim({required this.bytes, required this.viewport});

  final Uint8List bytes;
  final _FaceViewport viewport;

  @override
  State<_FaceImageScrim> createState() => _FaceImageScrimState();
}

class _FaceImageScrimState extends State<_FaceImageScrim> {
  Timer? _debounce;
  _FaceFeatures? _features;

  @override
  void initState() {
    super.initState();
    _scheduleAnalysis();
  }

  @override
  void didUpdateWidget(_FaceImageScrim oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes) ||
        oldWidget.viewport != widget.viewport) {
      _scheduleAnalysis();
    }
  }

  void _scheduleAnalysis() {
    _debounce?.cancel();
    final bytes = widget.bytes;
    final viewport = widget.viewport;
    final cache = _FaceAnalysisCache.forImage(bytes);
    if (cache.hasResult(viewport)) {
      _features = cache.result(viewport);
      return;
    }
    _features = null;
    // Wait for the crop/aspect to settle instead of analyzing each drag frame.
    _debounce = Timer(GalleryMotion.instant, () async {
      final features = await cache.analyze(bytes, viewport);
      if (mounted &&
          identical(bytes, widget.bytes) &&
          viewport == widget.viewport) {
        setState(() => _features = features);
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).extension<GalleryTokens>()!.cardImageStyle;
    final decoration = BoxDecoration(
      gradient: _faceScrimGradient(style, _features, widget.viewport.wallet),
    );
    const key = ValueKey('face-image-scrim');
    final duration = GalleryMotion.duration(context, GalleryMotion.cardScrim);
    if (duration == Duration.zero) {
      return DecoratedBox(key: key, decoration: decoration);
    }
    return TweenAnimationBuilder<Decoration>(
      duration: duration,
      curve: GalleryMotion.cardScrimCurve,
      tween: DecorationTween(end: decoration),
      builder: (context, value, _) => DecoratedBox(key: key, decoration: value),
    );
  }
}
