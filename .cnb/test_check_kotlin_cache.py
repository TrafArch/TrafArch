"""The local A/B/A probe must never switch to an APK or signing task."""

from contextlib import redirect_stdout
import io
from pathlib import Path
from subprocess import CompletedProcess
import unittest
from unittest.mock import patch

import check_kotlin_cache as probe


class CacheProbeTest(unittest.TestCase):
    def run_probe(self, *, r8, outcomes=()):
        self.projects = []

        def checkout(dest, code):
            self.projects.append((dest, code))

        def gradle(cmd, *, cwd, **kwargs):
            index = len(self.projects) - 1
            self.assertEqual(cwd, self.projects[index][0] / "android")
            self.assertIn("--offline", cmd)
            self.assertIn("-PunsignedApk=true", cmd)
            self.assertIn("--no-configuration-cache", cmd)
            self.assertNotIn("--debug", cmd)
            self.assertNotIn("--info", cmd)
            for task in ("compileFlutterBuildRelease", "copyFlutterAssetsRelease"):
                self.assertEqual(cmd[cmd.index(":app:" + task) - 1], "-x")
            tasks = [arg for i, arg in enumerate(cmd) if arg.startswith(":") and cmd[i - 1] != "-x"]
            self.assertEqual(tasks, [":app:minifyReleaseWithR8" if r8 else ":app:compileReleaseJavaWithJavac"])
            state = "cached" if index else "executed"
            lines = [f"[cnb-perf] +1ms :app:{task} 2ms {state}"
                     for task in ("compileReleaseKotlin", "compileReleaseJavaWithJavac")]
            if r8:
                lines.append(f"[cnb-perf] +6ms :app:minifyReleaseWithR8 8ms {outcomes[index]}")
            return CompletedProcess(cmd, 0, "\n".join(["private output", *lines]))

        output = io.StringIO()
        with patch.object(probe, "checkout", checkout), patch.object(probe.subprocess, "run", gradle), \
                redirect_stdout(output):
            probe.check(r8=r8)
        self.assertNotIn("private output", output.getvalue())
        return output.getvalue()

    def test_existing_default_stops_after_compilation_in_two_workspaces(self):
        self.assertNotIn("minify", self.run_probe(r8=False))
        self.assertEqual([code for _, code in self.projects], [31001, 31002])

    def test_r8_reexecutes_on_the_changed_code_and_restores_the_original(self):
        output = self.run_probe(r8=True, outcomes=("executed", "executed", "cached"))
        self.assertEqual(output.count(":app:minifyReleaseWithR8"), 3)
        self.assertEqual([code for _, code in self.projects], [31001, 31002, 31001])
        self.assertEqual(len({dest for dest, _ in self.projects}), 3)

    def test_reusing_r8_across_codes_or_missing_a_same_code_hit_fails(self):
        for outcomes in (("executed", "cached", "cached"), ("executed", "executed", "executed")):
            with self.subTest(outcomes=outcomes), self.assertRaisesRegex(AssertionError, "minifyReleaseWithR8"):
                self.run_probe(r8=True, outcomes=outcomes)

    def test_failure_does_not_dump_gradle_output(self):
        failure = CompletedProcess([], 1, "private output")
        with patch.object(probe.subprocess, "run", return_value=failure), self.assertRaises(RuntimeError) as exc:
            probe.compile_app(Path("temporary"))
        self.assertNotIn("private output", str(exc.exception))
