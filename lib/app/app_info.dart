/// 应用元信息；打包前从 pubspec.yaml 同步本次版本，打包后 pubspec 预留下次构建号。
class AppInfo {
  AppInfo._();

  static const String appName = 'TrafArch';

  static const String version = '2.0.0-beta.5';
  static const String buildNumber = '2294';

  /// 关于页展示的构建号与 Android versionCode 保持同值。
  static String get displayBuildNumber => buildNumber;

  static const String copyright = '© 2026 kajolno';
}
