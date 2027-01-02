part of 'gallery_app.dart';

extension _GalleryLiveKnowledge on _GalleryViewState {
  Widget _liveKnowledge(AppDependencies app) {
    final active = app.knowledgeBase;
    if (!identical(active, _browsedKnowledge)) {
      _browsedKnowledge = active;
      _liveKnowledgeBrowse = null;
    }
    final system = c.knowledgeTab.toUpperCase();
    return FutureBuilder<GalleryKnowledgeIndex>(
      future: _liveKnowledgeBrowse ??= widget.loadKnowledge(),
      builder: (context, snapshot) {
        // FutureBuilder retains the previous data or error while replacing
        // its future. It belongs to the previous package, not the active one.
        if (snapshot.connectionState != ConnectionState.done) {
          return _knowledgeHomeList([
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: CircularProgressIndicator()),
            ),
          ]);
        }
        if (snapshot.hasError) {
          return _knowledgeHomeList([
            _empty(
              '本地参考数据暂不可用',
              '无法读取当前已校验的 TU／CU 发布包。',
              icon: Icons.storage_outlined,
              action: _button(
                '重试',
                () => _updateDetail(() => _liveKnowledgeBrowse = null),
                primary: true,
              ),
            ),
          ]);
        }
        return _knowledgePage(
          _liveKnowledgeRecord(system, active),
          overview: snapshot.requireData.overview(system),
        );
      },
    );
  }

  // 首页简介只显示前三条线路。完整线路和站点由详情页直接从索引读取。
  GalleryRecord _liveKnowledgeRegion(GalleryKnowledgeCity city) => {
    'code': city.code,
    'name': city.name,
    'province': city.province,
    'lineCount': city.lines.length,
    'entries': city.codeCount,
    'lines': [
      for (final line in city.lines.take(3)) {'name': line.name},
    ],
  };

  GalleryRecord _liveKnowledgeRecord(String system, KnowledgeBase? active) {
    final available = active?.packagePaths.containsKey(system) == true;
    return {
      'name': system == 'TU' ? '交通联合' : '城市一卡通',
      'unavailable': !available,
      if (available) 'formatVersion': 1,
      'version': active?.packageVersions[system] ?? '不可用',
      'source': available ? '$system 在线更新' : '未启用',
      'sha256': active?.packageHashes[system] ?? '未提供',
      if (active != null && available)
        if (system == 'TU') ...{
          'userStationIssue': active.loadIssues.containsKey('user_data'),
          'cities': active.cities.length,
          'cards': active.issuers.length,
          'terminals': active.terminalRules.length,
          'prefixes': active.cardPrefixes.length,
        } else ...{
          'cities': active.cuCities?.length,
          'catalog': active.cityUnionCards.entryCount,
          'terminals': active.cuTerminals.length,
        },
    };
  }
}
