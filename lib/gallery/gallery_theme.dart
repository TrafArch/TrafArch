import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'gallery_chart_palette.dart';
import 'gallery_color_engine.dart';
import 'gallery_color_space.dart';
import 'gallery_design.dart';
import 'gallery_motion.dart';

const galleryStartupColorTimeout = Duration(milliseconds: 400);

/// The consent animation and the main UI resolve exactly the same system tones.
Future<GalleryMonetColors?> readGallerySystemMonet() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
  try {
    final colors = await DynamicColorPlugin.channel.invokeMethod<Object?>(
      DynamicColorPlugin.methodName,
    );
    return colors is List<int> ? galleryMonetColorsFromList(colors) : null;
  } catch (_) {
    // A missing plugin or an invalid vendor palette uses the Indigo fallback.
    return null;
  }
}

@immutable
class GalleryTokens extends ThemeExtension<GalleryTokens> {
  GalleryTokens({
    required ColorScheme scheme,
    this.dynamic = false,
    this.highContrast = false,
    this._success,
    this._warning,
    this._info,
    this.elevationDarkness,
    GallerySchemeTokens? roles,
    this._cardChart,
    this._canvasChart,
  }) : roles = roles ?? GallerySchemeTokens.fromScheme(scheme);

  ColorScheme get scheme => roles.scheme;

  /// Four-layer Canvas / Surface / Surface Container / Outline roles from the
  /// Monet Adaptive Canvas spec. Derived getters below keep the existing
  /// component vocabulary (`bg`, `surface2`, `raised`, `line`) compatible.
  final GallerySchemeTokens roles;
  final bool dynamic, highContrast;
  final Color? _success, _warning, _info;
  final GalleryChartPalette? _cardChart, _canvasChart;
  final double? elevationDarkness;
  double get _depth => elevationDarkness ?? (dark ? 1 : 0);
  double _shadowAlpha(double light, double dark) =>
      light + (dark - light) * _depth;
  bool get dark => scheme.brightness == Brightness.dark;

  /// Level 1: page background. Always the generated or preset Canvas.
  Color get canvas => roles.canvas;
  Color get bg => canvas;

  /// Level 2: content cards, dialogs and floating navigation.
  Color get surface => roles.surface;

  /// Level 3: secondary regions, selected states and auxiliary containers.
  Color get surface2 => roles.surfaceContainer;
  Color get surfaceContainerLow => roles.surfaceContainerLow;
  Color get surfaceContainer => roles.surfaceContainer;
  Color get surfaceContainerHigh => roles.surfaceContainerHigh;

  /// Level 4: borders and dividers. Three tiers stay distinct so callers can
  /// choose a soft divider or a structural outline without inventing colors.
  Color get line => roles.outlineSoft;
  Color get outlineSoft => roles.outlineSoft;
  Color get outline => roles.outline;

  Color get raised => roles.surfaceElevated;
  Color get segmentTrack => surfaceContainerLow;
  Color get dockedNavigationSurface => surface;
  Color get feedbackSurface => raised;
  Color get updateCountdownFill => _statusContainer(action);
  Color get successContainer => _statusContainer(ok);
  Color get onSuccessContainer => _onStatusContainer(ok, successContainer);
  Color get warningContainer => _statusContainer(warn);
  Color get onWarningContainer => _onStatusContainer(warn, warningContainer);
  Color _statusContainer(Color color) =>
      Color.alphaBlend(color.withValues(alpha: .12), feedbackSurface);
  Color _onStatusContainer(Color color, Color container) =>
      GalleryColorEngine.readable(color, container, target: _textContrast);

  double get _textContrast => highContrast ? 7 : 4.5;

  /// Neutrals are checked against the extreme surface once, so every component
  /// that paints text on Canvas, Surface or a container keeps 4.5:1.
  Color get text => roles.onSurface;
  Color get muted => roles.onSurfaceVariant;

  /// Decorative hints only. Use [muted] for secondary information.
  Color get mutedText =>
      Color.lerp(muted.withValues(alpha: .4), const Color(0xff8995a1), _depth)!;

  /// Disabled labels use their own neutral instead of fading the active color.
  Color get disabledText =>
      dark ? const Color(0xff697582) : const Color(0xffa6afb8);

  Color get inputContainer => surfaceContainer;
  Color get inputForeground => text;
  Color get inputHint => muted;
  Color get inputIcon => muted;
  Color get inputOutline => outlineSoft;
  Color get inputFocusedOutline => action;
  Color get inputDisabled =>
      GalleryColorEngine.readable(disabledText, inputContainer, target: 3);
  Color get inputCursor => action;

  /// Card-face semantic roles (spec 2.5 §3.2). Every list, detail and home
  /// card reads text through these instead of deciding by page.
  Color get cardSurface => surface;
  Color get cardTextPrimary => text;
  Color get cardTextSecondary => muted;
  Color get cardDivider => roles.outlineSoft;

