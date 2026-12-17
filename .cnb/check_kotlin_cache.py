"""Offline integration check for the app compilers and optionally R8. No packaging."""

import argparse
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "android"
WRAPPER = ANDROID / ("gradlew.bat" if os.name == "nt" else "gradlew")


def checkout(dest: Path, code: int) -> None:
    # Copy public compiler inputs only. Never copy a developer's Android tree,
    # Google services, signing files, Gradle history or existing class files.
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z", "--", "android/app/src"], cwd=ROOT
    ).decode().split("\0")
    sources = [p for p in tracked if p.endswith((".java", ".kt", ".xml", ".png"))]
    for name in [*sources, "android/app/build.gradle.kts", "android/app/proguard-rules.pro", "android/build.gradle.kts",
                 "android/settings.gradle.kts", "android/gradle.properties",
                 ".flutter-plugins-dependencies"]:
        target = dest / name
        target.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(ROOT / name, target)
    # A pre-existing entry for the second version could mask a regression.
    # Only this probe's temporary projects share the initially empty task cache.
    with (dest / "android/settings.gradle.kts").open("a", encoding="utf-8") as settings:
        settings.write("""
buildCache { local { directory = rootDir.resolve("../../task-cache") } }
gradle.taskGraph.whenReady {
    val forbidden = setOf("packageRelease", "assembleRelease", "bundleRelease",
                          "validateSigningRelease", "compileFlutterBuildRelease")
    check(allTasks.none { it.project.path == ":app" && it.name in forbidden })
}
""")
    sdk = (ANDROID / "local.properties").read_text("utf-8").splitlines()
    (dest / "android/local.properties").write_text(
        "\n".join(line for line in sdk if line.startswith(("sdk.dir=", "flutter.sdk="))) + "\n",
        encoding="utf-8",
    )
    pubspec = (ROOT / "pubspec.yaml").read_text("utf-8")
    updated, count = re.subn(r"(?m)^(version:\s*[^\s+]+\+)\d+", rf"\g<1>{code}", pubspec)
    if count != 1:
        raise AssertionError("Expected a single Android version code")
    (dest / "pubspec.yaml").write_text(updated, encoding="utf-8")


def compile_app(dest: Path, *, r8=False) -> str:
    target = ":app:minifyReleaseWithR8" if r8 else ":app:compileReleaseJavaWithJavac"
    result = subprocess.run(
        [str(WRAPPER), "--offline", "--console=plain", "--build-cache",
         "--no-configuration-cache", "-PunsignedApk=true", "-Pkotlin.incremental=true",
         "-Pkotlin.compiler.execution.strategy=daemon", "-Psplit-per-abi=true",
         "-PtrafarchUniversalWithSplits=true", "-Ptarget-platform=android-arm,android-arm64,android-x64",
         "--init-script", str(ROOT / ".cnb/gradle-build.init.gradle"),
         "-x", ":app:copyFlutterAssetsRelease", "-x", ":app:compileFlutterBuildRelease", target],
        cwd=dest / "android", stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        encoding="utf-8", errors="replace",
    )
    if result.returncode:
        raise RuntimeError(f"Offline {target} failed (exit {result.returncode}). Check local SDK and dependency caches.")
    return result.stdout


def check(*, r8=False) -> None:
    # A second clean checkout of A distinguishes version-related R8 misses
    # from a disabled cache. No build intermediates are shared between runs.
    codes = (31001, 31002, 31001) if r8 else (31001, 31002)
    with tempfile.TemporaryDirectory(prefix="trafarch-kotlin-") as directory:
        for index, code in enumerate(codes):
            project = Path(directory) / f"run-{index}"
            checkout(project, code)
            log = compile_app(project, r8=r8)
            compiled = "cached" if index else "executed"
            tasks = {"compileReleaseKotlin": compiled, "compileReleaseJavaWithJavac": compiled}
            if r8:
                tasks["minifyReleaseWithR8"] = "cached" if index == 2 else "executed"
            print(f"Probe {index + 1} versionCode={code}")
            for task, expected in tasks.items():
                pattern = rf"(?m)^\[cnb-perf\] \+\d+ms :app:{task} \d+ms \w+$"
                rows = re.findall(pattern, log)
                if len(rows) != 1 or not rows[0].endswith(f" {expected}"):
                    raise AssertionError(f"Expected :app:{task} {expected}, got {rows}")
                print(rows[0])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--r8", action="store_true", help="Also check R8 with two version codes and a repeat of the first.")
    check(r8=parser.parse_args().r8)
