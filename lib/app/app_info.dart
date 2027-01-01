/// 应用元信息；打包前从 pubspec.yaml 同步本次版本，打包后 pubspec 预留下次构建号。
class AppInfo {
  AppInfo._();

  static const String appName = 'TrafArch';

  static const String version = '2.0.2';
  static const String buildNumber = '2307';

  /// 关于页展示的构建号与 Android versionCode 保持同值。
  static String get displayBuildNumber => buildNumber;

  static String get copyright => copyrightForYear(DateTime.now().year);

  static String copyrightForYear(int year) {
    final endYear = year < 2027 ? 2027 : year;
    return '© 2026-$endYear 途光软件';
  }
}
