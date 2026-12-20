part of 'gallery_app.dart';

extension _GalleryInformation on _GalleryViewState {
  void _openInformationPage(GalleryPage page) {
    _linkError = null;
    c.navigate(page);
  }

  Future<void> _copyContact(String value, String label) async {
    final revision = widget.navigationRevision();
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      if (_ownsPageAction(revision)) {
        _toast('$label复制失败，请重试。', type: GalleryFeedbackType.error);
      }
      return;
    }
    if (_ownsPageAction(revision)) {
      _toast('$label已复制到剪贴板', title: '操作成功');
    }
  }

  Widget _informationHero(Widget icon, String title, String subtitle) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        child: Column(
          children: [
            icon,
            _gap(16),
            _text(
              title,
              size: 25,
              weight: FontWeight.w600,
              align: TextAlign.center,
            ),
            _gap(6),
            _text(
              subtitle,
              role: GalleryTypography.label,
              color: t.muted,
              align: TextAlign.center,
            ),
          ],
        ),
      );

  Widget _informationIcon(IconData icon) => Container(
    width: 88,
    height: 88,
    decoration: BoxDecoration(
      color: t.tone,
      borderRadius: BorderRadius.circular(24),
    ),
    child: Icon(icon, size: 42, color: t.onTone),
  );

  Widget _contactRow(
    String title,
    String value,
    IconData icon, {
    String? link,
    String? copyLabel,
    bool email = false,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    leading: Icon(icon, color: t.onTone),
    title: _text(title, role: GalleryTypography.body, weight: FontWeight.w500),
    subtitle: _text(value, role: GalleryTypography.caption, color: t.muted),
    // 仅在显式指定 copyLabel 时提供复制按键；反馈与隐私政策等入口不再展示。
    trailing: copyLabel == null
        ? null
        : IconButton(
            tooltip: '复制$copyLabel',
            icon: const Icon(Icons.copy_outlined, size: 19),
            onPressed: () => _copyContact(link ?? value, copyLabel),
          ),
    onTap: _openingLink == null
        ? () => _openContact(link ?? value, email: email)
        : null,
  );

  List<Widget> _contactError() => [
    if (_linkError != null) ...[
      _gap(12),
      _panel(_text(_linkError!, role: GalleryTypography.label, color: t.warn)),
    ],
  ];

  Widget _feedback() => _list([
    _header('问题反馈', back: true),
    _informationHero(
      _informationIcon(Icons.forum_outlined),
      '一起改进 TrafArch',
      '使用中遇到问题，或有新的建议？\n可以通过以下渠道联系我们。',
    ),
    _panel(
      Column(
        children: [
          _contactRow(
            'QQ 群',
            AppSupport.qqGroup,
            Icons.groups_outlined,
            link: AppSupport.qqJoin,
          ),
          const Divider(),
          _contactRow(
            '邮箱',
            AppSupport.email,
            Icons.email_outlined,
            email: true,
          ),
        ],
      ),
      padding: EdgeInsets.zero,
    ),
    _gap(18),
    _button(
      _openingLink == AppSupport.survey ? '正在打开问卷…' : '填写反馈问卷',
      _openingLink == null ? () => _openContact(AppSupport.survey) : null,
      primary: true,
      icon: Icons.edit_note_outlined,
    ),
    _gap(8),
    _text(
      '问卷在 Edge 或 Chrome 的应用内浏览器中打开',
      role: GalleryTypography.caption,
      color: t.muted,
      align: TextAlign.center,
    ),
    ..._contactError(),
    _sectionTitle('描述问题时可以提供'),
    _panel(
      _text(
        '出现问题的页面、操作步骤和期望结果。\n如需附上截图或日志，请先遮挡卡号与行程等个人信息。',
        role: GalleryTypography.label,
        color: t.muted,
      ),
    ),
  ]);

  Widget _acknowledgements() => _list([
    _header('致谢', back: true),
    _informationHero(
      _informationIcon(Icons.volunteer_activism_outlined),
      '感谢每一份贡献',
      '城市与站点资料来自公开数据和社区整理',
    ),
    _panel(
      _text(
        '本应用的城市站点参考数据使用已冻结的本地来源，包括读卡识途（Trip Reader）公开发布的数据集。感谢 domosekai、HaoTian22 及其他数据贡献者共同采集、维护线路与站点资料。',
        role: GalleryTypography.body,
      ),
    ),
    _gap(14),
    _panel(
      Column(
        children: [
          _contactRow(
            '读卡识途数据源',
            AppSupport.tripReader,
            Icons.public,
            copyLabel: '项目地址',
          ),
          const Divider(),
          _contactRow(
            'HaoTian22 社区补充数据',
            AppSupport.community,
            Icons.public,
            copyLabel: '社区项目地址',
          ),
        ],
      ),
      padding: EdgeInsets.zero,
    ),
    ..._contactError(),
    _gap(20),
    _text(
      '数据以 CC BY 4.0（知识共享署名 4.0 国际）许可协议开放使用。\n资料由开发者按城市整理后随应用提供，保留原始编码与来源。',
      role: GalleryTypography.caption,
      color: t.muted,
    ),
  ]);

  Future<List<LicenseEntry>> _collectLicenses() {
    final result = Completer<List<LicenseEntry>>();
    final entries = <LicenseEntry>[];
    late final StreamSubscription<LicenseEntry> subscription;
    subscription = LicenseRegistry.licenses.listen(
      (entry) {
        if (!result.isCompleted) entries.add(entry);
      },
      onError: (Object error, StackTrace stack) {
        // Report the read failure before cancellation: the registry's nested
        // addStream can otherwise leave toList waiting for cancellation.
        if (!result.isCompleted) result.completeError(error, stack);
        subscription.cancel().ignore();
      },
      onDone: () {
        if (!result.isCompleted) result.complete(List.unmodifiable(entries));
      },
    );
    return result.future;
  }

  Widget _licensePage() {
    final licenses = _licenses ??= _collectLicenses();
    return FutureBuilder<List<LicenseEntry>>(
      future: licenses,
      builder: (context, snapshot) {
        return ListView.builder(
          key: PageStorageKey(
            'gallery-${c.generation}-licenses-${_entry.qrView}',
          ),
          padding: EdgeInsets.fromLTRB(
            16,
            6,
            16,
            30 + MediaQuery.paddingOf(context).bottom,
          ),
          itemCount: 1 + (snapshot.data?.length ?? 0),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header('开放源代码许可', back: true),
                  _text(
                    '${AppInfo.appName} ${AppInfo.version}',
                    role: GalleryTypography.body,
                    color: t.muted,
                  ),
                  _gap(6),
                  _text(
                    '点击软件条目查看许可证类型与完整正文',
                    role: GalleryTypography.caption,
                    color: t.muted,
                  ),
                  _gap(16),
                  if (snapshot.hasError)
                    _button('重新加载许可', _reloadLicenses)
                  else if (!snapshot.hasData)
                    const Center(child: CircularProgressIndicator())
                  else if (snapshot.data!.isEmpty)
                    _text(
                      '未找到许可记录',
                      role: GalleryTypography.label,
                      color: t.muted,
                    ),
                ],
              );
            }
            final license = snapshot.data![index - 1];
            // Each registry entry stays a separate row: different versions or
            // dependency instances must never be merged into one license.
            return Padding(
              key: ValueKey('license-row-${index - 1}'),
              padding: const EdgeInsets.only(bottom: 14),
              child: _panel(
                _settingRow(
                  license.packages.join(', '),
                  () => c.showLicense(license),
                  subtitle: '查看许可证类型与完整正文',
                  icon: Icons.description_outlined,
                ),
                padding: EdgeInsets.zero,
              ),
            );
          },
        );
      },
    );
  }

  List<LicenseParagraph> _paragraphsFor(LicenseEntry entry) => c
      .licenseParagraphs
      .putIfAbsent(entry, () => entry.paragraphs.toList(growable: false));

  Widget _contributorSheetBody(ScrollController controller) {
    return ListView(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        16,
        2,
        16,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        _text(
          '感谢所有参与 TrafArch 建设的人',
          role: GalleryTypography.label,
          color: t.muted,
        ),
        _gap(10),
        for (final (index, contributor) in galleryContributors.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                _contributorAvatar(contributor, index, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _text(
                        contributor.name,
                        role: GalleryTypography.body,
                        weight: FontWeight.w600,
                      ),
                      _gap(2),
                      _text(
                        contributor.role,
                        role: GalleryTypography.caption,
                        color: t.muted,
                      ),
                    ],
                  ),
                ),
                if (contributor.url case final String url)
                  TextButton(
                    onPressed: () => _openContact(url),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _text(
                          '主页',
                          role: GalleryTypography.label,
                          color: t.control,
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.open_in_new_rounded,
                          size: 15,
                          color: t.control,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _licenseDetailSheetBody(ScrollController controller) {
    final license = _entry.license;
    if (license == null) {
      return ListView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          _text('许可信息不可用', role: GalleryTypography.label, color: t.muted),
        ],
      );
    }
    final paragraphs = _paragraphsFor(license);
    final info = _detectLicense(
      paragraphs.map((paragraph) => paragraph.text).join('\n'),
    );
    return ListView(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        16,
        2,
        16,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        _text('软件名称', role: GalleryTypography.caption, color: t.muted),
        _gap(4),
        SelectableText(
          license.packages.join(', '),
          style: GalleryTypography.body.copyWith(color: t.text),
        ),
        _gap(14),
        _kv('许可证类型', info.type),
        if (info.url case final String url)
          _settingRow(
            '许可证原文链接',
            () => _openContact(url),
            subtitle: url,
            icon: Icons.open_in_new_rounded,
          ),
        _gap(14),
        _text('许可证正文', role: GalleryTypography.label, weight: FontWeight.w600),
        _gap(8),
        for (final paragraph in paragraphs)
          Padding(
            padding: EdgeInsets.only(
              left: paragraph.indent < 0 ? 0 : paragraph.indent * 14.0,
              bottom: 8,
            ),
            child: SelectableText(
              paragraph.text,
              textAlign: paragraph.indent < 0
                  ? TextAlign.center
                  : TextAlign.start,
              style: GalleryTypography.caption.copyWith(
                color: t.muted,
                height: 1.55,
              ),
            ),
          ),
      ],
    );
  }
}

