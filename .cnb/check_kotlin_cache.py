"""Offline integration check for the app compilers. No signing or APK tasks."""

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
    sources = [p for p in tracked if p.endswith((".java", ".kt", ".xml"))]
    for name in [*sources, "android/app/build.gradle.kts", "android/build.gradle.kts",
                 "android/settings.gradle.kts", "android/gradle.properties",
                 ".flutter-plugins-dependencies"]:
        target = dest / name
        target.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(ROOT / name, target)
    # A pre-existing entry for the second version could mask a regression.
    # Only these two temporary projects share the initially empty task cache.
    with (dest / "android/settings.gradle.kts").open("a", encoding="utf-8") as settings:
        settings.write('\nbuildCache { local { directory = rootDir.resolve("../../task-cache") } }\n')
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


def compile_app(dest: Path) -> str:
    result = subprocess.run(
        [str(WRAPPER), "--offline", "--console=plain", "--build-cache",
         "--no-configuration-cache", "-PunsignedApk=true", "-Pkotlin.incremental=true",
         "-Pkotlin.compiler.execution.strategy=in-process", "-Psplit-per-abi=true",
         "-PtrafarchUniversalWithSplits=true", "-Ptarget-platform=android-arm,android-arm64,android-x64",
         "--init-script", str(ROOT / ".cnb/gradle-build.init.gradle"),
         "-x", ":app:copyFlutterAssetsRelease", ":app:compileReleaseJavaWithJavac"],
        cwd=dest / "android", stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        encoding="utf-8", errors="replace",
    )
    if result.returncode:
        raise RuntimeError(result.stdout[-3000:])
    return result.stdout


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="trafarch-kotlin-") as directory:
        first, second = Path(directory) / "first", Path(directory) / "second"
        checkout(first, 31001)
        checkout(second, 31002)
        for project, expected in ((first, "executed"), (second, "cached")):
            log = compile_app(project)
            for task in ("compileReleaseKotlin", "compileReleaseJavaWithJavac"):
                pattern = rf"(?m)^\[cnb-perf\] \+\d+ms :app:{task} \d+ms \w+$"
                rows = re.findall(pattern, log)
                if len(rows) != 1 or not rows[0].endswith(f" {expected}"):
                    raise AssertionError(f"Expected :app:{task} {expected}, got {rows}")
                print(rows[0])


if __name__ == "__main__":
    main()
