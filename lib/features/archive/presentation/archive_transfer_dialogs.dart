import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/app_dependencies.dart';
import '../../../gallery/gallery_design.dart';
import '../../../gallery/gallery_motion.dart';
import '../../../gallery/gallery_popup.dart';
import '../data/app_database.dart';
import '../domain/card_name_extension.dart';
import '../domain/archive_export_options.dart';

typedef ArchiveTransferNotice = void Function(String message, bool failed);

Future<void> exportArchiveJson(
  BuildContext context,
  AppDependencies app, {
  SavedCard? card,
  ArchiveTransferNotice? onNotice,
  Object Function()? navigationRevision,
}) async {
  if (app.archiveTransfer.busy) return;
  final options = await showArchiveExportDialog(
    context,
    cardName: card?.displayName,
  );
  if (!context.mounted || options == null) return;
  // Popping the options dialog itself advances the navigator revision.
  final revision = navigationRevision?.call();
  bool stillCurrent() => navigationRevision?.call() == revision;
  try {
    final name = await app.archiveTransfer.export(
      options: options,
      cardIds: card == null ? null : {card.id},
      canPresent: () => context.mounted && stillCurrent(),
    );
    if (!context.mounted || !stillCurrent() || name == null) return;
    _showNotice(context, onNotice, '已保存：$name');
  } catch (error) {
    if (context.mounted && stillCurrent()) {
      _showNotice(context, onNotice, '导出失败：${_errorText(error)}', failed: true);
    }
  }
}

void _showNotice(
  BuildContext context,
  ArchiveTransferNotice? callback,
  String message, {
  bool failed = false,
}) {
  if (callback != null) {
    callback(message, failed);
  } else {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

String _errorText(Object error) => switch (error) {
  FormatException() => error.message,
  PlatformException() => error.message ?? '文件操作未完成，请重试。',
  StateError() => error.message,
  _ => '文件操作未完成，请重试。',
};

Future<ArchiveExportOptions?> showArchiveExportDialog(
  BuildContext context, {
  String? cardName,
}) => showGalleryDialog<ArchiveExportOptions>(
  context: context,
  useSurfaceTransition: true,
  builder: (context) => GalleryPanelDialog(
    alignment: Alignment.center,
    insetPadding: const EdgeInsets.all(16),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(24)),
    ),
    clipBehavior: Clip.antiAlias,
    child: ArchiveExportDialogContent(
      cardName: cardName,
      onCancel: () => Navigator.pop(context),
      onSubmit: (options) => Navigator.pop(context, options),
    ),
  ),
);

class ArchiveExportDialogContent extends StatefulWidget {
  const ArchiveExportDialogContent({
    super.key,
    this.cardName,
    required this.onCancel,
    required this.onSubmit,
  });

  final String? cardName;
  final VoidCallback onCancel;
  final ValueChanged<ArchiveExportOptions> onSubmit;

  @override
  State<ArchiveExportDialogContent> createState() =>
      _ArchiveExportDialogContentState();
}