  Color get tone => roles.primaryContainer;
  Color get onTone => roles.onPrimaryContainer;
  Color get action => roles.primary;
  Color get onAction => roles.onPrimary;
  Color get secondary => scheme.secondary;
  Color get secondaryContainer => scheme.secondaryContainer;
  Color get onSecondaryContainer => scheme.onSecondaryContainer;
  Color get accent => scheme.tertiary;
  Color get accentContainer => scheme.tertiaryContainer;
  Color get onAccentContainer => scheme.onTertiaryContainer;
  Color get control => scheme.primary;
  Color get thumb => scheme.onPrimary;
  Color get danger => scheme.error;
  Color get dangerContainer => scheme.errorContainer;
  Color get onDangerContainer => scheme.onErrorContainer;
  Color get dangerFill => scheme.error;
  Color get onDangerFill => scheme.onError;
  late final Color ok =
      _success ??
      GalleryColorEngine.readable(GallerySemantic.success, roles.textSurface);
  late final Color warn =
      _warning ??
      GalleryColorEngine.readable(GallerySemantic.warning, roles.textSurface);
  late final Color info =
      _info ??
      GalleryColorEngine.readable(GallerySemantic.info, roles.textSurface);

  late final GalleryChartPalette cardChart = _cardChart ?? _chartFor(surface);
  late final GalleryChartPalette canvasChart =
      _canvasChart ?? _chartFor(canvas);

  GalleryChartPalette _chartFor(Color surface) {
    final seed = GalleryColorSpace.toHct(action);
    return GalleryChartPaletteGenerator.generate((
      hue: seed.hue,
      chroma: seed.chroma,
      surface: surface,
      tooltipSurface: raised,
      highContrast: highContrast,
    ));
  }

  /// Generic trip badge colors when the visual pack has no matching route.
  Color get tripBadgeRail =>
      dark ? const Color(0xff2b3658) : const Color(0xffe3e8ff);
  Color get tripBadgeOnRail =>
      dark ? const Color(0xffdce3ff) : const Color(0xff101d50);
  Color get tripBadgeBus =>
      dark ? const Color(0xffbcc8f0) : const Color(0xff101d50);
  Color get tripBadgeOnBus => dark ? const Color(0xff102c4d) : Colors.white;

  static GalleryTokens forPalette(
    String palette, {
    required bool dark,
    Color? monetSeed,
    GalleryMonetColors? monet,
    bool highContrast = false,
    bool tintedSurfaces = false,
  }) {
    monet ??= monetSeed == null
        ? null
        : (primary: monetSeed, secondary: null, tertiary: null);
    final colors = GalleryColorEngine.generate(
      GalleryThemeSpec.byId(palette),
      dark: dark,
      monet: monet,
      highContrast: highContrast,
    );
    var roles = colors.roles;
    if (tintedSurfaces && !highContrast) {
      // Give the material room to show through even over a very bright or
      // dark image. Keep the canvas, palette and foreground hierarchy intact.
      final ink = dark ? Colors.white : Colors.black;
      roles = GallerySchemeTokens(
        roles.scheme.copyWith(
          onSurface: Color.lerp(roles.onSurface, ink, .40),
          onSurfaceVariant: Color.lerp(roles.onSurfaceVariant, ink, .50),
        ),
        roles.canvas,
        roles.outline,
      );
    }
    return GalleryTokens(
      scheme: roles.scheme,
      dynamic: monet != null,
      highContrast: highContrast,
      roles: roles,
      success: colors.success,
      warning: colors.warning,
      info: colors.info,
      cardChart: colors.cardChart,
      canvasChart: colors.canvasChart,
    );
  }

  /// Shadows stay neutral and restrained; they never tint the page with the
  /// action hue. Dark mode replaces light shadows with a 1dp border upstream.
  Color get _shadow =>
      Color.lerp(const Color(0xff14202e), const Color(0xff000000), _depth)!;
  BorderSide? get floatingNavigationBorder => _depth == 0
      ? null
      : BorderSide(color: Colors.white.withValues(alpha: .24 * _depth));
  List<BoxShadow> get floatingNavigationShadows => _depth == 1
      ? const []
      : [
          BoxShadow(
            color: _shadow.withValues(alpha: .16 * (1 - _depth)),
            offset: const Offset(0, 2),
            blurRadius: 10,
          ),
          BoxShadow(
            color: _shadow.withValues(alpha: .14 * (1 - _depth)),
            offset: const Offset(0, 8),
            blurRadius: 24,
          ),
        ];
  List<BoxShadow> shadows(GalleryElevation level) => switch (level) {
    GalleryElevation.flat => const [],
    GalleryElevation.card => [
      BoxShadow(
        color: _shadow.withValues(alpha: _shadowAlpha(.07, .18)),
        offset: const Offset(0, 2),
        blurRadius: 8,
      ),
    ],
    GalleryElevation.floating => [
      BoxShadow(
        color: _shadow.withValues(alpha: _shadowAlpha(.14, .32)),
        offset: const Offset(0, 3),
        blurRadius: 8,
      ),
      BoxShadow(
        color: _shadow.withValues(alpha: _shadowAlpha(.17, .40)),
        offset: const Offset(0, 12),
        blurRadius: 28,
      ),
    ],
    GalleryElevation.modal => [
      BoxShadow(
        color: _shadow.withValues(alpha: _shadowAlpha(.16, .35)),
        offset: const Offset(0, 6),
        blurRadius: 18,
      ),
      BoxShadow(
        color: _shadow.withValues(alpha: _shadowAlpha(.20, .50)),
        offset: const Offset(0, 20),
        blurRadius: 48,
      ),
    ],
  };

