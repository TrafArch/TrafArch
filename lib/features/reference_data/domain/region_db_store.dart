export 'station_codes.dart' show RegionLineCoverage;

/// 按原始地区代码汇总的线路与站点数量。
class RegionOverview {
  final String code;
  final int lineCount;
  final int stationCount;

  const RegionOverview({
    required this.code,
    required this.lineCount,
    required this.stationCount,
  });
}
