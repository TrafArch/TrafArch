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
CLASSPATH_HASHES = {"kotlinDslCompileAvoidanceClasspathHashCache.bin", "resourceHashesCache.bin"}


class AndroidImageTest(unittest.TestCase):
    def test_sdk_downloads_have_independent_buildkit_stages_with_verified_inputs(self):
        sdk = (ROOT / ".cnb/android.Dockerfile").read_text("utf-8")
        self.assertIn("FROM tools AS flutter-sdk", sdk)
        self.assertIn("FROM tools AS android-sdk", sdk)
        self.assertIn("COPY --from=flutter-sdk /opt/flutter /opt/flutter", sdk)
        self.assertEqual(sdk.count("sha256sum -c -"), 2)
        self.assertIn("--no-same-owner", sdk)
        self.assertLess(sdk.index("COPY --from=flutter-sdk"), sdk.index("flutter --no-version-check precache"))
        self.assertLess(sdk.index("COPY --from=flutter-sdk"), sdk.index("bad_owner="))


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
        self.assertRegex(self.manual["docker"]["image"], r"^python:3\.12-slim-bookworm@sha256:[0-9a-f]{64}$")
        self.assertRegex(self.release["docker"]["image"], r"^python:3\.12-bookworm@sha256:[0-9a-f]{64}$")
        self.assertEqual(self.manual["stages"][:-1], self.release["stages"][:5])
        sdk, deps, prepare, reserve, sign = self.manual["stages"][:5]
        self.assertEqual([s["type"] for s in (sdk, deps)], ["docker:cache"] * 2)
        self.assertTrue(sdk["options"]["sync"])
        self.assertEqual(deps["options"]["buildArgs"]["SDK_IMAGE"], "${" + sdk["exports"]["name"] + "}")
        for stage in (prepare, sign):
            self.assertEqual(stage["image"], "${" + deps["exports"]["name"] + "}")
        self.assertEqual(reserve["lock"]["key"], "trafarch-android-version-code")
        self.assertEqual([s["name"] for s in self.manual["stages"] if "imports" in s], [sign["name"]])
        self.assertEqual(self.manual["stages"][-1]["settings"], {
            "commit": "${CNB_COMMIT}", "attachments": ["build/cnb-apk/*.apk", "build/cnb-apk/*.txt"]
        })
        self.assertFalse(any(s.get("type") == "git:release" for s in self.manual["stages"]))

    def test_four_apk_defaults_match_the_unattended_release(self):
        button, = [b for group in self.buttons for b in group["buttons"] if b.get("env", {}).get("APK_MODE") == "all"]
        inputs = button["inputs"]
        for name, values in (("TRAFARCH_GRADLE_WORKERS", {"16", "32", "48", "64"}),
                             ("TRAFARCH_GRADLE_HEAP_GB", {"8", "12", "16"}),
                             ("TRAFARCH_R8_THREADS", {"auto", "24", "32", "40", "48"}),
                             ("TRAFARCH_KOTLIN_STRATEGY", {"daemon", "in-process"})):
            self.assertEqual({v["value"] for v in inputs[name]["options"]}, values)
        root, result, _ = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        props = (root / "gradle/gradle.properties").read_text().splitlines()
        self.assertIn("org.gradle.workers.max=" + inputs["TRAFARCH_GRADLE_WORKERS"]["default"], props)
        self.assertIn("org.gradle.jvmargs=-Xmx" + inputs["TRAFARCH_GRADLE_HEAP_GB"]["default"] + "G",
                      " ".join(props).split())
        settings = dict(p.split("=", 1) for p in props)
        self.assertEqual(settings.get("android.r8.threadPoolSize", "auto"), inputs["TRAFARCH_R8_THREADS"]["default"])
        self.assertEqual(settings["kotlin.compiler.execution.strategy"], inputs["TRAFARCH_KOTLIN_STRATEGY"]["default"])

    def test_experiments_are_independent_and_auto_keeps_the_agp_default(self):
        for threads, strategy in [("24", "daemon"), ("32", "in-process"), ("48", "in-process"), ("auto", "daemon")]:
            with self.subTest(threads=threads, strategy=strategy):
                root, result, _ = self.prepare(TRAFARCH_R8_THREADS=threads, TRAFARCH_KOTLIN_STRATEGY=strategy)
                self.assertEqual(result.returncode, 0, result.stderr)
                props = dict(p.split("=", 1) for p in (root / "gradle/gradle.properties").read_text().splitlines())
                self.assertEqual(props["kotlin.compiler.execution.strategy"], strategy)
                if threads == "auto":
                    self.assertNotIn("android.r8.threadPoolSize", props)
                else:
                    self.assertEqual(props["android.r8.threadPoolSize"], threads)
                self.assertIn(f"r8={threads} kotlin={strategy}", result.stdout)

    def test_image_key_and_isolated_non_overlapping_node_caches(self):
        groups = []
        for event, pipeline in [("web_trigger_apk", self.manual), ("push", self.release)]:
            sdk, deps = (s["options"] for s in pipeline["stages"][:2])
            self.assertEqual(sdk["dockerfile"], ".cnb/android.Dockerfile")
            self.assertFalse(sdk.get("by"))
            self.assertNotIn("pubspec", (ROOT / sdk["dockerfile"]).read_text("utf-8"))
            self.assertEqual(set(deps["by"]), {
                "pubspec.yaml", "pubspec.lock", "android/gradlew", "android/gradle/wrapper/gradle-wrapper.jar",
                "android/gradle/wrapper/gradle-wrapper.properties", "android/gradle.properties",
                "android/settings.gradle.kts", "android/build.gradle.kts", "android/app/build.gradle.kts",
                ".cnb/gradle-repositories.init.gradle", ".cnb/gradle-prewarm.init.gradle", ".cnb/prewarm_android.sh",
            })
            self.assertEqual(set(deps["versionBy"]), set(deps["by"]) - {"pubspec.yaml"})
            self.assertFalse(deps.get("ignoreBuildArgsInVersion"))
            for path in [deps["dockerfile"], *deps["by"]]:
                self.assertTrue((ROOT / path).is_file(), path)
            self.assertNotIn("imports", pipeline)
            volumes = {}
            for volume in pipeline["docker"]["volumes"]:
                if volume.endswith(":data"):
                    self.assertEqual(volume, "/opt/trafarch-run:data")
                    continue
                group, path, mode = volume.replace("${CNB_EVENT}", event).split(":")
                self.assertEqual(mode, "copy-on-write")
                self.assertTrue(group and "$" not in group)
                path = Path(path)
                self.assertFalse(any(path.is_relative_to(p) or p.is_relative_to(path) for p in volumes))
                volumes[path] = group
            self.assertEqual(list(volumes), [Path(pipeline["env"]["TRAFARCH_NODE_CACHE"])])
            self.assertIn("/opt/trafarch-run:data", pipeline["docker"]["volumes"])
            for key in ("GRADLE_USER_HOME", "PUB_CACHE"):
                self.assertTrue(Path(pipeline["env"][key]).is_relative_to("/opt/trafarch-run"))
            groups.append(set(volumes.values()))
        self.assertTrue(groups[0].isdisjoint(groups[1]))

    def prepare(self, *, warm=False, seed_lock="locked", hash_seed=False, **overrides):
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
        (root / "seed/gradle/wrapper/dists").mkdir(parents=True)
        (root / "seed/gradle/wrapper/dists/fixture").write_text("ready")
        wrapper = Path("android/gradle/wrapper/gradle-wrapper.properties")
        (root / wrapper).parent.mkdir(parents=True)
        shutil.copyfile(ROOT / wrapper, root / wrapper)
        shutil.copyfile(ROOT / wrapper, root / "seed/gradle/gradle-wrapper.properties")
        if hash_seed:
            directory = root / "seed/gradle/classpath/9.7.1"
            directory.mkdir(parents=True)
            for name in CLASSPATH_HASHES | {"fileHashes.bin", "fileHashes.lock", "unknown.bin"}:
                (directory / name).write_text(name)
        if warm:
            (root / "node/pub/hosted").mkdir(parents=True)
            (root / "node/pub/hosted/package").write_text("warm")
            (root / "node/pub/.trafarch.lock").write_text("locked")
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
echo "$(readlink -f "$PUB_CACHE")" >> caches
case " $* " in
    *" --offline "*) test -f "$PUB_CACHE/hosted/package" && test -z "$MISS" ;;
    *) test -z "$FAIL_ONLINE" ;;
