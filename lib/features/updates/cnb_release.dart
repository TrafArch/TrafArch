/// A release is immutable: the Latest alias is never consulted during a download.
class CnbRelease {
  static const root = 'https://cnb.cool/TrafArch/TrafArch/-/releases';
  static const latest = '$root/latest/download/latest.json';
  static const abis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
  static const universal = 'universal';
  static const maxApkBytes = 256 * 1024 * 1024;
  static final _version = RegExp(r'^[0-9A-Za-z.-]{1,128}$');
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  static final _tag = RegExp(r'^v[0-9A-Za-z.-]{1,128}-[1-9][0-9]{0,9}$');

  CnbRelease._(this.tag, this.previousTag, this.minSdk, this.apks);
  final String tag;
  final String? previousTag;
  final int minSdk;
  final Map<String, ApkTarget> apks;
  Uri get page => Uri.parse('$root/tag/$tag');

  factory CnbRelease.fromJson(Map app) {
    final version = app['version'];
    final build = app['build'];
    final sdk = app['min_sdk'];
    final previous = app['previous_tag'];
    final tag = 'v$version-$build';
    final apks = app['apks'];
    final sums = app['checksums'];
    if (version is! String ||
        !_version.hasMatch(version) ||
        build is! int ||
        build < 1 ||
        build > 2100000000 ||
        sdk is! int ||
        sdk < 1 ||
        app['tag'] != tag ||
        app['download_url'] != '$root/tag/$tag' ||
        (previous != null &&
            (previous is! String || !_tag.hasMatch(previous))) ||
        sums is! Map ||
        sums['file'] != 'SHA256SUMS-$build.txt' ||
        sums['sha256'] is! String ||
        !_digest.hasMatch(sums['sha256']) ||
        apks is! Map) {
      throw const FormatException('Invalid CNB release');
    }
    final targets = <String, ApkTarget>{};
    for (final abi in [...abis, universal]) {
      final entry = apks[abi];
      final file = 'TrafArch-$version-$build-$abi.apk';
      if (entry is! Map ||
          entry['file'] != file ||
          entry['bytes'] is! int ||
          (entry['bytes'] as int) < 1 ||
          (entry['bytes'] as int) > maxApkBytes ||
          entry['sha256'] is! String ||
          !_digest.hasMatch(entry['sha256'])) {
        throw const FormatException('Invalid CNB APK');
      }
      targets[abi] = ApkTarget._(
        version,
        build,
        sdk,
        abi,
        file,
        entry['bytes'],
        entry['sha256'],
        Uri.https(
          'cnb.cool',
          '/TrafArch/TrafArch/-/releases/download/$tag/$file',
        ),
      );
    }
    return CnbRelease._(
      tag,
      previous as String?,
      sdk,
      Map.unmodifiable(targets),
    );
  }

  /// The device's ordering matters, including for devices with ABI translation.
  ApkTarget? select(Iterable<String> supported) {
    for (final abi in supported) {
      if (abis.contains(abi)) return apks[abi];
    }
    return null;
  }
}

class ApkTarget {
  const ApkTarget._(
    this.version,
    this.build,
    this.minSdk,
    this.abi,
    this.file,
    this.bytes,
    this.sha256,
    this.uri,
  );
  final String version, abi, file, sha256;
  final int build, minSdk, bytes;
  final Uri uri;

  Map<String, Object> toMap() => {
    'version': version,
    'build': build,
    'minSdk': minSdk,
    'abi': abi,
    'bytes': bytes,
    'sha256': sha256,
  };
}
