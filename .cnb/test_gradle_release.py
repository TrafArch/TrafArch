"""Exercise the Linux CI launcher with a fake wrapper, without invoking Android."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import build_apk


@unittest.skipUnless(sys.platform == "linux", "The CNB Android image runs on Linux")
class GradleReleaseTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(scratch.name)
        self.wrapper = Path("android/gradlew")
        self.wrapper.parent.mkdir()
        self.original = b"""#!/usr/bin/env python3
import json, os, sys
phase = os.environ.get("TRAFARCH_NATIVE_PHASE")
with open("calls", "a") as f:
    print(json.dumps([phase, sys.argv[1:]]), file=f)
if phase == os.environ.get("FAIL_PHASE", "never"):
    sys.exit(9)
"""
        self.wrapper.write_bytes(self.original)
        self.wrapper.chmod(0o755)
        self.args = ["-q", "-Ptarget=lib/main.dart", "-Pdart-defines=VEVTVF9GTEFHPTE=", "-Pexample=a b"]

    def invoke(self, args, enabled=True, **env):
        variables = dict(CNB_EVENT="push", APK_MODE="all", TRAFARCH_EARLY_KERNEL="1",
                         GRADLE_USER_HOME=os.getcwd())
        variables.update(env)
        with patch.dict(os.environ, variables), build_apk.release_launcher(enabled):
            result = subprocess.run(["./gradlew", *args], cwd="android", capture_output=True)
        self.assertEqual(self.wrapper.read_bytes(), self.original)
        self.assertTrue(os.access(self.wrapper, os.X_OK))
        self.assertEqual({p.name for p in self.wrapper.parent.iterdir()}, {"gradlew", "calls"})
        self.assertNotIn(b"VEVTVF", result.stdout + result.stderr)
        trace = self.wrapper.parent / "calls"
        calls = [json.loads(line) for line in trace.read_text().splitlines()]
        trace.unlink()
        return result.returncode, calls

    def test_only_the_warm_pass_excludes_flutter_tasks(self):
        for event, mode, flags in (
            ("push", "all", ["-Psplit-per-abi=true"]),
            ("web_trigger_apk", "split", ["-Psplit-per-abi=true"]),
            ("web_trigger_apk", "universal", []),
        ):
            with self.subTest(mode=mode):
                options = self.args + flags
                requested = options + ["assembleRelease"]
                code, calls = self.invoke(requested, CNB_EVENT=event, APK_MODE=mode)
                self.assertEqual(code, 0)
                self.assertEqual(calls, [
                    ["warm", options + ["-x", ":app:copyFlutterAssetsRelease", "-x",
                                        ":app:compileFlutterBuildRelease", ":trafArchWarmRelease"]],
                    ["verify", requested],
                ])

    def test_disabled_mismatched_dry_run_and_other_tasks_use_the_unmodified_call(self):
        for extra, env in (
            (["assembleRelease"], {"enabled": False}), (["assembleRelease"], {"APK_MODE": "split"}),
            (["assembleRelease"], {"CNB_EVENT": "web_trigger_apk"}), (["help"], {}),
            (["assembleRelease"], {"CNB_EVENT": "web_trigger_update_transit", "APK_MODE": "split"}),
            (["assembleRelease"], {"CNB_EVENT": "web_trigger_apk", "APK_MODE": "universal", "TRAFARCH_EARLY_KERNEL": "0"}),
            (["--dry-run", "assembleRelease"], {}), (["assembleRelease", "bundleRelease"], {}),
        ):
            args = self.args + extra
            with self.subTest(extra=extra, env=env):
                self.assertEqual(self.invoke(args, **env), (0, [[None, args]]))

    def test_native_or_formal_failure_cannot_be_masked(self):
        for phase, count in (("warm", 1), ("verify", 2)):
            with self.subTest(phase=phase):
                code, calls = self.invoke(self.args + ["assembleRelease"], FAIL_PHASE=phase)
                self.assertEqual((code, len(calls)), (9, count))

    def test_wrapper_restored_on_flutter_exception(self):
        with self.assertRaisesRegex(RuntimeError, "abort"), build_apk.release_launcher(True):
            self.assertNotEqual(self.wrapper.read_bytes(), self.original)
            raise RuntimeError("abort")
        self.assertEqual(self.wrapper.read_bytes(), self.original)
