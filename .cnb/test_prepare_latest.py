"""Exercise manifest generation with real Git histories and a local CNB response."""

from contextlib import chdir, redirect_stderr, redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import prepare_latest
import prepare_release
import upload_release


PREVIOUS = "v2.0.0-beta.5-2294"
TAG = "v2.0.0-beta.5-2297"
ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64", "universal")


class LatestTest(unittest.TestCase):
    def setUp(self):
        work = self.enterContext(tempfile.TemporaryDirectory())
        self.remote = Path(work, "repo")
        self.remote.mkdir()
        self.enterContext(chdir(self.remote))
        self.enterContext(patch.dict(os.environ, {
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0",
            "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": f"url.{self.remote.as_uri()}.insteadOf",
            "GIT_CONFIG_VALUE_0": "https://cnb.cool/TrafArch/TrafArch.git",
            "GIT_AUTHOR_NAME": "test", "GIT_COMMITTER_NAME": "test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "CNB_API_ENDPOINT": "https://api.cnb.cool", "CNB_REPO_SLUG": "TrafArch/TrafArch",
            "CNB_TOKEN": "secret-test-token", "RELEASE_TAG": TAG,
        }))
        self.git("init", "-q", "--initial-branch=main")
        self.base = self.commit("feat: initial version")
        self.git("tag", "-a", PREVIOUS, "-m", "published on CNB")
        self.state = dict(tag_name=PREVIOUS, is_latest=True, prerelease=False, draft=False)
        self.status = 200
        connection = self.enterContext(patch("upload_release.HTTPSConnection")).return_value
        self.requests = []

        def request(method, path, *, headers, body):
            self.assertEqual(method, "GET")
            self.assertEqual(path, "/TrafArch/TrafArch/-/releases/latest")
            self.assertEqual(headers["Authorization"], "token secret-test-token")
            self.requests.append(path)
            response = connection.getresponse.return_value
            response.status = self.status
            response.read.return_value = json.dumps(self.state).encode()

        connection.request.side_effect = request
        self.enterContext(patch("upload_release.sleep", lambda _: None))

    @staticmethod
    def git(*args):
        return subprocess.check_output(["git", *args], encoding="utf-8", stderr=subprocess.PIPE).strip()

    def commit(self, subject):
        self.git("commit", "-q", "--allow-empty", "-m", subject)
        return self.git("rev-parse", "HEAD")

    def stage(self, commit):
        os.environ["CNB_COMMIT"] = commit
        Path("pubspec.yaml").write_text("version: 2.0.0-beta.5+2298\n")
        folder = Path("build/cnb-apk")
        folder.mkdir(parents=True)
        checksums = []
        self.packages = {}
        for abi in ABIS:
            name = f"TrafArch-2.0.0-beta.5-2297-{abi}.apk"
            data = abi.encode("ascii")
            (folder / name).write_bytes(data)
            sha = hashlib.sha256(data).hexdigest()
            self.packages[abi] = dict(file=name, bytes=len(data), sha256=sha)
            checksums.append(f"{sha}  {name}\n")
        self.sums = folder / "SHA256SUMS-2297.txt"
        self.sums.write_bytes("".join(checksums).encode("ascii"))
        with redirect_stdout(io.StringIO()) as stream:
            prepare_release.prepare(commit)
        os.environ["RELEASE_SUMS_SHA256"] = re.search(r"sums_sha256=([0-9a-f]{64})", stream.getvalue())[1]

    def generate(self, success=True):
        path = Path("build/latest.json")
        with redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
            result = prepare_latest.main()
        self.assertEqual(result, 0 if success else 1, err.getvalue())
        self.assertNotIn("secret-test-token", out.getvalue() + err.getvalue())
        if not success:
            self.assertFalse(path.exists())
            self.assertNotIn("##[set-output", out.getvalue())
            return
        raw = path.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        self.assertIn(f"##[set-output latest_sha256={digest}]", out.getvalue())
        assets = upload_release.planned_assets(TAG, os.environ["RELEASE_SUMS_SHA256"], digest)
        files = [package["file"] for package in self.packages.values()]
        self.assertEqual([asset.path.name for asset in assets], [*files, self.sums.name, "latest.json"])
        data = json.loads(raw.decode("utf-8"))
        self.assertEqual(data["format_version"], 1)
        return data["app"]

    def test_from_latest_through_exact_cnb_commit_preserves_ci_docs_and_pr_suffixes(self):
        ci = self.commit("ci: tune workers")
        self.git("tag", "v2.0.0-beta.5-2296")  # not the previous Latest
        self.git("switch", "-q", "-c", "topic")
        docs = self.commit('docs: 说明 "SHA256" (#140)')
        self.git("switch", "-q", "main")
        self.git("merge", "-q", "--no-ff", "topic", "-m", "integration with a custom subject")
        self.commit("Merge pull request #141 from team/main")
        self.commit("Merge PR #142")
        fix = self.commit("fix: preserve merge results")
        self.commit("feat: future change")
        self.stage(fix)
        app = self.generate()
        self.assertEqual(len(self.requests), 1)
        self.assertEqual(app, {
            "version": "2.0.0-beta.5", "build": 2297, "min_sdk": 26, "tag": TAG,
            "download_url": f"https://cnb.cool/TrafArch/TrafArch/-/releases/tag/{TAG}",
            "apks": self.packages,
            "checksums": {"file": self.sums.name, "sha256": hashlib.sha256(self.sums.read_bytes()).hexdigest()},
            "previous_tag": PREVIOUS,
            "notes": (f'{ci[:7]} ci: tune workers\n{docs[:7]} docs: 说明 "SHA256" (#140)\n'
                      f'{fix[:7]} fix: preserve merge results'),
        })

    def test_single_parent_merge_titles_in_project_history_do_not_hide_other_commits(self):
        self.commit("Merge branch '2.x-preview' into main")
        self.commit("Merge main into 2.x-preview: resolve conflicts")
        self.commit("Merge latest main for PR #20: resolve conflicts")
        self.commit("Merged PR 27: release")
        regular = self.commit("Merge sort benchmark")
        docs = self.commit("docs: Merge pull request #140 instructions")
        self.stage(docs)
        self.assertEqual(self.generate()["notes"], (
            f"{regular[:7]} Merge sort benchmark\n{docs[:7]} docs: Merge pull request #140 instructions"
        ))

    def test_shallow_build_includes_every_change_since_the_last_release(self):
        first = self.commit("build: adjust runner")
        tip = self.commit("test: check update")
        clone = self.remote.parent / "shallow"
        self.git("clone", "-q", "--no-tags", "--depth=1", self.remote.as_uri(), str(clone))
        with chdir(clone):
            self.assertEqual(self.git("rev-parse", "--is-shallow-repository"), "true")
            self.stage(tip)
            self.assertEqual(self.generate()["notes"],
                             f"{first[:7]} build: adjust runner\n{tip[:7]} test: check update")

    def test_first_release_has_no_previous_tag_and_a_repeat_build_has_no_new_notes(self):
        self.stage(self.base)
        self.status = 404
        app = self.generate()
        self.assertIsNone(app["previous_tag"])
        self.assertEqual(app["notes"], f"{self.base[:7]} feat: initial version")
        self.status = 200
        self.assertEqual(self.generate()["notes"], "")

    def test_api_failure_invalid_tag_or_unknown_history_stops_before_publication(self):
        self.stage(self.base)
        for status, change in ((401, {}), (500, {}), (200, {"is_latest": False}), (200, {"draft": True}),
                               (200, {"prerelease": True}), (200, {"tag_name": "--help"}),
                               (200, {"tag_name": "v2.0.0-2222"})):
            with self.subTest(status=status, change=change), patch.dict(self.state, change):
                self.status = status
                self.generate(False)

    def test_bad_or_oversized_input_does_not_announce_a_manifest(self):
        self.stage(self.base)
        with patch.dict(os.environ, RELEASE_SUMS_SHA256="0" * 64):
            self.generate(False)
        with patch("prepare_latest.MAX_LATEST_BYTES", 128):
            self.generate(False)
