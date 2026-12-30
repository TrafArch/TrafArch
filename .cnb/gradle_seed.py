"""Transfer only completed, public Gradle entries between the three CNB images."""

import argparse
import filecmp
from pathlib import Path
import re
import shutil


VERSION = "9.7.1"
DSL = ("kotlin-dsl/scripts", "kotlin-dsl/accessors", "groovy-dsl")
INDEXES = ("kotlinDslCompileAvoidanceClasspathHashCache.bin", "resourceHashesCache.bin")
KEY = re.compile("[0-9a-f]{32}")
# A cache file name alone doesn't say which task produced it. Only export
# entries Gradle confirms it stored for these public libraries, never :app.
STORED = re.compile(
    r"Stored cache entry for task ':(?:gradle:compileKotlin|"
    r"(?:dynamic_color|jni|jni_flutter|mobile_scanner|url_launcher_android):"
    r"(?:compileReleaseKotlin|compileReleaseJavaWithJavac|extractReleaseAnnotations|"
    r"lintVitalAnalyzeRelease|compileReleaseLibraryResources|generateReleaseRFile|"
    r"parseReleaseLocalResources|generateReleaseLintModel))' with cache key ([0-9a-f]{32})"
)


def public_keys(lines):
    return {match[1] for line in lines if (match := STORED.fullmatch(line.strip()))}


def regular(path):
    return not path.is_symlink() and path.is_file() and not path.name.endswith((".lock", ".lck", "gc.properties"))


def transfer(source, target, *, keys=None, base=None):
    """Transfer immutable entries between idle caches. Existing entries win."""
    def needed(relative):
        return not any((root / relative).exists() or (root / relative).is_symlink()
                       for root in (target, base) if root is not None)

    scripts = tasks = 0
    for kind in DSL:
        directory = source / "caches" / VERSION / kind
        if not directory.is_dir() or directory.is_symlink():
            continue
        for entry in directory.iterdir():
            relative = entry.relative_to(source)
            # Gradle 9.7.1 uses <hash>-PS for Kotlin plugin spec accessors.
            key = entry.name.removesuffix("-PS") if kind == "kotlin-dsl/accessors" else entry.name
            if (not KEY.fullmatch(key) or not needed(relative) or entry.is_symlink()
                    or not regular(entry / "metadata.bin")):
                continue
            if any(p.is_symlink() or (not p.is_dir() and not regular(p)) for p in entry.rglob("*")):
                continue
            shutil.copytree(entry, target / relative)
            scripts += 1

    cache = source / "caches/build-cache-1"
    if cache.is_dir() and not cache.is_symlink():
        for entry in cache.iterdir():
            relative = entry.relative_to(source)
            if (KEY.fullmatch(entry.name) and (keys is None or entry.name in keys)
                    and needed(relative) and regular(entry)):
                (target / relative).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(entry, target / relative)
                tasks += 1
    print(f"[cnb-perf] Gradle seed dsl={scripts} tasks={tasks}")


def restore(seed, home):
    transfer(seed, home)
    indexes = 0
    for name in INDEXES:
        entry = seed / "classpath" / VERSION / name
        out = home / "caches" / VERSION / "fileHashes" / name
        if regular(entry) and entry.stat().st_size and not (out.exists() or out.is_symlink()):
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(entry, out)
            indexes += 1
    print(f"[cnb-perf] Gradle classpath indexes={indexes}")


def collect(home, target, log, base=None):
    """The upper image stores only the additional Maven files and updated metadata."""
    with log.open(encoding="utf8", errors="replace") as lines:
        keys = public_keys(lines)
    transfer(home, target, keys=keys, base=base)
    for name in INDEXES:
        entry = home / "caches" / VERSION / "fileHashes" / name
        if regular(entry) and entry.stat().st_size:
            out = target / "classpath" / VERSION / name
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(entry, out)
    modules = home / "caches/modules-2"
    for entry in modules.rglob("*"):
        if not regular(entry):
            continue
        relative = entry.relative_to(home)
        if base and (base / relative).is_file() and filecmp.cmp(entry, base / relative, shallow=False):
            continue
        out = target / relative
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(entry, out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    for operation in ("collect", "restore"):
        sub = commands.add_parser(operation)
        sub.add_argument("source", type=Path)
        sub.add_argument("target", type=Path)
        if operation == "collect":
            sub.add_argument("log", type=Path)
            sub.add_argument("base", type=Path, nargs="?")
    args = parser.parse_args()
    if args.operation == "collect":
        collect(args.source, args.target, args.log, args.base)
    else:
        restore(args.source, args.target)