esac
""")
        flutter.chmod(0o755)
        env = dict(os.environ, PATH=f"{root}:" + os.environ["PATH"], ANDROID_HOME=str(root / "sdk"),
                   APK_MODE="all", GRADLE_USER_HOME=str(root / "gradle"), PUB_CACHE=str(root / "pub"),
                   TRAFARCH_PUB_SEED=str(root / "seed"), TRAFARCH_GRADLE_SEED=str(root / "seed/gradle"),
                   TRAFARCH_NODE_CACHE=str(root / "node"))
        env.update(overrides)
        process = subprocess.run(["bash", "-ec", self.manual["stages"][2]["script"]],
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
        self.assertIn("[cnb-perf] Pub cache=image", result.stdout)
        self.assertIn("[cnb-perf] Pub offline hit", result.stdout)
        self.assertIn("[cnb-perf] Pub elapsed=", result.stdout)
        self.assertEqual((root / "pub").resolve(), root / "seed/pub-cache")
        self.assertFalse((root / "node/pub").exists())
        self.assertEqual((root / "gradle/wrapper/dists").resolve(), root / "seed/gradle/wrapper/dists")
        wrapper = (ROOT / "android/gradle/wrapper/gradle-wrapper.properties").read_text("utf-8")
        version = re.search(r"gradle-([\d.]+)-bin\.zip", wrapper)[1]
        for path in ["modules-2", "build-cache-1", *(f"{version}/{d}" for d in
                     ["generated-gradle-jars", "kotlin-dsl", "groovy-dsl", "transforms"])]:
            self.assertTrue((root / "gradle/caches" / path).resolve(strict=True).is_relative_to(root / "node"))
        self.assertFalse((root / "gradle/gradle.properties").resolve().is_relative_to(root / "node"))
        self.assertFalse((root / "gradle/init.d").resolve().is_relative_to(root / "node"))

    def test_existing_pub_cache_and_mismatched_image_are_never_overwritten_by_the_seed(self):
        root, result, calls = self.prepare(warm=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "pub/hosted/package").read_text(), "warm")
        self.assertEqual(len(calls), 1)
        self.assertIn("Pub cache=node", result.stdout)
        root, result, calls = self.prepare(seed_lock="stale")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 2)
        self.assertFalse((root / "pub/hosted/package").exists())
        self.assertNotIn("Pub cache=image", result.stdout)

    def test_restore_only_content_based_gradle_indexes_into_ephemeral_storage(self):
        root, result, _ = self.prepare(hash_seed=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[cnb-perf] Gradle classpath indexes=2", result.stdout)
        destination = root / "gradle/caches/9.7.1/fileHashes"
        self.assertEqual({f.name for f in destination.iterdir()}, CLASSPATH_HASHES)
        for name in CLASSPATH_HASHES:
            self.assertEqual((destination / name).read_text(), name)
            self.assertFalse((destination / name).is_symlink())
            self.assertFalse((destination / name).resolve().is_relative_to(root / "node"))
        _, result, _ = self.prepare(hash_seed=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[cnb-perf] Gradle classpath indexes=0", result.stdout)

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
                self.assertEqual((root / "caches").read_text().splitlines(),
                                 [str(root / "seed/pub-cache"), str(root / "node/pub")])

    @unittest.skipUnless(sys.platform == "linux", "The image runs on Linux")
    def test_prewarm_keeps_only_public_dependencies_and_checks_wrapper_in_a_disposable_copy(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for name in self.manual["stages"][1]["options"]["by"]:
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, root / name)
        flutter = root / "flutter"
        flutter.write_text("""#!/bin/sh
