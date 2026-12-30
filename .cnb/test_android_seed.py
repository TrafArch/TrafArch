"""Check the public Gradle image boundary without a signing environment."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class PublicSeedTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.home = self.root / "gradle"
        self.seed = self.root / "seed"
        self.tools = self.root / "toolchain"

    def put(self, path, data="fixture"):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data, "utf8")
        return path

    def command(self, script, *args, **env):
        path = ROOT / ".cnb" / script
        self.assertTrue(path.is_file(), script)
        return subprocess.run([sys.executable, "-B", str(path), *args], cwd=self.root,
                              env=dict(os.environ, **env), text=True, encoding="utf8", capture_output=True)

    def test_only_complete_content_addressed_dsl_and_public_plugin_entries_leave_the_image_builder(self):
        dsl = Path("caches/9.7.1/kotlin-dsl/scripts")
        valid = dsl / ("1" * 32)
        self.put(self.home / valid / "metadata.bin")
        self.put(self.home / valid / "classes/main.class")
        self.put(self.home / dsl / ".internal/locks/unsafe")
        self.put(self.home / dsl / ("2" * 32) / "classes/incomplete")
        self.put(self.home / "caches/9.7.1/fileHashes/fileHashes.bin")
        self.put(self.home / "daemon/private")
        cache = Path("caches/build-cache-1")
        keys = [ch * 32 for ch in "abcdef"]
        for key in keys:
            self.put(self.home / cache / key)
        self.put(self.home / cache / "build-cache-1.lock")
        tasks = (":mobile_scanner:compileReleaseKotlin", ":jni:compileReleaseJavaWithJavac",
                 ":url_launcher_android:extractReleaseAnnotations", ":app:compileReleaseKotlin",
                 ":app:packageRelease", ":other:lintVitalAnalyzeRelease")
        log = self.put(self.root / "gradle.log", "private-diagnostic\n" + "".join(
            f"Stored cache entry for task '{task}' with cache key {key}\n"
            for task, key in zip(tasks, keys)))
        result = self.command("gradle_seed.py", "collect", self.home, self.seed, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("private-diagnostic", result.stdout + result.stderr)
        files = {p.relative_to(self.seed) for p in self.seed.rglob("*") if p.is_file()}
        self.assertEqual(files, {valid / "metadata.bin", valid / "classes/main.class",
                                 *(cache / key for key in keys[:3])})
        restored = self.root / "restored"
        present = self.put(restored / cache / keys[0], "do not overwrite")
        self.put(self.seed / cache / "invalid")
        result = self.command("gradle_seed.py", "restore", self.seed, restored)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(present.read_text(), "do not overwrite")
        self.assertFalse((restored / cache / "invalid").exists())
        self.assertEqual((restored / cache / keys[1]).read_text(), "fixture")
        self.assertTrue((restored / valid / "classes/main.class").is_file())

    def test_maven_overlay_omits_unchanged_artifacts_and_includes_revised_metadata(self):
        modules = Path("caches/modules-2")
        for entry in ["files-2.1/existing.jar", "metadata-2.1/module-artifact.bin"]:
            self.put(self.tools / modules / entry, "base")
        shutil.copytree(self.tools, self.home)
        self.put(self.home / modules / "files-2.1/new.jar")
        self.put(self.home / modules / "metadata-2.1/module-artifact.bin", "next")
        self.put(self.home / modules / "metadata-2.1/gc.properties")
        self.put(self.home / modules / "modules-2.lock")
        self.put(self.home / "caches/9.7.1/fileHashes/resourceHashesCache.bin")
        self.put(self.home / "caches/9.7.1/fileHashes/fileHashes.bin")
        result = self.command("gradle_seed.py", "collect", self.home, self.seed,
                              self.put(self.root / "log"), self.tools)
        self.assertEqual(result.returncode, 0, result.stderr)
        files = {p.relative_to(self.seed).as_posix() for p in self.seed.rglob("*") if p.is_file()}
        self.assertEqual(files, {"caches/modules-2/files-2.1/new.jar",
                                 "caches/modules-2/metadata-2.1/module-artifact.bin",
                                 "classpath/9.7.1/resourceHashesCache.bin"})

    def test_restore_provisions_content_indexes_for_both_gradle_runs_without_path_history(self):
        for name in ("resourceHashesCache.bin", "kotlinDslCompileAvoidanceClasspathHashCache.bin",
                     "fileHashes.bin", "fileHashes.lock"):
            self.put(self.seed / "classpath/9.7.1" / name)
        result = self.command("gradle_seed.py", "restore", self.seed, self.home)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Gradle classpath indexes=2", result.stdout)
        hashes = self.home / "caches/9.7.1/fileHashes"
        self.assertEqual({p.name for p in hashes.iterdir()},
                         {"resourceHashesCache.bin", "kotlinDslCompileAvoidanceClasspathHashCache.bin"})
        self.put(hashes / "resourceHashesCache.bin", "already generated")
        repeated = self.command("gradle_seed.py", "restore", self.seed, self.home)
        self.assertEqual(repeated.returncode, 0, repeated.stderr)
        self.assertEqual((hashes / "resourceHashesCache.bin").read_text(), "already generated")

    def test_plugin_spec_accessors_are_the_only_keys_that_accept_the_ps_suffix(self):
        cache = Path("caches/9.7.1/kotlin-dsl")
        key = "a" * 32 + "-PS"
        for folder, name in (("accessors", key), ("accessors", key + ".tmp"), ("scripts", key)):
            self.put(self.seed / cache / folder / name / "metadata.bin")
        self.put(self.seed / "caches/build-cache-1" / key)
        result = self.command("gradle_seed.py", "restore", self.seed, self.home)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual({p.relative_to(self.home) for p in self.home.rglob("*") if p.is_file()},
                         {cache / "accessors" / key / "metadata.bin"})

    @unittest.skipUnless(os.name == "posix", "Symlinks in the Linux image")
    def test_restore_rejects_symlinks_in_compiled_scripts_and_task_entries(self):
        script = self.seed / "caches/9.7.1/kotlin-dsl/scripts" / ("1" * 32)
        self.put(script / "metadata.bin")
        private = self.put(self.root / "sensitive")
        (script / "classes").symlink_to(private)
        cache = self.seed / "caches/build-cache-1"
        cache.mkdir(parents=True)
        (cache / ("3" * 32)).symlink_to(private)
        result = self.command("gradle_seed.py", "restore", self.seed, self.home)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(p.is_file() for p in self.home.rglob("*")))

    def test_lock_mismatch_stops_before_warming_and_never_logs_private_data(self):
        sdk = self.root / "sdk"
        self.put(sdk / "packages/flutter_test/pubspec.yaml", "dependencies:\n  test_api: 0.7.12\n")
        lock = self.put(self.root / "pubspec.lock", 'packages:\n  test_api:\n    version: "0.7.14"\n')
        env = dict(FLUTTER_ROOT=str(sdk), TRAFARCH_NODE_CACHE=str(self.root / "node"),
                   CNB_RUNNER_IP="192.0.2.1", CNB_TOKEN="private-marker")
        failed = self.command("check_android_inputs.py", **env)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("test_api", failed.stderr)
        self.assertFalse((self.root / "node").exists())
        self.put(lock, 'packages:\n  test_api:\n    version: "0.7.12"\n')
        for path in ("android/settings.gradle.kts", "android/build.gradle.kts",
                     "android/app/build.gradle.kts", "android/gradle.properties",
                     "android/gradle/wrapper/gradle-wrapper.properties", "android/app/src/main/App.kt"):
            self.put(self.root / path)
        first = self.command("check_android_inputs.py", **env)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn("previous=none", first.stdout)
        self.put(self.root / "android/app/src/main/App.kt", "new input")
        changed = self.command("check_android_inputs.py", **env)
        self.assertEqual(changed.returncode, 0, changed.stderr)
        self.assertIn("changed=native", changed.stdout)
        self.assertEqual(first.stdout.split("node=")[1].split()[0], changed.stdout.split("node=")[1].split()[0])
        for text in ("private-marker", "192.0.2.1", "new input", str(self.root)):
            self.assertNotIn(text, first.stdout + changed.stdout + failed.stderr)