  ThemeData theme() {
    final feedback = WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.pressed)) return Colors.transparent;
      if (states.contains(WidgetState.focused)) {
        return action.withValues(alpha: .12);
      }
      if (states.contains(WidgetState.hovered)) {
        return action.withValues(alpha: .04);
      }
      return Colors.transparent;
    });
    final flatButton = ButtonStyle(
      elevation: const WidgetStatePropertyAll(0),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      overlayColor: feedback,
      splashFactory: NoSplash.splashFactory,
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled) ? disabledText : null,
      ),
      textStyle: WidgetStatePropertyAll(GalleryTypography.button),
    );
    final actionButton = flatButton.copyWith(
      shape: const WidgetStatePropertyAll(GalleryGeometry.buttonShape),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvas,
      canvasColor: canvas,
      cardColor: surface,
      fontFamily: 'sans-serif',
      extensions: [this],
      textTheme: GalleryTypography.theme.apply(
        bodyColor: text,
        displayColor: text,
      ),
      iconTheme: IconThemeData(color: muted, size: 20),
      dividerTheme: DividerThemeData(color: line, space: 1, thickness: 1),
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      textButtonTheme: TextButtonThemeData(style: actionButton),
      filledButtonTheme: FilledButtonThemeData(style: actionButton),
      outlinedButtonTheme: OutlinedButtonThemeData(style: actionButton),
      elevatedButtonTheme: ElevatedButtonThemeData(style: actionButton),
      iconButtonTheme: IconButtonThemeData(style: flatButton),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Color.lerp(surface, inputContainer, _depth),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: outlineSoft),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: outlineSoft),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: action, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: danger, width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: danger, width: 1.5),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: raised,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: raised,
        modalBackgroundColor: raised,
        surfaceTintColor: Colors.transparent,
      ),
      switchTheme: SwitchThemeData(
        overlayColor: feedback,
        trackColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? control : surface2,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? thumb : muted,
        ),
      ),
    );
  }

  @override
  GalleryTokens copyWith() => this;

  @override
  GalleryTokens lerp(covariant GalleryTokens? other, double t) {
    if (other == null || t <= 0) return this;
    if (t >= 1) return other;
    final roles = GallerySchemeTokens.lerp(this.roles, other.roles, t);
    final textSurface = roles.textSurface;
    Color status(Color a, Color b) => GalleryColorEngine.readable(
      GalleryColorSpace.lerp(a, b, t),
      textSurface,
    );
    return GalleryTokens(
      scheme: roles.scheme,
      roles: roles,
      dynamic: other.dynamic,
      highContrast: other.highContrast,
      success: status(ok, other.ok),
      warning: status(warn, other.warn),
      info: status(info, other.info),
      cardChart: GalleryChartPalette.lerp(cardChart, other.cardChart, t),
      canvasChart: GalleryChartPalette.lerp(canvasChart, other.canvasChart, t),
      elevationDarkness: _depth + (other._depth - _depth) * t,
    );
  }
}

/// The root selects the target for system brightness and contrast. This tween
/// applies the same perceived colours to Material widgets and Gallery tokens
/// while keeping the existing navigator and its routes mounted.
class GalleryThemeTransition extends StatelessWidget {
  const GalleryThemeTransition({
    super.key,
    required this.builder,
    required this.child,
  });

  final Widget Function(GalleryTokens tokens, Widget child) builder;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final target = Theme.of(context);
    final tokens = target.extension<GalleryTokens>()!;
    final duration = GalleryMotion.duration(context, GalleryMotion.themeColors);
    return TweenAnimationBuilder<_ThemeTarget>(
      tween: _GalleryThemeTween((
        tokens: tokens,
        instant: duration == Duration.zero,
      )),
      duration: duration,
      curve: GalleryMotion.themeColorCurve,
      builder: (context, current, child) {
        final sample = current.tokens;
        return Theme(
          data: identical(sample, tokens) ? target : sample.theme(),
          child: builder(sample, child!),
        );
      },
      child: child,
    );
  }
}

typedef _ThemeTarget = ({GalleryTokens tokens, bool instant});

class _GalleryThemeTween extends Tween<_ThemeTarget> {
  _GalleryThemeTween(_ThemeTarget target) : super(end: target);

  @override
  _ThemeTarget lerp(double t) {
    final target = end!;
    if (target.instant || identical(begin!.tokens, target.tokens)) {
      return target;
    }
    return (tokens: begin!.tokens.lerp(target.tokens, t), instant: false);
  }
}
