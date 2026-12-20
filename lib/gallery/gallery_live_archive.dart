part of 'gallery_app.dart';

extension _GalleryLiveArchive on _GalleryViewState {
  Future<void> _rematchTuReader(String cardId) async {
    final live = _GalleryLiveScope.of(context);
    if (live == null || live.app.archiveTransfer.busy) return;
    await live.protect(() => _applyRematch(live, cardId));
  }

  Future<void> _applyRematch(_GalleryLiveRead live, String cardId) async {
    final transfer = live.app.archiveTransfer;
    ArchiveImportPreview? pending;
    try {
      final preview = await transfer.previewTuReaderRematch(cardId);
      pending = preview;
      if (!mounted) return;
      final confirmed = await showGalleryDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('重新解析行旅录档案'),
          content: Text(
            '${preview.name}\n${preview.tuReaderPlan!.locations.entries.map((entry) => '${tuReaderStatusLabel(entry.key)} ${entry.value} 条').join(' · ')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('应用'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      await transfer.confirmImport(preview);
      if (mounted) _archiveNotice('已重新解析行旅录档案', false);
    } on StateError catch (error) {
      if (mounted) _archiveNotice(error.message, true);
    } catch (_) {
      if (mounted) _archiveNotice('行旅录档案解析未完成，请重试。', true);
    } finally {
      transfer.discardPreview(pending);
    }
  }

  void _archiveNotice(String message, bool failed) => _toast(
    message,
    type: failed ? GalleryFeedbackType.error : GalleryFeedbackType.success,
  );
}
