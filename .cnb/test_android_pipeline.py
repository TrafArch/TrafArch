"""Exercise the actual CNB prepare stage with stand-ins for the SDK executables."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    import yaml
except ImportError:
    yaml = None


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(yaml, "Install PyYAML to exercise the resolved CNB pipelines")
class AndroidPipelineTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        config = yaml.safe_load((ROOT / ".cnb.yml").read_text("utf-8"))
        cls.manual = config["**"]["web_trigger_apk"][0]
        cls.release = config["main"]["push"][0]
        cls.buttons = yaml.safe_load((ROOT / ".cnb/web_trigger.yml").read_text("utf-8"))["branch"]

    def test_four_apk_button_uses_release_build_without_publishing_a_release(self):
        modes = {button["env"]["APK_MODE"] for group in self.buttons for button in group["buttons"]
                 if button["event"] == "web_trigger_apk"}
        self.assertEqual(modes, {"all", "split", "universal"})
        self.assertEqual(self.release["env"]["APK_MODE"], "all")
        self.assertEqual(self.manual["stages"][:3], self.release["stages"][:3])
        self.assertEqual(self.manual["stages"][-1]["settings"], {
            "commit": "${CNB_COMMIT}", "attachments": ["build/cnb-apk/*.apk", "build/cnb-apk/*.txt"]
        })
        self.assertFalse(any(s.get("type") == "git:release" for s in self.manual["stages"]))

    def test_four_apk_defaults_match_the_unattended_release(self):
        button, = [b for group in self.buttons for b in group["buttons"] if b.get("env", {}).get("APK_MODE") == "all"]
        inputs = button["inputs"]
        for name, values in (("TRAFARCH_GRADLE_WORKERS", {"16", "32", "48", "64"}),
                             ("TRAFARCH_GRADLE_HEAP_GB", {"8", "12", "16"})):
            self.assertEqual({v["value"] for v in inputs[name]["options"]}, values)
        root, result, _ = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        props = (root / "gradle/gradle.properties").read_text().splitlines()
        self.assertIn("org.gradle.workers.max=" + inputs["TRAFARCH_GRADLE_WORKERS"]["default"], props)
        self.assertIn("org.gradle.jvmargs=-Xmx" + inputs["TRAFARCH_GRADLE_HEAP_GB"]["default"] + "G",
                      " ".join(props).split())

    def test_image_key_and_isolated_non_overlapping_node_caches(self):
        groups = []
        wrapper = (ROOT / "android/gradle/wrapper/gradle-wrapper.properties").read_text("utf-8")
        version = re.search(r"gradle-([\d.]+)-bin\.zip", wrapper)[1]
        for event, pipeline in [("web_trigger_apk", self.manual), ("push", self.release)]:
            build = pipeline["docker"]["build"]
            self.assertIsInstance(build, dict)
            self.assertEqual(set(build["by"]), {"pubspec.yaml", "pubspec.lock"})
            self.assertIn("pubspec.lock", build["versionBy"])
            self.assertNotIn("pubspec.yaml", build["versionBy"])
            volumes = {}
            for volume in pipeline["docker"]["volumes"]:
                group, path, mode = volume.replace("${CNB_EVENT}", event).split(":")
                self.assertEqual(mode, "copy-on-write")
                self.assertTrue(group and "$" not in group)
                path = Path(path)
                self.assertTrue(path == Path("/root/.pub-cache") or
                                path.is_relative_to("/root/.gradle/caches") or
                                path == Path("/root/.gradle/wrapper/dists"))
                self.assertFalse(any(path.is_relative_to(p) or p.is_relative_to(path) for p in volumes))
                volumes[path] = group
            for required in ("wrapper/dists", "caches/modules-2", "caches/build-cache-1",
                             f"caches/{version}/transforms", f"caches/{version}/generated-gradle-jars",
                             f"caches/{version}/kotlin-dsl", f"caches/{version}/groovy-dsl"):
                self.assertIn(Path("/root/.gradle") / required, volumes)
            self.assertIn(Path(pipeline["env"]["PUB_CACHE"]), volumes)
            groups.append(set(volumes.values()))
        self.assertTrue(groups[0].isdisjoint(groups[1]))

    def prepare(self, *, warm=False, seed_lock="locked", **overrides):
        if sys.platform != "linux":
            self.skipTest("The CNB stage runs on Linux")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        shutil.copytree(ROOT / ".cnb", root / ".cnb")
        (root / "pubspec.lock").write_text("locked")
        (root / "seed/pub-cache/hosted").mkdir(parents=True)
        (root / "seed/pub-cache/hosted/package").write_text("package")
        (root / "seed/pubspec.lock").write_text(seed_lock)
        if warm:
            (root / "pub/hosted").mkdir(parents=True)
            (root / "pub/hosted/package").write_text("warm")
            (root / "pub/.trafarch.lock").write_text("locked")
        aapt = root / "sdk/build-tools/37.0.0/aapt"
        aapt.parent.mkdir(parents=True)
        aapt.write_text("#!/bin/sh\nexit 0\n")
        aapt.chmod(0o755)
        flutter = root / "flutter"
        flutter.write_text("""#!/bin/sh