class _ArchiveExportDialogContentState extends State<ArchiveExportDialogContent>
    with SingleTickerProviderStateMixin {
  static const _contentPadding = EdgeInsets.symmetric(horizontal: 24);
  static const _backupDescription = '保存卡片名称、全部历史记录和原始读取数据，可用于恢复卡片档案。';
  static const _fieldsDescription = '仅导出所选字段，每条记录一行，方便整理成表格。';

  ArchiveExportMode _mode = ArchiveExportMode.selectedRecords;
  final _fields = Set<ArchiveExportField>.of(
    ArchiveExportOptions.defaultFields,
  );
  final _modeScrollPositions = PageStorageBucket();
  final _viewportKey = GlobalKey();
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: GalleryMotion.popupContent + _entranceDelay(3),
  );

  static Duration _entranceDelay(int index) => Duration(
    microseconds: math.min(
      (GalleryMotion.popupContentStagger * index).inMicroseconds,
      GalleryMotion.popupMaxStagger.inMicroseconds,
    ),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        ModalRoute.of(context) is GalleryPopupMotionRoute) {
      _entrance.value = 1;
    } else if (_entrance.isDismissed && !_entrance.isAnimating) {
      _entrance.forward();
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    super.dispose();
  }

  Widget _enter(int index, Widget child) {
    final delay = _entranceDelay(index);
    final total = _entrance.duration!.inMicroseconds;
    final animation = _entrance.drive(
      CurveTween(
        curve: Interval(
          delay.inMicroseconds / total,
          (delay + GalleryMotion.popupContent).inMicroseconds / total,
          curve: GalleryMotion.decelerate,
        ),
      ),
    );
    return _ArchiveExportTransition(
      animation: animation,
      offset: GalleryMotion.popupContentOffset,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return SizedBox(
      width: 488,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final contentWidth =
              constraints.maxWidth - _contentPadding.horizontal;
          final verticalSegments = contentWidth < 220 * textScale;
          // Keep the footer reachable even when the IME leaves very little room.
          final scrollActions = constraints.maxHeight < 80 + 64 * textScale;
          // On compact windows the same viewport can scroll past the header.
          final scrollHeader =
              constraints.maxHeight <
                  180 + (verticalSegments ? 172 : 116) * textScale ||
              (widget.cardName?.length ?? 0) > contentWidth / (14 * textScale);
          final header = _buildHeader(verticalSegments);
          final actions = _buildActions();
          final viewport = _buildViewport(
            reducedMotion: reducedMotion,
            scrollHeader: scrollHeader ? header : null,
            scrollActions: scrollActions ? actions : null,
          );

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!scrollHeader) header,
              Flexible(
                child: reducedMotion
                    ? viewport
                    : AnimatedSize(
                        alignment: Alignment.center,
                        duration: GalleryMotion.popupResize,
                        curve: GalleryMotion.popupResizeCurve,
                        child: viewport,
                      ),
              ),
              if (!scrollActions) actions,
            ],
          );
        },
      ),
    );
  }

  Widget _buildViewport({
    required bool reducedMotion,
    Widget? scrollHeader,
    Widget? scrollActions,
  }) => LayoutBuilder(
    key: _viewportKey,
    builder: (context, viewport) => ClipRect(
      child: AnimatedSwitcher(
        duration: reducedMotion ? Duration.zero : GalleryMotion.popupModeEnter,
        reverseDuration: reducedMotion
            ? Duration.zero
            : GalleryMotion.popupModeExit,
        switchInCurve: GalleryMotion.decelerate,
        switchOutCurve: GalleryMotion.decelerate,
        transitionBuilder: _modeTransition,
        layoutBuilder: (current, previous) => Stack(
          children: [
            if (!reducedMotion)
              for (final outgoing in previous)
                _modeLayer(outgoing, viewport, outgoing: true),
            if (current != null) _modeLayer(current, viewport, outgoing: false),
          ],
        ),
        child: PageStorage(
          key: ValueKey(_mode),
          bucket: _modeScrollPositions,
          child: SingleChildScrollView(
            key: PageStorageKey(_mode),
            primary: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                ?scrollHeader,
                Padding(
                  padding: _contentPadding,
                  child: _enter(2, _buildModeContent()),
                ),
                ?scrollActions,
              ],
            ),
          ),
        ),
      ),
    ),
  );

  static Widget _modeTransition(Widget child, Animation<double> animation) =>
      _ArchiveExportTransition(
        animation: animation,
        offset: GalleryMotion.popupModeOffset,
        child: child,
      );

  // The active viewport sets the target height. Exiting viewports keep their
  // own scroll position and can paint only inside the active viewport's clip.
  Widget _modeLayer(
    Widget child,
    BoxConstraints viewport, {
    required bool outgoing,
  }) => Positioned(
    key: child.key,
    top: outgoing ? 0 : null,
    left: outgoing ? 0 : null,
    right: outgoing ? 0 : null,
    child: IgnorePointer(
      ignoring: outgoing,
      child: ExcludeFocus(
        excluding: outgoing,
        child: ExcludeSemantics(
          excluding: outgoing,
          child: ConstrainedBox(constraints: viewport, child: child),
        ),
      ),
    ),
  );

  Widget _buildHeader(bool verticalSegments) => Padding(
    padding: _contentPadding.copyWith(top: 24, bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _enter(
          0,
          Semantics(
            header: true,
            namesRoute: true,
            child: const Text('导出卡片 JSON', style: GalleryTypography.section),
          ),
        ),
        const SizedBox(height: 12),
        _enter(
          1,
          Text(
            widget.cardName == null ? '导出：全部已保存卡片' : '导出：${widget.cardName}',
            style: GalleryTypography.body,
          ),
        ),
        const SizedBox(height: 12),
        _enter(
          2,
          SegmentedButton<ArchiveExportMode>(
            direction: verticalSegments ? Axis.vertical : Axis.horizontal,
            segments: const [
              ButtonSegment(
                value: ArchiveExportMode.selectedRecords,
                label: Text('选择字段'),
              ),
              ButtonSegment(
                value: ArchiveExportMode.fullBackup,
                label: Text('完整备份'),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: (value) => setState(() => _mode = value.single),
          ),
        ),
      ],
    ),
  );

  Widget _buildModeContent() {
    final fullBackup = _mode == ArchiveExportMode.fullBackup;
    if (fullBackup) {
      return const Text(_backupDescription, style: GalleryTypography.body);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(_fieldsDescription, style: GalleryTypography.body),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            TextButton(
              onPressed: () =>
                  setState(() => _fields.addAll(ArchiveExportField.values)),
              child: const Text('全选'),
            ),
            TextButton(
              onPressed: () => setState(_fields.clear),
              child: const Text('清空选择'),
            ),
            Text('已选 ${_fields.length} 项', style: GalleryTypography.field),
          ],
        ),
        for (final field in ArchiveExportField.values)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(field.label),
            value: _fields.contains(field),
            onChanged: (selected) => setState(() {
              if (selected == true) {
                _fields.add(field);
              } else {
                _fields.remove(field);
              }
            }),
          ),
      ],
    );
  }

  Widget _buildActions() => _enter(
    3,
    Padding(
      padding: _contentPadding.copyWith(top: 12, bottom: 16),
      child: OverflowBar(
        alignment: MainAxisAlignment.end,
        spacing: 8,
        overflowSpacing: 4,
        children: [
          TextButton(onPressed: widget.onCancel, child: const Text('取消')),
          FilledButton(
            onPressed:
                _mode == ArchiveExportMode.selectedRecords && _fields.isEmpty
                ? null
                : () => widget.onSubmit(
                    ArchiveExportOptions(mode: _mode, fields: _fields),
                  ),
            child: const Text('选择保存位置'),
          ),
        ],
      ),
    ),
  );
}

class _ArchiveExportTransition extends StatelessWidget {
  const _ArchiveExportTransition({
    required this.animation,
    required this.offset,
    required this.child,
  });

  final Animation<double> animation;
  final double offset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return FadeTransition(
      opacity: reducedMotion ? kAlwaysCompleteAnimation : animation,
      child: AnimatedBuilder(
        animation: reducedMotion ? kAlwaysCompleteAnimation : animation,
        child: child,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, reducedMotion ? 0 : offset * (1 - animation.value)),
          child: child,
        ),
      ),
    );
  }
}
