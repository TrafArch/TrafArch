import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'gallery_design.dart';
import 'gallery_layout.dart';
import 'gallery_motion.dart';
import 'gallery_theme.dart';

enum GalleryFeedbackType { success, updateSuccess, error, info, warning }

/// One window-level queue keeps feedback visible when a dialog or page closes.
class GalleryFeedbackHost extends StatefulWidget {
  const GalleryFeedbackHost({
    super.key,
    required this.mainPage,
    required this.docked,
    required this.child,
  });

  final bool mainPage, docked;
  final Widget child;

  /// Capture the window host before an async action that may close its route.
  static GalleryFeedbackMessenger messengerOf(BuildContext context) {
    final host = context.findAncestorStateOfType<_GalleryFeedbackHostState>()!;
    return (
      message, {
      type = GalleryFeedbackType.info,
      title,
      actionLabel,
      onAction,
      prioritizeAction = false,
    }) {
      assert((actionLabel == null) == (onAction == null));
      if (!host.mounted) return;
      host._show((
        type: type,
        title: title,
        message: message,
        actionLabel: actionLabel,
        onAction: onAction,
        prioritizeAction: prioritizeAction,
        read: null,
        loading: false,
        lifetime: null,
        onClosed: null,
      ));
    };
  }

  /// Replace the loading indicator in place. The token prevents a late
  /// completion from clearing feedback belonging to a later tap.
  static void readStatus(
    BuildContext context,
    Object read,
    String? message, {
    bool loading = false,
    GalleryFeedbackType type = GalleryFeedbackType.info,
    Duration? lifetime,
    String? actionLabel,
    VoidCallback? onAction,
    VoidCallback? onClosed,
  }) {
    final host = context.findAncestorStateOfType<_GalleryFeedbackHostState>()!;
    if (message == null) {
      if (host._current?.read == read) host._dismiss();
      return;
    }
    host._readStatus((
      read: read,
      message: message,
      title: null,
      type: type,
      loading: loading,
      lifetime: lifetime,
      actionLabel: actionLabel,
      onAction: onAction,
      onClosed: onClosed,
      prioritizeAction: false,
    ));
  }

  static void show(
    BuildContext context,
    String message, {
    GalleryFeedbackType type = GalleryFeedbackType.info,
    String? title,
    String? actionLabel,
    VoidCallback? onAction,
  }) => messengerOf(context)(
    message,
    type: type,
    title: title,
    actionLabel: actionLabel,
    onAction: onAction,
  );

  @override
  State<GalleryFeedbackHost> createState() => _GalleryFeedbackHostState();
}

typedef GalleryFeedbackMessenger = void Function(
  String message, {
  GalleryFeedbackType type,
  String? title,
  String? actionLabel,
  VoidCallback? onAction,
  bool prioritizeAction,
});

typedef _Message = ({
  GalleryFeedbackType type,
  String? title,
  String message,
  String? actionLabel,
  VoidCallback? onAction,
  bool prioritizeAction,
  Object? read,
  bool loading,
  Duration? lifetime,
  VoidCallback? onClosed,
});

