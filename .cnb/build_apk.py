"""Build release APKs in the provisioned CNB workspace and verify before publishing."""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import zipfile
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path


ABIS = ("armeabi-v7a", "arm64-v8a", "x86_64")
# Advertise this floor only after checking all four release manifests.
RELEASE_MIN_SDK = 26
VARIANTS = {
    "universal": ("universal",),
    "split": ABIS,
    # Release links and SHA256SUMS follow this order. CNB uploads in reverse.
    "all": ("arm64-v8a", "armeabi-v7a", "x86_64", "universal"),
}
# Public fingerprint from docs/UPGRADE_HANDOFF_20261021.md.
CERTIFICATE = "3b86c43104ea366997126a8d1600a34b3ccaf83c212a30159eb0853e2e1312b5"


def sha256(path):
    with path.open("rb") as contents:
        return hashlib.file_digest(contents, "sha256").hexdigest()


def source_version():
    pubspec = Path("pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:[ \t]*([0-9A-Za-z.-]+)\+(\d+)[ \t]*$", pubspec, re.MULTILINE)
    if not match:
        raise ValueError("Expected a version name and build number in pubspec.yaml")
    return match[1], int(match[2])


def check_identity(badging, manifest, signatures, version, code):
    expected = f"package: name='com.kajolno.TrafArch' versionCode='{code}' versionName='{version}'"
    if not any(line == expected or line.startswith(expected + " ") for line in badging.splitlines()):
        raise ValueError(f"Expected com.kajolno.TrafArch {version}+{code} in the APK manifest")
    if "application-label:'TrafArch'" not in badging.splitlines() or "launchable-activity:" not in badging:
        raise ValueError("APK must be labelled TrafArch and have a launcher activity")
    for attribute in ("debuggable", "testOnly", "isSplitRequired"):
        value = re.search(rf"A: android:{attribute}(?:\([^)]*\))?=([^\r\n]+)", manifest)
        if value and value[1].strip() not in ("(type 0x12)0x0", '"false"'):
            raise ValueError(f"APK has an incompatible manifest attribute: {attribute}")
    if re.search(r"A: split(?:\([^)]*\))?=", manifest):
        raise ValueError("APK declares itself a dependent split")
    digests = re.findall(r"^(?:V[\d.]+ )?Signer(?: #\d+)?:? certificate SHA-256 digest: ([\da-f]+)$",
                         signatures, re.I | re.M)
    if "Number of signers: 1" not in signatures.splitlines() or {s.lower() for s in digests} != {CERTIFICATE}:
        raise ValueError("APK must have exactly the original developer certificate")


def check_native_libraries(apk, expected_abis):
    with zipfile.ZipFile(apk) as archive:
        libraries = {name for name in archive.namelist() if re.fullmatch(r"lib/[^/]+/[^/]+\.so", name)}
        actual_abis = {name.split("/")[1] for name in libraries}
        if actual_abis != expected_abis:
            raise ValueError(f"{apk.name} contains {sorted(actual_abis)}, expected {sorted(expected_abis)}")
        for abi in expected_abis:
            if not {f"lib/{abi}/libapp.so", f"lib/{abi}/libflutter.so"} <= libraries:
                raise ValueError(f"{apk.name} lacks the compiled Flutter application or engine for {abi}")
        if archive.testzip() is not None:
            raise ValueError(f"ZIP checksum failed for {apk.name}")


def verify_apk(apk, build_tools, version, code, abis, min_sdk=None):
    def run(tool, *args):
        if os.name == "nt":
            tool += ".bat" if tool == "apksigner" else ".exe"
        return subprocess.check_output([str(build_tools / tool), *args], text=True, encoding="utf-8")

    badging = run("aapt", "dump", "badging", str(apk))
    if min_sdk is not None and f"sdkVersion:'{min_sdk}'" not in badging.splitlines():
        raise ValueError(f"{apk.name} does not match the advertised minSdk {min_sdk}")
    manifest = run("aapt", "dump", "xmltree", str(apk), "AndroidManifest.xml")
    signatures = run("apksigner", "verify", "--verbose", "--print-certs", str(apk))
    check_identity(badging, manifest, signatures, version, code)
    check_native_libraries(apk, abis)
    run("zipalign", "-c", "-P", "16", "4", str(apk))


