"""Run the actual CNB release guards against an isolated, file-only Git remote."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

try:
    import yaml
except ImportError:
    yaml = None


CONFIG = Path(__file__).resolve().parents[1] / ".cnb.yml"


@unittest.skipUnless(os.name == "posix" and yaml and shutil.which("git"), "Requires Git, sh and PyYAML on Linux")
class ReleaseGuardTest(unittest.TestCase):
    def setUp(self):
        pipeline = yaml.safe_load(CONFIG.read_text("utf-8"))["main"]["push"][0]
        self.stages = pipeline["stages"]
        self.tag_check = next(s for s in self.stages if "refs/tags/" in s.get("script", ""))
        self.head_check = next(s for s in self.stages if "refs/heads/main" in s.get("script", ""))
        self.pre, *self.publish = [s for s in self.stages if s.get("type") == "git:release"]
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        # Ignore the developer's Git configuration and block all network transports,
        # even if the pipeline URL changes or the rewrite is intentionally disabled.
        self.env = {
            "HOME": tmp.name, "PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0",
            "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": f"url.{self.repo.as_uri()}.insteadOf",
            "GIT_CONFIG_VALUE_0": "https://cnb.cool/TrafArch/TrafArch.git",
            "GIT_AUTHOR_NAME": "test", "GIT_COMMITTER_NAME": "test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "RELEASE_TAG": "v2.0.0-beta.5-31001",
        }
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("commit", "--quiet", "--allow-empty", "-m", "first")
        self.env["CNB_COMMIT"] = self.git("rev-parse", "HEAD")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True).strip()

    def shell(self, script, **extra):
        result = subprocess.run(["/bin/sh", "-c", script], cwd=self.repo, env={**self.env, **extra},
                                text=True, capture_output=True, timeout=10)
        return result.returncode, result.stdout

    def test_tag_must_be_unused_before_creating_a_non_latest_pre_release(self):
        self.assertLess(self.stages.index(self.tag_check), self.stages.index(self.pre))
        self.assertIs(self.pre["options"]["preRelease"], True)
        self.assertIs(self.pre["options"]["latest"], False)
        self.assertEqual(self.shell(self.tag_check["script"]), (0, ""))
        self.git("tag", "-a", self.env["RELEASE_TAG"], "-m", "already published")
        self.assertNotEqual(self.shell(self.tag_check["script"])[0], 0)
        self.assertEqual(self.shell(self.tag_check["script"], RELEASE_TAG="v2.0.0-beta.5-31002"), (0, ""))

    def test_latest_json_is_pinned_before_the_pre_release_and_not_used_by_manual_jobs(self):
        prepare = next(s for s in self.stages if "prepare_release.py" in s.get("script", ""))
        generation = [s for s in self.stages if "prepare_latest.py" in s.get("script", "")]
        self.assertEqual(len(generation), 1)
        latest = generation[0]
        self.assertLess(self.stages.index(prepare), self.stages.index(latest))
        self.assertLess(self.stages.index(latest), self.stages.index(self.pre))
        self.assertEqual(prepare["exports"]["sums_sha256"], "RELEASE_SUMS_SHA256")
        self.assertEqual(latest["exports"]["latest_sha256"], "RELEASE_JSON_SHA256")
        manual = yaml.safe_load(CONFIG.read_text("utf-8"))["**"]["web_trigger_apk"][0]
        self.assertNotIn(latest, manual["stages"])

    def test_branch_advancing_during_upload_preserves_latest(self):
        upload = next(s for s in self.stages if "upload_release.py" in s.get("script", ""))
        self.assertLess(self.stages.index(self.pre), self.stages.index(upload))
        self.assertLess(self.stages.index(upload), self.stages.index(self.head_check))
        self.assertEqual(len(self.publish), 2)
        for stage in self.publish:
            self.assertLess(self.stages.index(self.head_check), self.stages.index(stage))
            self.assertIs(stage["options"]["overlying"], True)
            self.assertIs(stage["options"]["preRelease"], False)
            self.assertEqual(stage["options"]["tag"], self.pre["options"]["tag"])

        def assert_latest(expected):
            code, value = self.shell(self.head_check["script"])
            self.assertEqual((code, value), (0, str(expected).lower()))
            env = {self.head_check["exports"]["stdout"]: value}
            active = [s for s in self.publish if self.shell(s["if"], **env)[0] == 0]
            self.assertEqual(len(active), 1)
            self.assertIs(active[0]["options"]["latest"], expected)

        assert_latest(True)
        self.git("commit", "--quiet", "--allow-empty", "-m", "next")
        assert_latest(False)
        self.env["CNB_COMMIT"] = self.git("rev-parse", "HEAD")
        assert_latest(True)

    def test_failed_lookups_stop_the_release(self):
        for stage in (self.tag_check, self.head_check):
            with self.subTest(stage=stage["name"]):
                code, value = self.shell(stage["script"], GIT_CONFIG_COUNT="0")
                self.assertNotEqual(code, 0)
                self.assertEqual(value, "")