typedef _LicenseInfo = ({String type, String? url});

/// Best-effort licence recognition from the bundled text. The registry has no
/// SPDX metadata, so unknown texts stay explicitly generic instead of guessing.
_LicenseInfo _detectLicense(String text) {
  final normalized = text.toLowerCase();
  if (normalized.contains('apache license') &&
      normalized.contains('version 2.0')) {
    return (
      type: 'Apache License 2.0',
      url: 'https://www.apache.org/licenses/LICENSE-2.0',
    );
  }
  if (normalized.contains('mozilla public license') &&
      normalized.contains('2.0')) {
    return (
      type: 'Mozilla Public License 2.0',
      url: 'https://mozilla.org/MPL/2.0/',
    );
  }
  if (normalized.contains('gnu lesser general public license')) {
    return (
      type: 'GNU LGPL',
      url: 'https://www.gnu.org/licenses/lgpl-3.0.html',
    );
  }
  if (normalized.contains('gnu general public license')) {
    return (type: 'GNU GPL', url: 'https://www.gnu.org/licenses/gpl-3.0.html');
  }
  if (normalized.contains(
        'redistribution and use in source and binary forms',
      ) &&
      normalized.contains('neither the name')) {
    return (
      type: 'BSD 3-Clause',
      url: 'https://opensource.org/license/bsd-3-clause',
    );
  }
  if (normalized.contains(
    'redistribution and use in source and binary forms',
  )) {
    return (
      type: 'BSD 2-Clause',
      url: 'https://opensource.org/license/bsd-2-clause',
    );
  }
  if (normalized.contains('permission is hereby granted, free of charge')) {
    return (type: 'MIT', url: 'https://opensource.org/license/mit');
  }
  if (normalized.contains(
    'permission to use, copy, modify, and/or distribute',
  )) {
    return (type: 'ISC', url: 'https://opensource.org/license/isc-license-txt');
  }
  if (normalized.contains('unlicense')) {
    return (type: 'The Unlicense', url: 'https://unlicense.org/');
  }
  if (normalized.contains('creative commons')) {
    return (
      type: 'Creative Commons',
      url: 'https://creativecommons.org/licenses/',
    );
  }
  return (type: '其他许可证', url: null);
}