def sync_kernel_version(version, code):
    # This ephemeral CNB checkout already holds the reservation. Mirror only
    # Gradle's two substitutions so it sees identical Dart inputs later.
    path = Path("lib/app/app_info.dart")
    if not path.is_file() or path.is_symlink():
        return False
    original = updated = path.read_bytes()
    for field, value in ((b"version", version), (b"buildNumber", str(code))):
        prefix = b"static const String " + field + b" = '"
        updated, matches = re.subn(prefix + b"[^'\r\n]*'", prefix + value.encode("ascii") + b"'", updated)
        if matches != 1:
            return False
    if updated != original:
        path.write_bytes(updated)
    return True


def flutter_targets(path):
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (ValueError, OSError):
        return []
    if not isinstance(data, dict) or not isinstance(data.get("targets"), list):
        return []
    return [t for t in data["targets"] if isinstance(t, dict)]


@contextmanager
def release_launcher(enabled):
    # Flutter supplies the exact Gradle arguments only at launch. Keep its
    # wrapper in the same directory and restore it even if the CLI fails.
    launcher = Path("android/gradlew")
    original = launcher.with_name(".gradlew-cnb-original")
    if not enabled or not launcher.is_file() or launcher.is_symlink():
        yield
        return
    if original.exists() or original.is_symlink():
        raise FileExistsError("Unexpected existing CNB Gradle launcher")
    launcher.rename(original)
    try:
        shutil.copyfile(Path(__file__).with_name("gradle_release.sh"), launcher)
        launcher.chmod(0o755)
        yield
    finally:
        original.replace(launcher)


def reused_time(warm, verified, name, count):
    before = [t for t in warm if t.get("name") == name]
    after = [t for t in verified if t.get("name") == name]
    if len(before) != count or len(after) != count:
        return None
    if not all(t.get("skipped") is True and t.get("succeeded") is True for t in after):
        return None
    if not all(t.get("skipped") is False and t.get("succeeded") is True for t in before):
        return None
    durations = [t.get("elapsedMilliseconds") for t in before]
    if all(type(ms) is int and 0 <= ms <= 7_200_000 for ms in durations):
        return max(durations)  # The three AOT compilers run concurrently.
    return None


def report_flutter_timings(path, early=None):
    # Only the official Flutter invocation can confirm that it reused the kernel.
    summary = {}
    targets = flutter_targets(path)
    if not targets:
        print("[cnb-perf] Flutter target timings unavailable")
    kernel = "kernel_snapshot_program"
    for entry in targets:
        if entry.get("skipped"):
            continue
        name, millis = entry.get("name"), entry.get("elapsedMilliseconds")
        if (isinstance(name, str) and re.fullmatch(r"[\w.:-]{1,120}", name, re.ASCII)
                and type(millis) is int and millis >= 0):
            print(f"[cnb-perf] Flutter target {name} {millis}ms")
            if name in ("build_hooks", kernel) and millis <= 7_200_000:
                summary[name] = f"{millis / 1000:.1f}s"
    if early:
        warm = flutter_targets(early)
        for name, count in ((kernel, 1), ("build_hooks", 1), ("android_aot", len(ABIS))):
            elapsed = reused_time(warm, targets, name, count)
            if elapsed is not None:
                print(f"[cnb-perf] Flutter reused {name} count={count} max={elapsed}ms")
                suffix = "" if name == "build_hooks" else " 已复用"
                summary[name] = f"{elapsed / 1000:.1f}s{suffix}"
    return summary


