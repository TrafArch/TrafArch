from pathlib import Path
import unittest
from xml.etree import ElementTree as ET


MAIN = Path(__file__).resolve().parents[1] / "android/app/src/main"
ANDROID = "{http://schemas.android.com/apk/res/android}"


class DiagnosticLogBackupTest(unittest.TestCase):
    def test_system_backup_excludes_current_and_legacy_diagnostic_logs(self):
        app = ET.parse(MAIN / "AndroidManifest.xml").getroot().find("application")
        for attribute, sections in (
            ("fullBackupContent", ["."]),
            ("dataExtractionRules", ["cloud-backup", "device-transfer"]),
        ):
            with self.subTest(attribute=attribute):
                resource = app.get(ANDROID + attribute)
                self.assertIsNotNone(resource)
                self.assertTrue(resource.startswith("@xml/"))
                rules = ET.parse(MAIN / "res" / (resource[1:] + ".xml"))
                for section in sections:
                    policy = rules.getroot().find(section)
                    self.assertIsNotNone(policy)
                    exclusions = {
                        (entry.get("domain"), entry.get("path"))
                        for entry in policy.findall("exclude")
                    }
                    self.assertIn(("root", "app_flutter/trafarch_diagnostics_v1"), exclusions)
                    self.assertIn(("root", "app_flutter/app_log.txt"), exclusions)
