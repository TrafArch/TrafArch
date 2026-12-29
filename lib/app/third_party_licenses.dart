import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Makes bundled third-party resources available in the app license registry.
void registerThirdPartyLicenses() {
  void register(String name, String noticePath, String licensePath) {
    LicenseRegistry.addLicense(() async* {
      final attribution = await rootBundle.loadString(noticePath);
      final license = await rootBundle.loadString(licensePath);
      yield LicenseEntryWithLineBreaks([name], '$attribution\n\n$license');
    });
  }

  register(
    'PN532-Aime-Reader / Amusement IC substitution tables',
    'third_party/amusement_ic/README.md',
    'third_party/amusement_ic/MPL-2.0.txt',
  );
  register(
    'Rail Map Generator Palette data',
    'third_party/railmapgen_palette/README.md',
    'third_party/railmapgen_palette/GPL-3.0.txt',
  );
}