test "$FLUTTER_SUPPRESS_ANALYTICS" = true && test "$1" = --no-version-check || exit 4
case " $* " in
    *" --version "*) exit 0 ;;
    *" pub get "*) ;;
    *) exit 3 ;;
esac
echo "$*" >> calls
case " $* " in
    *" --offline "*) test -f "$PUB_CACHE/hosted/package" && test -z "$MISS" ;;
    *) test -z "$FAIL_ONLINE" ;;
esac
""")
        flutter.chmod(0o755)
        env = dict(os.environ, PATH=f"{root}:" + os.environ["PATH"], ANDROID_HOME=str(root / "sdk"),
                   APK_MODE="all", GRADLE_USER_HOME=str(root / "gradle"), PUB_CACHE=str(root / "pub"),
                   TRAFARCH_PUB_SEED=str(root / "seed"))
        env.update(overrides)
        process = subprocess.run(["bash", "-ec", self.manual["stages"][0]["script"]],
                                 cwd=root, env=env, text=True, capture_output=True)
        calls = (root / "calls").read_text().splitlines() if (root / "calls").exists() else []
        return root, process, calls

    def test_cold_node_can_restore_offline_and_only_overrides_cnb_gradle_settings(self):
        root, result, calls = self.prepare(TRAFARCH_GRADLE_WORKERS="16", TRAFARCH_GRADLE_HEAP_GB="8")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 1)
        for flag in ("--offline", "--enforce-lockfile", "--no-precompile"):
            self.assertIn(flag, calls[0].split())
        props = dict(line.split("=", 1) for line in (root / "gradle/gradle.properties").read_text().splitlines()
                     if line and not line.startswith("#"))
        for key in ("org.gradle.parallel", "org.gradle.caching", "kotlin.incremental"):
            self.assertEqual(props[key], "true")
        self.assertNotEqual(props.get("org.gradle.configuration-cache"), "true")
        self.assertEqual(props["org.gradle.workers.max"], "16")
        self.assertIn("-Xmx8G", props["org.gradle.jvmargs"].split())
        self.assertEqual((root / "pubspec.lock").read_text(), "locked")
        self.assertIn("[cnb-perf] Pub cache seeded from image", result.stdout)
        self.assertIn("[cnb-perf] Pub offline hit", result.stdout)
        self.assertIn("[cnb-perf] Pub elapsed=", result.stdout)
        self.assertEqual((root / "pub/.trafarch.lock").read_text(), "locked")

    def test_existing_pub_cache_and_mismatched_image_are_never_overwritten_by_the_seed(self):
        root, result, calls = self.prepare(warm=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "pub/hosted/package").read_text(), "warm")
        self.assertEqual(len(calls), 1)
        self.assertNotIn("seeded from image", result.stdout)
        root, result, calls = self.prepare(seed_lock="stale")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 2)
        self.assertFalse((root / "pub/hosted/package").exists())
        self.assertNotIn("seeded from image", result.stdout)

    def test_cache_miss_retries_online_once_without_relaxing_the_lock(self):
        for fail in ("", "yes"):
            with self.subTest(online_fails=bool(fail)):
                root, result, calls = self.prepare(MISS="yes", FAIL_ONLINE=fail)
                self.assertEqual(len(calls), 2)
                self.assertIn("--offline", calls[0].split())
                self.assertNotIn("--offline", calls[1].split())
                self.assertTrue(all("--enforce-lockfile" in c.split() for c in calls))
                self.assertEqual(result.returncode != 0, bool(fail))
                self.assertEqual((root / "pubspec.lock").read_text(), "locked")
                self.assertEqual((root / "pub/.trafarch.lock").exists(), not fail)

    def test_unsupported_build_or_tuning_options_stop_before_dependency_resolution(self):
        for option in ({"APK_MODE": "debug"}, {"TRAFARCH_GRADLE_WORKERS": "0"},
                       {"TRAFARCH_GRADLE_HEAP_GB": "8\norg.gradle.caching=false"}):
            with self.subTest(option=option):
                _, result, calls = self.prepare(**option)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(calls, [])
