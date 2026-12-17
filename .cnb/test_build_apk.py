import hashlib
import json
import os
import tempfile
import threading
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import build_apk


BADGING = """package: name='com.kajolno.TrafArch' versionCode='2345' versionName='2.0.0-beta2'
application-label:'TrafArch'
launchable-activity: name='com.kajolno.TrafArch.MainActivity' label='' icon=''
"""
SIGNATURE = ("Number of signers: 1\n"
             "V2 Signer: certificate SHA-256 digest: 3b86c43104ea366997126a8d1600a34b3ccaf83c212a30159eb0853e2e1312b5")


class ApkVerificationTest(unittest.TestCase):
    def check_identity(self, badging=BADGING, manifest="", signature=SIGNATURE):
        build_apk.check_identity(badging, manifest, signature, "2.0.0-beta2", 2345)

    def test_release_identity(self):
        self.check_identity()

    def test_rejects_wrong_package_version_code_version_name_or_label(self):
        for expected in ("com.kajolno.TrafArch", "2345", "2.0.0-beta2", "application-label:'TrafArch'"):
            with self.subTest(field=expected), self.assertRaises(ValueError):
                self.check_identity(badging=BADGING.replace(expected, "unexpected"))

    def test_rejects_wrong_or_extra_signer(self):
        for signature in (SIGNATURE.replace("3b86", "1234"), SIGNATURE.replace("signers: 1", "signers: 2"),
                          SIGNATURE + "\n" + SIGNATURE.splitlines()[1].replace("3b86", "1234")):
            with self.subTest(signature=signature), self.assertRaises(ValueError):
                self.check_identity(signature=signature)

    def test_rejects_debug_test_only_and_dependent_split_apks(self):
        for attribute in ("debuggable", "testOnly", "isSplitRequired"):
            with self.subTest(attribute=attribute), self.assertRaises(ValueError):
                self.check_identity(manifest=f"A: android:{attribute}(0x01010272)=(type 0x12)0xffffffff")
        with self.assertRaises(ValueError):
            self.check_identity(manifest='A: split="config.arm64_v8a" (Raw: "config.arm64_v8a")')

    def test_abi_checks_require_the_flutter_runtime_and_app_for_each_architecture(self):
        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / "sample.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                for name in ("lib/arm64-v8a/libflutter.so", "lib/arm64-v8a/libapp.so"):
                    archive.writestr(name, b"fixture")
            build_apk.check_native_libraries(apk, {"arm64-v8a"})
            with self.assertRaises(ValueError):
                build_apk.check_native_libraries(apk, {"armeabi-v7a", "arm64-v8a", "x86_64"})
            with zipfile.ZipFile(apk, "a") as archive:
                archive.writestr("lib/x86_64/libflutter.so", b"fixture")
            with self.assertRaises(ValueError):
                build_apk.check_native_libraries(apk, {"arm64-v8a", "x86_64"})
            with self.assertRaises(ValueError):
                build_apk.check_native_libraries(apk, {"arm64-v8a"})


class BuildOutputTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(temp.name)
        Path("pubspec.yaml").write_text("version: 2.0.0-beta2+2345\n", encoding="utf-8")
        self.flutter_output = Path("build/app/outputs/flutter-apk")
        self.flutter_output.mkdir(parents=True)

    def simulate_flutter(self, command, *, check, env=None):
        self.assertTrue(check)
        self.assertEqual(command[:4], ["flutter", "--no-version-check", "build", "apk"])
        self.assertEqual(env["FLUTTER_SUPPRESS_ANALYTICS"], "true")
        self.assertIn("--release", command)
        self.assertIn("--no-pub", command)
        self.assertEqual(command[command.index("--target") + 1], "lib/main.dart")
        self.assertEqual(command[command.index("--target-platform") + 1], "android-arm,android-arm64,android-x64")
        abis = ("armeabi-v7a", "arm64-v8a", "x86_64")
        split = "--split-per-abi" in command
        with_universal = (env or {}).get("ORG_GRADLE_PROJECT_trafarchUniversalWithSplits") == "true"
        files = {}
        if split:
            files.update({f"app-{abi}-release.apk": [abi] for abi in abis})
        if not split or with_universal:
            files["app-release.apk"] = abis
        for name, abis in files.items():
            with zipfile.ZipFile(self.flutter_output / name, "w") as archive:
                for abi in abis:
                    for library in ("libapp.so", "libflutter.so"):
                        archive.writestr(f"lib/{abi}/{library}", b"fixture")
        Path("pubspec.yaml").write_text("version: 2.0.0-beta2+2346\n", encoding="utf-8")

    def run_build(self, mode, signing=SIGNATURE, flutter=None):
        def android_tools(command, **kwargs):
            tool = Path(command[0]).stem
            if tool == "aapt":
                return BADGING if command[2] == "badging" else ""
            if tool == "apksigner":
                return signing
            self.assertEqual(tool, "zipalign")
            return ""

        with patch.dict(os.environ, ANDROID_HOME=os.getcwd()), \
                patch("subprocess.run", side_effect=flutter or self.simulate_flutter) as run, \
                patch("subprocess.check_output", side_effect=android_tools), patch("builtins.print") as log:
            build_apk.build(mode)
        run.assert_called_once()
        self.assertEqual(build_apk.source_version(), ("2.0.0-beta2", 2346))
        return "\n".join(str(c.args[0]) for c in log.call_args_list)

    def test_flutter_timings_are_reported_without_publishing_diagnostics_or_arbitrary_fields(self):
        def instrumented(command, **kwargs):
            paths = [s.split("=", 1)[1] for s in command if s.startswith("--performance-measurement-file=")]
            self.assertEqual(len(paths), 1)
            path = Path(paths[0])
            self.assertTrue(path.is_absolute())
            path.write_text(json.dumps({"targets": [
                {"name": "android_aot_release_android-arm64", "elapsedMilliseconds": 32456,
                 "skipped": False, "succeeded": True, "extra": "private-diagnostic"},
                {"name": "private-diagnostic\nextra output", "elapsedMilliseconds": 80000},
            ]}))
            self.simulate_flutter(command, **kwargs)

        log = self.run_build("all", flutter=instrumented)
        self.assertIn("android_aot_release_android-arm64", log)
        self.assertIn("32456ms", log)
        self.assertNotIn("private-diagnostic", log)
        self.assertEqual(len(list(Path("build/cnb-apk").iterdir())), 5)

    def test_corrupt_optional_timings_do_not_hide_signature_failure(self):
        def truncated(command, **kwargs):
            for arg in command:
                if arg.startswith("--performance-measurement-file="):
                    Path(arg.split("=", 1)[1]).write_text('{"targets": [')
            self.simulate_flutter(command, **kwargs)

        with self.assertRaisesRegex(ValueError, "certificate"):
            self.run_build("all", signing=SIGNATURE.replace("3b86", "1234"), flutter=truncated)
        self.assertFalse(Path("build/cnb-apk").exists())

    def test_only_verified_four_apk_builds_export_rounded_hook_and_kernel_times(self):
        def instrumented(command, **kwargs):
            path = next(arg.split("=", 1)[1] for arg in command if arg.startswith("--performance-measurement-file="))
            Path(path).write_text(json.dumps({"targets": [
                {"name": "build_hooks", "elapsedMilliseconds": 9961},
                {"name": "kernel_snapshot_program", "elapsedMilliseconds": 23721},
                {"name": "build_hooks", "elapsedMilliseconds": 35000, "skipped": True},
                {"name": "build_hooks", "elapsedMilliseconds": "private-output"},
                {"name": "other", "elapsedMilliseconds": 83201, "input": "private-path"},
            ]}))
            self.simulate_flutter(command, **kwargs)

        log = self.run_build("all", flutter=instrumented)
        outputs = [line for line in log.splitlines() if line.startswith("##[set-output")]
        self.assertEqual(outputs, ["##[set-output flutter_timing=Hooks 10.0s / Kernel 23.7s]"])
        self.assertNotIn("private-", log)
        self.assertEqual(len(list(Path("build/cnb-apk").iterdir())), 5)

    def test_unavailable_hooks_do_not_turn_into_a_false_cache_hit(self):
        log = self.run_build("all")
        self.assertIn("##[set-output flutter_timing=Hooks n/a / Kernel n/a]", log)

    def test_manual_builds_keep_their_existing_logs_without_timing_exports(self):
        self.assertNotIn("##[set-output", self.run_build("split"))

    def check_published(self, mode, variants):
        self.run_build(mode)
        directory = Path("build/cnb-apk")
        apks = sorted(directory.glob("*.apk"))
        self.assertEqual([f"TrafArch-2.0.0-beta2-2345-{abi}.apk" for abi in sorted(variants)],
                         [apk.name for apk in apks])
        manifest = directory / ("SHA256SUMS-2345.txt" if mode == "all" else f"SHA256SUMS-2345-{mode}.txt")
        self.assertEqual(list(directory.glob("*.txt")), [manifest])
        ordered = [directory / f"TrafArch-2.0.0-beta2-2345-{variant}.apk" for variant in variants]
        self.assertEqual(manifest.read_text().splitlines(),
                         [f"{hashlib.sha256(apk.read_bytes()).hexdigest()}  {apk.name}" for apk in ordered])

    def test_split_publishes_all_three_checked_apks(self):
        self.check_published("split", ["armeabi-v7a", "arm64-v8a", "x86_64"])

    def test_universal_publishes_one_checked_apk(self):
        self.check_published("universal", ["universal"])

    def test_release_builds_all_four_apks_once_with_one_checksum_file(self):
        self.check_published("all", ["arm64-v8a", "armeabi-v7a", "x86_64", "universal"])

    def test_four_verifiers_run_concurrently_and_report_in_download_order(self):
        ready = threading.Barrier(4, timeout=4)
        verify = build_apk.verify_apk

        def synchronized(*args):
            ready.wait()
            return verify(*args)

        with patch.object(build_apk, "verify_apk", side_effect=synchronized) as checks:
            log = self.run_build("all")
        self.assertEqual(checks.call_count, 4)
        names = [line.split()[0] for line in log.splitlines() if "certificateSHA256=" in line]
        self.assertEqual(names, [f"TrafArch-2.0.0-beta2-2345-{v}.apk" for v in
                                 ("arm64-v8a", "armeabi-v7a", "x86_64", "universal")])

    def test_last_verifier_failing_never_reports_or_publishes_partial_results(self):
        verify = build_apk.verify_apk

        def reject_universal(apk, *args):
            verify(apk, *args)
            if apk.name == "app-release.apk":
                raise ValueError("rejected Universal")

        with patch.object(build_apk, "verify_apk", side_effect=reject_universal), \
                patch("subprocess.run", side_effect=self.simulate_flutter), \
                patch.dict(os.environ, ANDROID_HOME=os.getcwd()), \
                patch("subprocess.check_output", side_effect=lambda cmd, **k:
                      {"aapt": BADGING, "apksigner": SIGNATURE, "zipalign": ""}[Path(cmd[0]).stem]), \
                patch("builtins.print") as log, self.assertRaisesRegex(ValueError, "rejected Universal"):
            build_apk.build("all")
        self.assertFalse(any("certificateSHA256=" in str(c) for c in log.call_args_list))
        self.assertFalse(Path("build/cnb-apk").exists())
        self.assertEqual(list(Path("build").glob(".cnb-apk-*")), [])

    def test_universal_cannot_advertise_an_unsupported_architecture(self):
        def with_extra_abi(*args, **kwargs):
            self.simulate_flutter(*args, **kwargs)
            with zipfile.ZipFile(self.flutter_output / "app-release.apk", "a") as archive:
                archive.writestr("lib/x86/libplugin.so", b"fixture")

        with self.assertRaisesRegex(ValueError, "app-release.apk contains .*'x86'"):
            self.run_build("all", flutter=with_extra_abi)
        self.assertFalse(Path("build/cnb-apk").exists())

    def test_release_missing_one_output_cannot_reuse_an_older_apk(self):
        stale = self.flutter_output / "app-x86_64-release.apk"
        stale.write_bytes(b"an earlier build")

        def missing_last_apk(*args, **kwargs):
            self.assertFalse(stale.exists())
            self.simulate_flutter(*args, **kwargs)
            stale.unlink()

        with patch.object(build_apk, "verify_apk") as verify, \
                self.assertRaisesRegex(FileNotFoundError, "app-x86_64-release.apk"):
            self.run_build("all", flutter=missing_last_apk)
        verify.assert_not_called()
        self.assertFalse(Path("build/cnb-apk").exists())

    def test_a_failed_signature_publishes_nothing_and_removes_stale_attachments(self):
        output = Path("build/cnb-apk")
        output.mkdir()
        (output / "stale.apk").write_bytes(b"fixture")
        with self.assertRaisesRegex(ValueError, "certificate"):
            self.run_build("split", signing=SIGNATURE.replace("3b86", "1234"))
        self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