set -eu
test "$*" = '--no-version-check pub get --enforce-lockfile --no-precompile'
mkdir -p "$PUB_CACHE/hosted"
touch "$PUB_CACHE/hosted/package"
""")
        flutter.chmod(0o755)
        (root / "android/gradlew").write_text("""#!/bin/sh
set -eu
echo "$*" >> ../commands
if ! grep -Eq '^distributionSha256Sum=[0-9a-f]{64}$' gradle/wrapper/gradle-wrapper.properties; then exit 9; fi
mkdir -p "$GRADLE_USER_HOME"/{wrapper/dists,caches/modules-2/files-2.1,caches/build-cache-1,daemon,init.d}
mkdir -p "$GRADLE_USER_HOME/caches/9.7.1/fileHashes"
for name in kotlinDslCompileAvoidanceClasspathHashCache.bin resourceHashesCache.bin fileHashes.bin unknown.bin fileHashes.lock; do
  echo fixture > "$GRADLE_USER_HOME/caches/9.7.1/fileHashes/$name"
done
touch "$GRADLE_USER_HOME"/wrapper/dists/{marker,gradle.zip.lck}
touch "$GRADLE_USER_HOME"/caches/modules-2/{files-2.1/fixture.bin,modules-2.lock,gc.properties}
touch "$GRADLE_USER_HOME"/caches/build-cache-1/private
""")
        env = dict(os.environ, PATH=f"{root}:" + os.environ["PATH"], ANDROID_HOME=str(root / "sdk"),
                   FLUTTER_ROOT=str(root / "flutter-sdk"), TRAFARCH_PUB_SEED=str(root / "seed-pub"),
                   TRAFARCH_GRADLE_SEED=str(root / "seed-gradle"))
        result = subprocess.run(["bash", ".cnb/prewarm_android.sh"], cwd=root, env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "seed-pub/pubspec.lock").read_bytes(), (ROOT / "pubspec.lock").read_bytes())
        self.assertTrue((root / "seed-pub/pub-cache/hosted/package").exists())
        seed = root / "seed-gradle"
        self.assertEqual((seed / "gradle-wrapper.properties").read_bytes(),
                         (ROOT / "android/gradle/wrapper/gradle-wrapper.properties").read_bytes())
        self.assertEqual({p.relative_to(seed).as_posix() for p in seed.rglob("*") if p.is_file()},
                         {"gradle-wrapper.properties", "wrapper/dists/marker", "caches/modules-2/files-2.1/fixture.bin"}
                         | {"classpath/9.7.1/" + name for name in CLASSPATH_HASHES})
        command = (root / "commands").read_text().split()
        self.assertIn(":app:trafArchWarmPublicDependencies", command)
        self.assertFalse(any(re.search("assemble|package|bundle|signing", arg, re.I) for arg in command))
        self.assertEqual((root / "pubspec.yaml").read_bytes(), (ROOT / "pubspec.yaml").read_bytes())

    def test_unsupported_build_or_tuning_options_stop_before_dependency_resolution(self):
        for option in ({"APK_MODE": "debug"}, {"TRAFARCH_GRADLE_WORKERS": "0"},
                       {"TRAFARCH_GRADLE_HEAP_GB": "8\norg.gradle.caching=false"},
                       {"TRAFARCH_KOTLIN_STRATEGY": "out-of-process"},
                       {"TRAFARCH_R8_THREADS": "1\norg.gradle.caching=false"}):
            with self.subTest(option=option):
                _, result, calls = self.prepare(**option)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(calls, [])
