import base64
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


@unittest.skipUnless(sys.platform == "linux", "CNB runs the build script on Linux")
class FirebaseBuildConfigTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        scripts = self.root / ".cnb"
        scripts.mkdir()
        self.script = scripts / "build_apk.sh"
        shutil.copyfile(Path(__file__).with_name(self.script.name), self.script)
        self.config = self.root / "android/app/google-services.json"
        self.config.parent.mkdir(parents=True)
        self.fixture = b'{"project_info":{"project_id":"fixture-only"}}'
        (scripts / "build_apk.py").write_text(
            "import os, sys\nfrom pathlib import Path\n"
            "Path('build-started').touch()\n"
            "assert 'GOOGLE_SERVICES_BASE64' not in os.environ\n"
            "Path('observed').write_bytes(Path('android/app/google-services.json').read_bytes())\n"
            "sys.exit(int(os.environ.get('FIXTURE_EXIT', '0')))\n",
            encoding="utf-8",
        )
        self.env = dict(os.environ, KEYSTORE_JKS_BASE64="Zml4dHVyZQ==",
                        KEY_PROPERTIES_BASE64="YT1i", GOOGLE_SERVICES_BASE64=base64.encodebytes(self.fixture).decode())

    def invoke(self, mode):
        return subprocess.run(["bash", str(self.script), mode], cwd=self.root,
                              env=self.env, capture_output=True)

    def test_all_modes_receive_the_config_only_during_the_build(self):
        for mode in ("split", "universal", "all"):
            with self.subTest(mode=mode):
                (self.root / "observed").unlink(missing_ok=True)
                result = self.invoke(mode)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((self.root / "observed").read_bytes(), self.fixture)
                self.assertFalse(os.path.lexists(self.config))
                self.assertNotIn(self.fixture, result.stdout + result.stderr)
                self.assertNotIn(self.env["GOOGLE_SERVICES_BASE64"].strip().encode(), result.stdout + result.stderr)

    def test_failed_build_also_removes_config(self):
        self.env["FIXTURE_EXIT"] = "13"
        self.assertEqual(self.invoke("split").returncode, 13)
        self.assertFalse(os.path.lexists(self.config))

    def test_missing_or_invalid_base64_stops_before_build(self):
        for value in ("", "invalid!", "  \n"):
            with self.subTest(value=value):
                self.env["GOOGLE_SERVICES_BASE64"] = value
                self.assertNotEqual(self.invoke("split").returncode, 0)
                self.assertFalse((self.root / "build-started").exists())
                self.assertFalse(os.path.lexists(self.config))

    def test_existing_local_config_is_preserved(self):
        self.config.write_bytes(b"local")
        self.assertNotEqual(self.invoke("universal").returncode, 0)
        self.assertEqual(self.config.read_bytes(), b"local")
        self.assertFalse((self.root / "build-started").exists())
