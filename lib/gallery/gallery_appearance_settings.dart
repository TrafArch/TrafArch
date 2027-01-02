part of 'gallery_app.dart';

extension _GalleryAppearanceSettings on _GalleryViewState {
  Future<void> _pickBackground() async {
    if (_pickingBackground || _viewPage != GalleryPage.settings) return;
    final revision = widget.navigationRevision();
    final appearance = _preferences.appearance;
    _updateDetail(() {
      _pickingBackground = true;
      _backgroundImageError = null;
    });
    bool active() => _ownsPageAction(revision);
    try {
      final photo = await _pickLocalPhoto(
        active,
        longestEdge: GalleryBackground.longestEdge,
      );
      if (photo == null || !active()) return;
      final image = await GalleryBackground.decode(photo.bytes);
      if (active()) await appearance.setBackground(image);
    } catch (error) {
      if (active()) {
        _updateDetail(
          () => _backgroundImageError = imagePickerFailureMessage(
            error,
            maxMiB: _photoLimitMiB,
          ),
        );
      }
    } finally {
      if (mounted) _updateDetail(() => _pickingBackground = false);
    }
  }

  Widget _appearanceSettings() => Builder(
    builder: (context) {
      final appearance = _AppearanceScope.of(context);
      final image = appearance.background;
      final busy = _pickingBackground || appearance.loading;
      return _stretchColumn([
        _text('背景图', size: 14),
        _gap(4),
        _caption('图片仅保存在本机，不会上传'),
        _gap(12),
        if (image != null) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: ColoredBox(
              color: t.canvas,
              child: Opacity(
                opacity: appearance.opacity,
                child: Image.memory(
                  image.bytes,
                  semanticLabel: '背景图预览',
                  width: double.infinity,
                  height: 112,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox(height: 112),
                ),
              ),
            ),
          ),
          _gap(10),
          Row(
            children: [
              Expanded(child: _text('背景图透明度', size: 14)),
              _text(
                '${appearance.transparency}%',
                role: GalleryTypography.label,
              ),
            ],
          ),
          Semantics(
            label: '背景图透明度',
            child: Slider(
              key: const ValueKey('background-transparency'),
              value: appearance.transparency.toDouble(),
              max: 100,
              divisions: 100,
              semanticFormatterCallback: (value) => '${value.round()}%',
              onChanged: (value) =>
                  appearance.previewTransparency(value.round()),
              onChangeEnd: (value) => appearance.setTransparency(value.round()),
            ),
          ),
        ],
        _backgroundActions(
          _button(
            _pickingBackground
                ? '正在打开相册…'
                : image == null
                ? '选择背景图'
                : '更换背景图',
            busy ? null : _pickBackground,
            icon: Icons.photo_library_outlined,
          ),
          appearance.hasImage
              ? _button(
                  '移除背景图',
                  busy
                      ? null
                      : () {
                          _updateDetail(() => _backgroundImageError = null);
                          unawaited(appearance.setBackground(null));
                        },
                  icon: Icons.delete_outline_rounded,
                )
              : null,
        ),
        if (_backgroundImageError case final error?) ...[
          _gap(8),
          Semantics(liveRegion: true, child: _caption(error, color: t.danger)),
        ],
        const Divider(height: 28),
        _text('组件材质', size: 14),
        _gap(10),
        KeyedSubtree(
          key: const ValueKey('component-material'),
          child: _tabs(
            [for (final mode in GalleryMaterial.values) mode.label],
            appearance.material.index,
            (i) => appearance.setMaterial(GalleryMaterial.values[i]),
            id: 'component-material',
          ),
        ),
        _gap(8),
        _caption(
          t.highContrast
              ? '高对比度下使用不透明表面，保留当前选择'
              : switch (appearance.material) {
                  GalleryMaterial.none => '行程、卡包等组件保留原来的外观',
                  GalleryMaterial.mica => '卡片融入背景图和主题色',
                  GalleryMaterial.micaAlt => '卡片使用更浓的背景色调',
                  GalleryMaterial.acrylic => '磨砂玻璃透出背景色彩，柔化卡片背后的细节',
                },
        ),
        if (appearance.error case final error?) ...[
          _gap(8),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: _caption(error, color: t.warn),
                ),
              ),
              if (appearance.writeFailed)
                TextButton(
                  onPressed: appearance.save,
                  child: const Text('重试保存'),
                ),
            ],
          ),
        ],
      ]);
    },
  );

  Widget _backgroundActions(Widget select, Widget? remove) {
    if (remove == null) return select;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = _measureTextWidth('更换背景图', GalleryTypography.button) + 64;
        if (width * 2 + 10 > constraints.maxWidth) {
          return _stretchColumn([select, _gap(8), remove]);
        }
        return Row(
          children: [
            Expanded(child: select),
            const SizedBox(width: 10),
            Expanded(child: remove),
          ],
        );
      },
    );
  }
}
