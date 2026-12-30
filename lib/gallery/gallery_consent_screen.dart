import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../app/app_info.dart';
import '../app/legal_consent_gate.dart';
import '../shared/presentation/system_bars.dart';
import 'gallery_color_engine.dart';
import 'gallery_design.dart';
import 'gallery_feedback.dart';
import 'gallery_layout.dart';
import 'gallery_motion.dart';
import 'gallery_theme.dart';

class GalleryConsentScreen extends StatefulWidget {
  const GalleryConsentScreen(this.prompt, {super.key, this.monet});

  final LegalConsentPrompt prompt;
  final GalleryMonetColors? monet;

  @override
  State<GalleryConsentScreen> createState() => _GalleryConsentScreenState();
}

class _GalleryConsentScreenState extends State<GalleryConsentScreen> {
  (bool, bool, GalleryMonetColors?)? _appearance;
  late ThemeData _theme;

  ThemeData _currentTheme(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final contrast = MediaQuery.highContrastOf(context);
    final appearance = (dark, contrast, widget.monet);
    // Changing consent or saving does not start a new theme animation.
    if (_appearance != appearance) {
      _theme = GalleryTokens.forPalette(
        'blue',
        monet: widget.monet,
        dark: dark,
        highContrast: contrast,
      ).theme();
      _appearance = appearance;
    }
    return _theme;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: AppInfo.appName,
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: _currentTheme(context),
    themeAnimationDuration: Duration.zero,
    // This one-screen prompt opens both documents in the system browser.
    // Build it directly without mounting a Navigator or an initial route.
    builder: (context, _) => GalleryThemeTransition(
      builder: (_, child) => GalleryWindow(
        child: GalleryFeedbackHost(
          mainPage: false,
          docked: false,
          child: child,
        ),
      ),
      child: _ConsentDialog(prompt: widget.prompt),
    ),
  );
}

class _ConsentDialog extends StatefulWidget {
  const _ConsentDialog({required this.prompt});
  final LegalConsentPrompt prompt;

  @override
  State<_ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<_ConsentDialog>
    with SingleTickerProviderStateMixin {
  final _scrollController = ScrollController();
  late final _motion = AnimationController(
    vsync: this,
    duration: GalleryDialogMotion.enter,
    reverseDuration: GalleryDialogMotion.exit,
  );
  late final _progress = CurvedAnimation(
    parent: _motion,
    curve: GalleryMotion.decelerate,
    reverseCurve: GalleryMotion.accelerate.flipped,
  );
  late final _scale = Tween<double>(
    begin: GalleryDialogMotion.initialScale,
    end: 1,
  ).animate(_progress);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = _motion.status == AnimationStatus.reverse ? 0 : 1;
    } else if (_motion.isDismissed) {
      // The first build is also the first submitted frame. Begin one
      // display interval into the fade so no transparent controls are live.
      final rate = View.of(context).display.refreshRate;
      final hz = rate.isFinite && rate > 0 ? rate : 60.0;
      final step = 1000 / (hz * GalleryDialogMotion.enter.inMilliseconds);
      _motion.forward(from: step.clamp(0.0, 1.0));
    }
  }

  Future<void> _close() async {
    if (MediaQuery.disableAnimationsOf(context)) return;
    await _motion.reverse().orCancel.onError<TickerCanceled>((_, _) {});
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _progress.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PrimaryScrollController(
    // Preserve page-up/down before any button has focus in a short window.
    controller: _scrollController,
    child: FocusScope(
      autofocus: true,
      child: AnimatedBuilder(
        animation: _progress,
        child: Scaffold(body: _buildDialog(context)),
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: gallerySystemBars(
            Color.alphaBlend(
              _scrim.withValues(alpha: _scrim.a * _progress.value),
              Theme.of(context).scaffoldBackgroundColor,
            ),
          ),
          child: child!,
        ),
      ),
    ),
  );

  static const _scrim = Color(0x99000000);

  Widget _buildDialog(BuildContext context) {
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    const radius = BorderRadius.all(Radius.circular(24));
    return FadeTransition(
      opacity: _progress,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ModalBarrier(dismissible: false, color: _scrim),
          SafeArea(
            minimum: const EdgeInsets.all(16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: ScaleTransition(
                  scale: _scale,
                  child: Semantics(
                    scopesRoute: true,
                    namesRoute: true,
                    explicitChildNodes: true,
                    label: LegalConsentPrompt.title,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        boxShadow: tokens.shadows(GalleryElevation.modal),
                      ),
                      child: Material(
                        color: tokens.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: radius,
                          side: BorderSide(color: tokens.line),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(22),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                LegalConsentPrompt.title,
                                style: GalleryTypography.section.copyWith(
                                  color: tokens.text,
                                ),
                              ),
                              const SizedBox(height: 12),
                              widget.prompt.content(
                                onLinkNotice:
                                    (context, message, {required copied}) =>
                                        GalleryFeedbackHost.show(
                                          context,
                                          message,
                                          type: copied
                                              ? GalleryFeedbackType.info
                                              : GalleryFeedbackType.error,
                                        ),
                              ),
                              const SizedBox(height: 16),
                              OverflowBar(
                                alignment: MainAxisAlignment.end,
                                overflowAlignment: OverflowBarAlignment.end,
                                spacing: 8,
                                overflowSpacing: 4,
                                children: widget.prompt.actions(
                                  afterSave: _close,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
