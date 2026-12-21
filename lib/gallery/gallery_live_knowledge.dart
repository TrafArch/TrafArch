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
        final index = snapshot.requireData;
        final cities = {
          for (final city in index.cities)
            if (city.system == system) city.code: city,
        };
        return _knowledgePage(
          _liveKnowledgeRecord(cities.values, system, active),
          indexedCities: cities,
        );
      },
    );
  }

  GalleryRecord _liveKnowledgeRecord(
    Iterable<GalleryKnowledgeCity> cities,
    String system,
    KnowledgeBase? active,
  ) {
    // regions 与样例数据同构：首页概况的三项统计（城市数量、线路数量、
    // 站点数量）由页面按这些真实结构推导，站点按同城同名去重；结构缺失的
    // 维度返回 null 并显示「未知」。version/sha256 来自已校验发布包。
    final regions = [
      for (final city in cities)
        {
          'code': city.code,
          'name': city.name,
          'province': city.province,
          'lineCount': city.lines.length,
          'entries': city.codeCount,
          'lines': [
            for (final line in city.lines)
              {
                'name': line.name,
                'stations': [for (final station in line.stations) station.name],
              },
          ],
        },
    ];
    final coverage = active?.coverageDatasets.where(
      (dataset) => dataset.system.toUpperCase() == system,
    );
    final available = active?.packagePaths.containsKey(system) == true;
    return {
      'name': system == 'TU' ? '交通联合' : '城市一卡通',
      'unavailable': !available,
      if (available) 'formatVersion': 1,
      'version': active?.packageVersions[system] ?? '不可用',
      'source': system == 'TU'
          ? 'TrafArch_Database_TU.sqlite'
          : 'TrafArch_Database_CU.sqlite',
      'sha256': active?.packageHashes[system] ?? '未提供',
      'regions': regions,
      'entries':
          coverage?.fold<int>(
            0,
            (total, item) => total + item.entryCountOverride,
          ) ??
          regions.fold<int>(
            0,
            (total, item) => total + (item['entries'] as int),
          ),
      if (active != null && available)
        if (system == 'TU') ...{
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
