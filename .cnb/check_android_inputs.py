"""Reject a mismatched Flutter test pin before building Android cache images."""

import hashlib
import json
import os
from pathlib import Path
import re
import sys
import uuid


def check_pin(sdk_spec, lock):
    # Only the exact, scalar SDK pin is checked here. Pub still verifies the
    # complete resolution and every hosted checksum with --enforce-lockfile.
    pin = re.search(r"""^  test_api:\s*['"]?([0-9]+\.[0-9]+\.[0-9]+)['"]?\s*$""", sdk_spec, re.M)
    section = re.search(r"^  test_api:\n((?:    [^\n]*\n)+)", lock, re.M)
    if not pin or not section or not re.search(
        rf"""^    version: ['"]?{re.escape(pin[1])}['"]?$""", section[1], re.M
    ):
        raise ValueError("test_api must match flutter_test in the pinned CNB Flutter SDK")


def digest(paths):
    result = hashlib.sha256()
    for path in sorted(paths):
        if path.is_file() and not path.is_symlink():
            result.update(path.as_posix().encode() + b"\0")
            result.update(hashlib.sha256(path.read_bytes()).digest())
    return result.hexdigest()[:12]


def report(cache, current):
    # A random label identifies this particular copy-on-write cache, not a
    # machine or a person. Never publish an IP address or echo untrusted values.
    marker = cache / ".android-inputs.json"
    previous = {}
    try:
        saved = json.loads(marker.read_text("utf8"))
        if isinstance(saved, dict):
            previous = saved
    except (OSError, ValueError):
        pass
    label = previous.get("node")
    if not isinstance(label, str) or not re.fullmatch("[a-f0-9]{12}", label):
        label = uuid.uuid4().hex[:12]
        previous = {}
    changed = ",".join(key for key in current if previous.get(key) != current[key])
    note = f"changed={changed or 'none'}" if previous else "previous=none"
    print(f"[cnb-perf] node={label} {note}", *(f"{k}={v}" for k, v in current.items()))
    cache.mkdir(parents=True, exist_ok=True)
    temporary = marker.with_suffix(".tmp")
    with temporary.open("x", encoding="utf8") as out:
        json.dump(dict(node=label, **current), out)
    temporary.replace(marker)


def main():
    sdk = Path(os.environ["FLUTTER_ROOT"]) / "packages/flutter_test/pubspec.yaml"
    check_pin(sdk.read_text("utf8"), Path("pubspec.lock").read_text("utf8"))
    print("[cnb-perf] Flutter SDK test_api pin matches pubspec.lock")
    if os.environ.get("TRAFARCH_NODE_CACHE"):
        fingerprints = {
            "tools": digest(map(Path, ("android/settings.gradle.kts", "android/build.gradle.kts",
                                      "android/gradle.properties", "android/gradle/wrapper/gradle-wrapper.properties"))),
            "deps": digest(map(Path, ("pubspec.lock", "android/app/build.gradle.kts"))),
            "native": digest(Path("android/app/src").rglob("*")),
        }
        try:
            report(Path(os.environ["TRAFARCH_NODE_CACHE"]), fingerprints)
        except OSError:
            print("[cnb-perf] Node marker unavailable")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError):
        sys.exit("Flutter test_api lock check failed. Resolve pubspec.lock using CNB's pinned Flutter SDK.")