class _GalleryFeedbackHostState extends State<GalleryFeedbackHost>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: GalleryMotion.feedbackIn,
    reverseDuration: GalleryMotion.feedbackOut,
  );
  late final _curve = CurvedAnimation(
    parent: _animation,
    curve: GalleryMotion.decelerate,
    reverseCurve: GalleryMotion.accelerate.flipped,
  );
  final _pending = <_Message>[];
  _Message? _current;
  Timer? _timer;
  bool _dismissing = false;
  double _exitProgress = 1;
  double _exitOffset = 0;

  double get _offset => _dismissing
      ? _exitOffset +
            (GalleryMotion.small - _exitOffset) *
                (1 - (_exitProgress == 0 ? 0 : _curve.value / _exitProgress))
                    .clamp(0, 1)
      : GalleryMotion.distance * (1 - _curve.value);

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  void _show(_Message message) {
    if (message.message.trim().isEmpty ||
        message == _current ||
        _pending.contains(message)) {
      return;
    }
    // Undo must not wait behind unrelated confirmations. Keep existing
    // actions and preserve FIFO ordering among multiple pending undos.
    if (message.prioritizeAction) {
      final index = _pending.indexWhere((item) => !item.prioritizeAction);
      _pending.insert(index < 0 ? _pending.length : index, message);
      if (_current case final current?
          when current.onAction == null &&
              !current.loading &&
              current.type != GalleryFeedbackType.error) {
        _dismiss();
      }
    } else if (message.type == GalleryFeedbackType.error) {
      final index = _pending.indexWhere(
        (item) =>
            !item.prioritizeAction && item.type != GalleryFeedbackType.error,
      );
      _pending.insert(index < 0 ? _pending.length : index, message);
    } else {
      _pending.add(message);
    }
    if (_current == null) _showNext();
  }

  void _readStatus(_Message message) {
    final previous = _current;
    _timer?.cancel();
    if (previous != null && !_dismissing && previous.read != message.read) {
      // A time-sensitive undo or rename remains available after the read.
      if (previous.onAction != null && previous.onClosed == null) {
        _pending.insert(0, previous);
      } else {
        previous.onClosed?.call();
      }
    }
    _present(message, entering: previous == null || _dismissing);
  }

  void _showNext() {
    if (_pending.isNotEmpty) _present(_pending.removeAt(0), entering: true);
  }

  void _present(_Message message, {required bool entering}) {
    _dismissing = false;
    setState(() => _current = message);
    if (entering) {
      if (_reduceMotion) {
        _animation.value = 1;
      } else {
        _animation.forward(from: 0);
      }
    }
    if (!message.loading) _scheduleDismiss(message, entering: entering);
  }

  void _scheduleDismiss(_Message message, {required bool entering}) {
    final textLength =
        message.message.runes.length + (message.title?.runes.length ?? 0);
    final duration = MediaQuery.accessibleNavigationOf(context)
        ? math.max(10000, textLength * 180)
        : math.max(
            message.onAction != null
                ? 6000
                : message.type == GalleryFeedbackType.error
                ? 3000
                : 2500,
            textLength * 100,
          );
    // 展示时长按文案长度计算，属消息调度；只有进入/退出动效取 Token。
    _timer = Timer(
      (message.lifetime ?? Duration(milliseconds: duration)) +
          (_reduceMotion || !entering
              ? Duration.zero
              : GalleryMotion.feedbackIn),
      _dismiss,
    );
  }

  void _dismiss({bool action = false}) {
    if (_current == null || _dismissing) return;
    _exitOffset = _offset;
    _exitProgress = _curve.value;
    _dismissing = true;
    final outgoing = _current;
    if (!action) outgoing?.onClosed?.call();
    _timer?.cancel();
    _animation.reverseDuration = GalleryMotion.duration(
      context,
      GalleryMotion.feedbackOut,
    );
    _animation.reverse().whenCompleteOrCancel(() {
      if (!mounted || !_dismissing || _current != outgoing) return;
      setState(() => _current = null);
      _showNext();
    });
  }

  void _performAction(_Message message) {
    if (_current != message || _dismissing) return;
    _dismiss(action: true);
    message.onAction?.call();
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (!_dismissing) _current?.onClosed?.call();
    _curve.dispose();
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final navigation = GalleryNavigationLayout(
      media,
      docked: widget.docked,
      sideRail: GalleryNavigationLayout.showsRail(media),
    );
    final top = _current?.type == GalleryFeedbackType.updateSuccess
        ? media.padding.top + 12
        : navigation.feedbackTop(mainPage: widget.mainPage);
    final bottom =
        media.viewInsets.bottom +
        (widget.mainPage ? navigation.toastBottom : 16 + navigation.safeBottom);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_current case final message?)
          Positioned(
            left: math.max(16, media.padding.left + 16),
            right: math.max(16, media.padding.right + 16),
            top: top,
            child: Align(
              alignment: Alignment.topRight,
              child: AnimatedBuilder(
                animation: _curve,
                builder: (context, child) => IgnorePointer(
                  ignoring: _dismissing || !_reduceMotion && _curve.value == 0,
                  child: Opacity(
                    opacity: _reduceMotion ? 1 : _curve.value,
                    child: Transform.translate(
                      offset: Offset(0, _reduceMotion ? 0 : _offset),
                      child: child,
                    ),
                  ),
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 560,
                    maxHeight: math.max(0, media.size.height - top - bottom),
                  ),
                  child: _FeedbackSurface(
                    message: message,
                    onAction: message.onAction == null
                        ? null
                        : () => _performAction(message),
                    onDismiss: _dismiss,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _LatestVersionBanner extends StatelessWidget {
  const _LatestVersionBanner({
    required this.tokens,
    required this.message,
    required this.onDismiss,
  });
  final GalleryTokens tokens;
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(16);
    return DecoratedBox(
      key: const ValueKey('gallery-feedback'),
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: tokens.shadows(GalleryElevation.card),
      ),
      child: Material(
        color: tokens.successContainer,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: tokens.ok.withValues(alpha: .35)),
        ),
        child: SingleChildScrollView(
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(width: 14),
                ExcludeSemantics(
                  child: Icon(
                    Icons.check_circle_rounded,
                    color: tokens.onSuccessContainer,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ExcludeSemantics(
                        child: Text(
                          message,
                          style: GalleryTypography.feedback.copyWith(
                            color: tokens.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Material(
                  color: tokens.feedbackSurface,
                  child: Semantics(
                    label: '关闭提示',
                    child: IconButton(
                      key: const ValueKey('gallery-feedback-dismiss'),
                      onPressed: onDismiss,
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.muted,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FeedbackSurface extends StatelessWidget {
  const _FeedbackSurface({
    required this.message,
    this.onAction,
    required this.onDismiss,
  });
  final _Message message;
  final VoidCallback? onAction;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final (icon, background, foreground, status) = switch (message.type) {
      GalleryFeedbackType.success || GalleryFeedbackType.updateSuccess => (
        Icons.check_rounded,
        tokens.successContainer,
        tokens.onSuccessContainer,
        '操作成功',
      ),
      GalleryFeedbackType.error => (
        Icons.close_rounded,
        tokens.dangerContainer,
        tokens.onDangerContainer,
        '操作失败',
      ),
      GalleryFeedbackType.info => (
        Icons.info_outline_rounded,
        tokens.infoContainer,
        tokens.onInfoContainer,
        '提示',
      ),
      GalleryFeedbackType.warning => (
        Icons.warning_amber_rounded,
        tokens.warningContainer,
        tokens.onWarningContainer,
        '警告',
      ),
    };
    final title = message.title;
    if (message.type == GalleryFeedbackType.updateSuccess) {
      return Semantics(
        container: true,
        liveRegion: true,
        explicitChildNodes: true,
        onDismiss: onDismiss,
        label: message.message,
        child: _LatestVersionBanner(
          message: message.message,
          tokens: tokens,
          onDismiss: onDismiss,
        ),
      );
    }
    return Semantics(
      container: true,
      liveRegion: true,
      explicitChildNodes: true,
      onDismiss: message.loading ? null : onDismiss,
      label: '${title ?? status}，${message.message}',
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!,
        child: IntrinsicWidth(
          child: DecoratedBox(
            key: const ValueKey('gallery-feedback'),
            decoration: BoxDecoration(
              color: tokens.feedbackSurface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: tokens.line.withValues(alpha: .5),
                width: .5,
              ),
              boxShadow: tokens.shadows(GalleryElevation.card),
            ),
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: message.actionLabel == null ? 6 : 2,
                  ),
                  child: Row(
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: background,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: message.loading
                              ? SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: foreground,
                                  ),
                                )
                              : Icon(icon, color: foreground, size: 18),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: ExcludeSemantics(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (title != null)
                                Text(
                                  title,
                                  style: GalleryTypography.feedback.copyWith(
                                    color: tokens.text,
                                  ),
                                ),
                              Text(
                                message.message,
                                style:
                                    (title == null
                                            ? GalleryTypography.feedback
                                            : GalleryTypography.caption)
                                        .copyWith(
                                          color: title == null
                                              ? tokens.text
                                              : tokens.muted,
                                        ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (message.actionLabel != null) ...[
                        const SizedBox(width: 4),
                        TextButton(
                          key: const ValueKey('gallery-feedback-action'),
                          onPressed: onAction,
                          style: TextButton.styleFrom(
                            foregroundColor: tokens.action,
                            minimumSize: const Size(48, 44),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            shape: GalleryGeometry.buttonShape,
                            textStyle: GalleryTypography.feedback,
                          ),
                          child: Text(message.actionLabel!),
                        ),
                      ],
                      if (!message.loading)
                        Semantics(
                          label: '关闭提示',
                          child: IconButton(
                            key: const ValueKey('gallery-feedback-dismiss'),
                            onPressed: onDismiss,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              Icons.close,
                              size: 18,
                              color: tokens.muted,
                            ),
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
    );
  }
}
