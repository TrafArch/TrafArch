import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("prepare_release.py").resolve()
COMMIT = "da12" * 10


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.output = self.root / "build/cnb-apk"
        self.output.mkdir(parents=True)
        self.notes = self.root / "build/cnb-release.md"

    def stage_files(self, version="2.0.0-beta.5", code=2297):
        # Gradle has already advanced the checkout's build number.
        (self.root / "pubspec.yaml").write_text(f"version: {version}+{code + 1}\n", encoding="utf-8")
        self.apk = self.output / f"TrafArch-{version}-{code}-universal.apk"
        self.apk.write_bytes(b"already verified by the signing stage")
        self.checksum = self.output / f"SHA256SUMS-{code}-universal.txt"
        self.digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        self.checksum.write_bytes(f"{self.digest}  {self.apk.name}\n".encode("ascii"))

    def prepare(self):
        return subprocess.run([sys.executable, str(SCRIPT)], cwd=self.root, capture_output=True,
                              text=True, env=dict(os.environ, CNB_COMMIT=COMMIT))

    def test_title_uses_installed_number_and_tag_preserves_version(self):
        self.stage_files()
        result = self.prepare()
        self.assertEqual(0, result.returncode, result.stderr)
        outputs = dict(re.findall(r"^##\[set-output (\w+)=([^\]]+)\]$", result.stdout, re.M))
        self.assertEqual("TrafArch 2.0.0-beta5(2297)", outputs["title"])
        self.assertEqual("v2.0.0-beta.5-2297", outputs["tag"])
        self.assertEqual("build/cnb-apk/TrafArch-2.0.0-beta.5-2297-universal.apk", outputs["apk"])
        self.assertEqual("build/cnb-apk/SHA256SUMS-2297-universal.txt", outputs["sums"])
        notes = self.notes.read_text("utf-8")
        for value in (COMMIT, self.digest, self.apk.name, "com.kajolno.TrafArch"):
            self.assertIn(value, notes)
        self.assertNotIn("2298", notes)

    def test_stable_version_is_not_shortened(self):
        self.stage_files("2.1.0", 2301)
        result = self.prepare()
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("##[set-output title=TrafArch 2.1.0(2301)]", result.stdout)

    def test_incomplete_mixed_or_modified_outputs_never_advertise_a_release(self):
        for error in ("missing", "wrong-name", "extra-apk", "tampered", "wrong-version"):
            with self.subTest(error=error):
                self.stage_files()
                if error == "missing":
                    self.checksum.unlink()
                elif error == "wrong-name":
                    self.checksum.write_bytes(f"{self.digest}  other.apk\n".encode("ascii"))
                elif error == "extra-apk":
                    (self.output / "old.apk").write_bytes(b"stale")
                elif error == "tampered":
                    self.apk.write_bytes(b"corrupt")
                else:
                    (self.root / "pubspec.yaml").write_text("version: 2.0.0-beta.5+3000\n")
                result = self.prepare()
                self.assertNotEqual(0, result.returncode)
                self.assertNotIn("##[set-output", result.stdout)
                self.assertFalse(self.notes.exists())
                (self.output / "old.apk").unlink(missing_ok=True)
