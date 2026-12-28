import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'app/trafarch_app.dart';
import 'app/legal_consent_gate.dart';
import 'app/theme/safe_error_screen.dart';
import 'app/third_party_licenses.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerThirdPartyLicenses();
  // Send the request before drawing, but let the local consent lookup start
  // while Android acknowledges the window mode.
  final edgeToEdge = SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.edgeToEdge,
  );
  installReleaseErrorPresentation();
  runApp(const LegalConsentGate(child: TransitCardAnalyzerApp()));
  await edgeToEdge;
}
