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
        cls.config = config
        groups = yaml.safe_load((ROOT / ".cnb/web_trigger.yml").read_text("utf-8"))["branch"]
        cls.apk_buttons = [b for group in groups for b in group["buttons"] if b["event"] == "web_trigger_apk"]
        cls.routes = [(cls.manual, b["event"], b["env"]["APK_MODE"]) for b in cls.apk_buttons]
        cls.routes.append((cls.release, "push", cls.release["env"]["APK_MODE"]))

    def test_manual_buttons_only_offer_split_and_universal_as_commit_attachments(self):
        self.assertCountEqual([b["env"]["APK_MODE"] for b in self.apk_buttons], ["split", "universal"])
        self.assertFalse(any("inputs" in b for b in self.apk_buttons))
        self.assertEqual(self.release["env"]["APK_MODE"], "all")
        self.assertRegex(self.manual["docker"]["image"], r"^python:3\.12-slim-bookworm@sha256:[0-9a-f]{64}$")
        self.assertEqual(self.manual["docker"], self.release["docker"])
        self.assertEqual(self.manual["stages"][:-1], self.release["stages"][:7])
        sdk, check, tools, deps, prepare, reserve, sign = self.manual["stages"][:-1]
        self.assertEqual([s["type"] for s in (sdk, tools, deps)], ["docker:cache"] * 3)
        self.assertTrue(sdk["options"]["sync"])
        self.assertEqual(check["image"], "${" + sdk["exports"]["name"] + "}")
        self.assertEqual(tools["options"]["buildArgs"]["SDK_IMAGE"], check["image"])
        self.assertEqual(deps["options"]["buildArgs"]["GRADLE_IMAGE"], "${" + tools["exports"]["name"] + "}")
        self.assertEqual(deps["options"]["buildArgs"]["PREWARM_WORKERS"], "32")
        for stage in (prepare, sign):
            self.assertEqual(stage["image"], "${" + deps["exports"]["name"] + "}")
        self.assertEqual(reserve["lock"]["key"], "trafarch-android-version-code")
        self.assertEqual([s["name"] for s in self.manual["stages"] if "imports" in s], [sign["name"]])
        self.assertEqual(self.manual["stages"][-1]["settings"], {
            "commit": "${CNB_COMMIT}", "attachments": ["build/cnb-apk/*.apk", "build/cnb-apk/*.txt"]
        })
        self.assertFalse(any(s.get("type") == "git:release" for s in self.manual["stages"]))

    def test_slim_coordinator_uses_the_existing_git_image_for_all_release_history_access(self):
        stages = [s for s in self.release["stages"] if any(
            marker in s.get("script", "") for marker in ("git ls-remote", "prepare_latest.py"))]
        self.assertEqual(len(stages), 3)
        for stage in stages:
            self.assertEqual(stage.get("image"), "${TRAFARCH_ANDROID_IMAGE}")

    def test_trusted_prewarm_matches_the_release_images_and_cannot_reserve_or_publish(self):
        trusted = self.config.get("dev/harumakigohan", {})
        self.assertIn("push", trusted)
        auto = trusted["push"][0]
        self.assertIn("pubspec.lock", auto["ifModify"])
        self.assertIn("android/settings.gradle.kts", auto["ifModify"])
        self.assertNotIn("web_trigger_android_cache", self.config["**"])
        for branch in ("dev/harumakigohan", "main"):
            button = self.config[branch]["web_trigger_android_cache"][0]
            self.assertNotIn("ifModify", button)
            for pipeline in (auto, button):
                self.assertNotIn("imports", pipeline)
                self.assertNotIn("volumes", pipeline["docker"])
                self.assertEqual(len(pipeline["stages"]), 4)
                for stage, normal in zip(pipeline["stages"], self.release["stages"][:4], strict=True):
                    if stage.get("type") == "docker:cache":
                        self.assertTrue(stage["options"]["sync"])
                        self.assertEqual(stage, dict(normal, options=dict(normal["options"], sync=True)))
                    else:
                        self.assertEqual(stage, normal)
                        self.assertNotIn("imports", stage)
                        self.assertNotIn("reserve_version", stage["script"])

    def test_both_pipelines_display_only_build_timing_summaries_after_verification(self):
        for pipeline in (self.manual, self.release):
            sign, downstream = pipeline["stages"][6:8]
            exports = sign.get("exports", {})
            self.assertEqual(set(exports), {"gradle_timing", "flutter_timing", "plugin_cache"})
            for key in ("gradle_timing", "flutter_timing"):
                self.assertIn("${" + exports[key] + "}", downstream["name"])
            titles = [stage["name"] for stage in pipeline["stages"][7:]]
            self.assertEqual(sum("${" + exports["plugin_cache"] + "}" in name for name in titles), 1)

    def test_prewarm_button_never_appears_on_an_unrelated_branch(self):
        groups = yaml.safe_load((ROOT / ".cnb/web_trigger.yml").read_text("utf8"))["branch"]
        matches = [group for group in groups for button in group["buttons"]
                   if button["event"] == "web_trigger_android_cache"]
        self.assertEqual(len(matches), 1)
        pattern = re.compile(matches[0]["reg"])
        for branch in ("main", "dev/harumakigohan"):
            self.assertIsNotNone(pattern.search(branch))
        for branch in ("feature/main", "dev/harumakigohan-fork", "dev/demo"):
            self.assertIsNone(pattern.search(branch))

    def test_prewarm_worker_input_is_validated_before_pub_or_gradle(self):
        if sys.platform != "linux":
            self.skipTest("CNB executes Bash on Linux")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".cnb").mkdir()
            shutil.copyfile(ROOT / ".cnb/prewarm_android.sh", root / ".cnb/prewarm_android.sh")
            env = dict(os.environ, ANDROID_HOME=tmp, FLUTTER_ROOT=tmp, TRAFARCH_PUB_SEED=tmp,
                       TRAFARCH_GRADLE_SEED=tmp, PREWARM_WORKERS="32\n--debug")
            result = subprocess.run(["bash", ".cnb/prewarm_android.sh"], env=env,
                                    cwd=root, text=True, capture_output=True)
            self.assertEqual(result.returncode, 2)
            self.assertFalse((root / ".seed-gradle").exists())

    def test_all_apk_paths_use_the_same_fixed_gradle_settings(self):
        for pipeline, event, mode in self.routes:
            with self.subTest(event=event, mode=mode):
                self.assertEqual(pipeline["runner"]["cpus"], 64)
                root, result, _ = self.prepare(pipeline=pipeline, CNB_EVENT=event, APK_MODE=mode)
                self.assertEqual(result.returncode, 0, result.stderr)
                props = dict(p.split("=", 1) for p in (root / "gradle/gradle.properties").read_text().splitlines())
                self.assertEqual(props["org.gradle.workers.max"], "64")
                self.assertIn("-Xmx16G", props["org.gradle.jvmargs"].split())
                self.assertEqual(props["android.r8.threadPoolSize"], "48")
                self.assertEqual(props["kotlin.compiler.execution.strategy"], "daemon")
                self.assertIn(f"mode={mode} workers=64 heap=16GiB r8=48 kotlin=daemon", result.stdout)

    def test_prewarming_is_enabled_for_both_buttons_and_main_but_can_be_disabled(self):
        for pipeline, event, mode in self.routes:
            with self.subTest(event=event, mode=mode):
                self.assertEqual(pipeline["env"].get("TRAFARCH_PARALLEL_RELEASE"), "1")
                root, result, _ = self.prepare(pipeline=pipeline, CNB_EVENT=event, APK_MODE=mode)
                self.assertEqual(result.returncode, 0, result.stderr)
                script = root / "gradle/init.d/trafarch-kernel.init.gradle"
                self.assertEqual(script.read_bytes(), (ROOT / ".cnb/gradle-kernel.init.gradle").read_bytes())
                root, result, _ = self.prepare(pipeline=pipeline, CNB_EVENT=event, APK_MODE=mode,
                                               TRAFARCH_EARLY_KERNEL="0")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse((root / "gradle/init.d/trafarch-kernel.init.gradle").exists())

    def test_unrelated_events_do_not_install_kernel_init(self):
        for event, mode in (
            ("push", "split"), ("tag_push", "all"), ("web_trigger_update_transit", "universal"),
        ):
            with self.subTest(event=event, mode=mode):
                root, result, _ = self.prepare(CNB_EVENT=event, APK_MODE=mode, TRAFARCH_EARLY_KERNEL="1")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse((root / "gradle/init.d/trafarch-kernel.init.gradle").exists())

    def test_removed_manual_four_apk_mode_stops_before_version_reservation(self):
        root, result, calls = self.prepare(CNB_EVENT="web_trigger_apk", APK_MODE="all")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])
        self.assertFalse((root / "gradle/gradle.properties").exists())

    def test_image_key_and_isolated_non_overlapping_node_caches(self):
        groups = []
        for event, pipeline in [("web_trigger_apk", self.manual), ("push", self.release)]:
            sdk, tools, deps = (s["options"] for s in pipeline["stages"] if s.get("type") == "docker:cache")
            self.assertEqual(sdk["dockerfile"], ".cnb/android.Dockerfile")
            self.assertFalse(sdk.get("by"))
            self.assertNotIn("pubspec", (ROOT / sdk["dockerfile"]).read_text("utf-8"))
            common = {
                "android/gradlew", "android/gradle/wrapper/gradle-wrapper.jar",
                "android/gradle/wrapper/gradle-wrapper.properties", "android/gradle.properties",
                "android/settings.gradle.kts", "android/build.gradle.kts",
                ".cnb/gradle-repositories.init.gradle", ".cnb/gradle_seed.py",
            }
            self.assertEqual(set(tools["by"]), common | {".cnb/prewarm_gradle.sh"})
            self.assertNotIn("versionBy", tools)
            self.assertEqual(set(deps["by"]), common | {
                "pubspec.yaml", "pubspec.lock", "android/app/build.gradle.kts",
                ".cnb/gradle-prewarm.init.gradle", ".cnb/prewarm_android.sh",
            })
            self.assertEqual(set(deps["versionBy"]), set(deps["by"]) - {"pubspec.yaml"})
            self.assertFalse(deps.get("ignoreBuildArgsInVersion"))
            for image in (tools, deps):
                self.assertFalse(image.get("ignoreBuildArgsInVersion"))
                for path in [image["dockerfile"], *image["by"]]:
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

    def prepare(self, *, pipeline=None, warm=False, seed_lock="locked", hash_seed=False, **overrides):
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
        pipeline = pipeline or self.manual
        env = dict(os.environ | pipeline["env"], PATH=f"{root}:" + os.environ["PATH"], ANDROID_HOME=str(root / "sdk"),
                   CNB_EVENT="web_trigger_apk", APK_MODE="split",
                   GRADLE_USER_HOME=str(root / "gradle"), PUB_CACHE=str(root / "pub"),
                   TRAFARCH_PUB_SEED=str(root / "seed"), TRAFARCH_GRADLE_SEED=str(root / "seed/gradle"),
                   TRAFARCH_NODE_CACHE=str(root / "node"))
        env.update(overrides)
        process = subprocess.run(["bash", "-ec", pipeline["stages"][4]["script"]],
                                 cwd=root, env=env, text=True, capture_output=True)
        calls = (root / "calls").read_text().splitlines() if (root / "calls").exists() else []
        return root, process, calls

    def test_cold_node_can_restore_offline_and_only_overrides_cnb_gradle_settings(self):
        root, result, calls = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 1)
        for flag in ("--offline", "--enforce-lockfile", "--no-precompile"):
            self.assertIn(flag, calls[0].split())
        props = dict(line.split("=", 1) for line in (root / "gradle/gradle.properties").read_text().splitlines()
                     if line and not line.startswith("#"))
        for key in ("org.gradle.parallel", "org.gradle.caching", "kotlin.incremental"):
            self.assertEqual(props[key], "true")
        self.assertNotEqual(props.get("org.gradle.configuration-cache"), "true")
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
        for name in set(self.manual["stages"][2]["options"]["by"] + self.manual["stages"][3]["options"]["by"]):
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
        result = subprocess.run(["bash", ".cnb/prewarm_gradle.sh"], cwd=root, env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("help", (root / "commands").read_text().split())
        self.assertFalse((root / "seed-pub").exists())
        shutil.rmtree(root / ".seed-gradle", ignore_errors=True)
        shutil.copyfile(ROOT / "android/gradle/wrapper/gradle-wrapper.properties",
                        root / "android/gradle/wrapper/gradle-wrapper.properties")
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
        self.assertIn("--build-cache", command)
        self.assertIn("--max-workers=32", command)
        self.assertFalse(any(re.search("assemble|package|bundle|signing", arg, re.I) for arg in command))
        self.assertEqual((root / "pubspec.yaml").read_bytes(), (ROOT / "pubspec.yaml").read_bytes())

    def test_removed_tuning_inputs_cannot_change_the_build_or_inject_properties(self):
        baseline, clean, _ = self.prepare()
        self.assertEqual(clean.returncode, 0, clean.stderr)
        root, result, _ = self.prepare(TRAFARCH_GRADLE_WORKERS="16", TRAFARCH_GRADLE_HEAP_GB="8",
                                      TRAFARCH_KOTLIN_STRATEGY="in-process",
                                      TRAFARCH_R8_THREADS="1\norg.gradle.caching=false")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "gradle/gradle.properties").read_bytes(),
                         (baseline / "gradle/gradle.properties").read_bytes())

    def test_unsupported_build_mode_stops_before_dependency_resolution(self):
        _, result, calls = self.prepare(APK_MODE="debug")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])
