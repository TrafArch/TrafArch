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
        for old in self.output.iterdir():
            old.unlink()
        (self.root / "pubspec.yaml").write_text(f"version: {version}+{code + 1}\n", encoding="utf-8")
        self.apks = {}
        self.lines = []
        for variant in ("universal", "armeabi-v7a", "arm64-v8a", "x86_64"):
            apk = self.output / f"TrafArch-{version}-{code}-{variant}.apk"
            apk.write_bytes(f"verified fixture for {variant}".encode("ascii"))
            self.apks[variant] = apk
            self.lines.append(f"{hashlib.sha256(apk.read_bytes()).hexdigest()}  {apk.name}\n")
        self.checksum = self.output / f"SHA256SUMS-{code}.txt"
        self.checksum.write_bytes("".join(self.lines).encode("ascii"))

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
        self.assertEqual("build/cnb-apk/TrafArch-2.0.0-beta.5-2297", outputs["prefix"])
        self.assertEqual("build/cnb-apk/SHA256SUMS-2297.txt", outputs["sums"])
        notes = self.notes.read_text("utf-8")
        for value in (COMMIT, self.checksum.name, "com.kajolno.TrafArch"):
            self.assertIn(value, notes)
        for variant, apk in self.apks.items():
            self.assertEqual(apk.name, f"{Path(outputs['prefix']).name}-{variant}.apk")
            self.assertIn(apk.name, notes)
            self.assertIn(hashlib.sha256(apk.read_bytes()).hexdigest(), notes)
        self.assertNotIn("2298", notes)

    def test_stable_version_is_not_shortened(self):
        self.stage_files("2.1.0", 2301)
        result = self.prepare()
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("##[set-output title=TrafArch 2.1.0(2301)]", result.stdout)

    def test_incomplete_mixed_or_modified_outputs_never_advertise_a_release(self):
        for error in ("missing", "wrong-name", "extra-apk", "extra-sums", "missing-line",
                      "duplicate-line", "tampered", "wrong-build", "wrong-version"):
            with self.subTest(error=error):
                self.stage_files()
                if error == "missing":
                    self.checksum.unlink()
                elif error == "wrong-name":
                    self.checksum.write_bytes("".join(self.lines).replace("x86_64", "other").encode("ascii"))
                elif error == "extra-apk":
                    (self.output / "old.apk").write_bytes(b"stale")
                elif error == "extra-sums":
                    (self.output / "SHA256SUMS-2297-split.txt").write_bytes(b"stale")
                elif error == "missing-line":
                    self.checksum.write_bytes("".join(self.lines[:-1]).encode("ascii"))
                elif error == "duplicate-line":
                    self.checksum.write_bytes("".join(self.lines + self.lines[:1]).encode("ascii"))
                elif error == "tampered":
                    self.apks["arm64-v8a"].write_bytes(b"corrupt")
                elif error == "wrong-build":
                    arm = self.apks["armeabi-v7a"]
                    other_name = arm.name.replace("2297", "2296")
                    arm.rename(arm.with_name(other_name))
                    self.checksum.write_bytes("".join(self.lines).replace(arm.name, other_name).encode("ascii"))
                else:
                    (self.root / "pubspec.yaml").write_text("version: 2.0.0-beta.5+3000\n")
                result = self.prepare()
                self.assertNotEqual(0, result.returncode)
                if error == "tampered":
                    self.assertIn(self.apks["arm64-v8a"].name, result.stderr)
                self.assertNotIn("##[set-output", result.stdout)
                self.assertFalse(self.notes.exists())

    def test_every_release_variant_is_mandatory(self):
        for variant in ("universal", "armeabi-v7a", "arm64-v8a", "x86_64"):
            with self.subTest(variant=variant):
                self.stage_files()
                self.apks[variant].unlink()
                self.checksum.write_bytes("".join(line for line in self.lines if variant not in line).encode("ascii"))
                result = self.prepare()
                self.assertNotEqual(0, result.returncode)
                self.assertIn(self.apks[variant].name, result.stderr)
                self.assertNotIn("##[set-output", result.stdout)
                self.assertFalse(self.notes.exists())