def build(mode):
    version, code = source_version()
    variants = VARIANTS[mode]
    sdk = os.environ.get("ANDROID_HOME") or os.environ["ANDROID_SDK_ROOT"]
    build_tools = Path(sdk) / "build-tools" / "37.0.0"
    output = Path("build/cnb-apk")
    if output.exists():
        shutil.rmtree(output)
    # Flutter names the output with no ABI filter app-release.apk, even in a split build.
    products = [("app-release.apk", variant, set(ABIS)) if variant == "universal"
                else (f"app-{variant}-release.apk", variant, {variant}) for variant in variants]
    flutter_output = Path("build/app/outputs/flutter-apk")
    for filename, _, _ in products:
        (flutter_output / filename).unlink(missing_ok=True)
    # The SDK is pinned in the image. Avoid checking upstream again at build time.
    command = ["flutter", "--no-version-check", "build", "apk", "--release", "--no-pub",
               "--target", "lib/main.dart", "--target-platform", "android-arm,android-arm64,android-x64"]
    if mode in ("split", "all"):
        command.append("--split-per-abi")
    timings = Path("build/cnb-flutter-timings.json").resolve()
    timings.parent.mkdir(parents=True, exist_ok=True)
    timings.unlink(missing_ok=True)
    command.append(f"--performance-measurement-file={timings}")
    # Only the formal assembleRelease consumes the reserved code for all outputs.
    env = dict(os.environ, FLUTTER_SUPPRESS_ANALYTICS="true",
               ORG_GRADLE_PROJECT_trafarchUniversalWithSplits="true" if mode == "all" else "false")
    early = None
    env.pop("TRAFARCH_NATIVE_PHASE", None)
    parallel = env.pop("TRAFARCH_PARALLEL_RELEASE", None) == "1"
    enabled = env.pop("TRAFARCH_EARLY_KERNEL", None) == "1"
    event = env.get("CNB_EVENT")
    manual = event == "web_trigger_apk" and mode in ("split", "universal")
    release = event == "push" and mode == "all"
    if enabled and (manual or release) and sync_kernel_version(version, code):
        early = timings.with_name("cnb-kernel-timings.json")
        early.unlink(missing_ok=True)
        env["TRAFARCH_EARLY_KERNEL"] = "1"
    started = time.monotonic()
    try:
        with release_launcher(parallel and early is not None):
            subprocess.run(command, check=True, env=env)
    finally:
        print(f"[cnb-perf] Flutter build including Gradle {(time.monotonic() - started):.3f}s")
        summary = report_flutter_timings(timings, early)
    verifying = time.monotonic()
    if source_version() != (version, code + 1):
        raise ValueError("Gradle did not reserve the next build number")
    missing = [name for name, _, _ in products if not (flutter_output / name).is_file()]
    if missing:
        raise FileNotFoundError(f"Missing Flutter output in {flutter_output}: {', '.join(missing)}")

    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".cnb-apk-") as temporary:
        staging = Path(temporary) / "verified"
        staging.mkdir()

        def verify_and_stage(product):
            filename, variant, abis = product
            apk = flutter_output / filename
            verify_apk(apk, build_tools, version, code, abis, RELEASE_MIN_SDK if mode == "all" else None)
            name = f"TrafArch-{version}-{code}-{variant}.apk"
            destination = staging / name
            shutil.copyfile(apk, destination)
            return name, abis, sha256(destination)

        # map preserves the requested display order. Join all workers before
        # announcing any success or letting the temporary directory disappear.
        with ThreadPoolExecutor(max_workers=len(products)) as pool:
            verified = list(pool.map(verify_and_stage, products))
        checksums = []
        for name, abis, digest in verified:
            checksums.append(f"{digest}  {name}\n")
            print(f"{name}  TrafArch  com.kajolno.TrafArch  versionCode={code}  "
                  f"versionName={version}  ABIs={','.join(sorted(abis))}  certificateSHA256={CERTIFICATE}  SHA256={digest}")
        sums = f"SHA256SUMS-{code}.txt" if mode == "all" else f"SHA256SUMS-{code}-{mode}.txt"
        (staging / sums).write_bytes("".join(checksums).encode("ascii"))
        staging.rename(output)
    print(f"[cnb-perf] Verified and staged {len(products)} APKs in {(time.monotonic() - verifying):.3f}s")
    if mode == "all" or manual:
        # No raw target names, paths or diagnostic fields in CNB stage titles.
        aot = f" / AOT 最慢 {summary['android_aot']}" if "android_aot" in summary else ""
        print(f"##[set-output flutter_timing=Hooks {summary.get('build_hooks', 'n/a')} / "
              f"Kernel {summary.get('kernel_snapshot_program', 'n/a')}{aot}]")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=tuple(VARIANTS))
    build(parser.parse_args().mode)
