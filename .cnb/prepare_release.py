"""Check all four signed outputs and their shared digest list before creating a CNB release."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import re

from build_apk import RELEASE_MIN_SDK, VARIANTS, sha256, source_version


REPOSITORY = "https://cnb.cool/TrafArch/TrafArch"
LATEST = Path("build/latest.json")
MAX_LATEST_BYTES = 256 * 1024  # UpdateService manifest limit
APK_LABELS = {
    "arm64-v8a": "arm64-v8a · 64 位 ARM",
    "armeabi-v7a": "armeabi-v7a · 32 位 ARM",
    "x86_64": "x86_64 · 64 位 x86",
    "universal": "Universal · 通用包",
}


def app_metadata(tag, assets):
    """Derive all version and download fields from the checked four APKs and sums."""
    version, code = tag[1:].rsplit("-", 1)
    *packages, sums = assets
    return {
        "version": version,
        "build": int(code),
        "min_sdk": RELEASE_MIN_SDK,
        "tag": tag,
        "download_url": f"{REPOSITORY}/-/releases/tag/{tag}",
        "apks": {
            abi: {"file": apk.path.name, "bytes": apk.size, "sha256": apk.digest}
            for abi, apk in zip(VARIANTS["all"], packages, strict=True)
        },
        "checksums": {"file": sums.path.name, "sha256": sums.digest},
    }


def download_list(tag, apks, sums):
    base = f"{REPOSITORY}/-/releases/download/{tag}"
    links = [
        f"- [{APK_LABELS[variant]}]({base}/{apk.name}) · {apk.stat().st_size / 1024**2:.1f} MiB"
        for variant, apk in apks.items()
    ]
    links.append(f"- [SHA256 校验清单]({base}/{sums.name}) · 四个安装包共用")
    return "\n".join(links)


def release_files():
    directory = Path("build/cnb-apk")
    # Gradle advanced the checkout once. build_apk.py verified this code in every manifest.
    version, next_code = source_version()
    code = next_code - 1
    if code < 1:
        raise ValueError("No valid build number precedes the reserved versionCode")
    prefix = f"TrafArch-{version}-{code}"
    apks = {variant: directory / f"{prefix}-{variant}.apk" for variant in VARIANTS["all"]}
    sums = directory / f"SHA256SUMS-{code}.txt"
    required = {*apks.values(), sums}
    actual = set(directory.iterdir())
    if actual != required or any(f.is_symlink() or not f.is_file() for f in required):
        missing = sorted(file.name for file in required - actual)
        extra = sorted(file.name for file in actual - required)
        raise ValueError(f"Release files differ for {prefix}: missing={missing}, extra={extra}")
    return version, code, prefix, apks, sums


def prepare(commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Expected the full CNB commit SHA")
    version, code, prefix, apks, sums = release_files()
    raw = sums.read_bytes()
    checksums = raw.decode("ascii")
    lines = checksums.splitlines(keepends=True)
    if len(lines) != len(apks):
        raise ValueError(f"Expected {len(apks)} entries in {sums.name}, found {len(lines)}")
    with ThreadPoolExecutor(max_workers=len(apks)) as pool:
        for apk, line, digest in zip(apks.values(), lines, pool.map(sha256, apks.values()), strict=True):
            if line != f"{digest}  {apk.name}\n":
                raise ValueError(f"{sums.name} has a missing or incorrect SHA256 entry for {apk.name}")

    tag = f"v{version}-{code}"
    display = re.sub(r"-beta\.(\d+)$", r"-beta\1", version)
    Path("build/cnb-release.md").write_text(
        "**只需安装一个 APK。** 不确定设备架构时请选择 Universal 通用包。\n\n"
        f"{download_list(tag, apks, sums)}\n\n"
        "支持 Android 8.0 及以上，读取实体交通卡需要 NFC。\n\n"
        "四个安装包来自同一次 main 自动构建，使用 TrafArch 开发者原签名。"
        "如遇签名冲突或版本降级提示，请先备份卡包，直接卸载可能丢失档案。\n\n"
        f"- Android 包名 `com.kajolno.TrafArch`，版本 `{version}`，versionCode `{code}`\n"
        f"- 共用校验清单 `{sums.name}`，请按下载的文件名核对 SHA256。\n"
        f"- 源码提交 [`{commit}`]({REPOSITORY}/-/commit/{commit})"
        f" · [源码许可 MPL-2.0]({REPOSITORY}/-/blob/{commit}/LICENSE)"
        f" · [更新记录]({REPOSITORY}/-/blob/{commit}/CHANGELOG.md)\n\n"
        f"### SHA256\n\n```text\n{checksums}```\n",
        encoding="utf-8",
    )
    print(f"##[set-output tag={tag}]")
    print(f"##[set-output title=TrafArch {display}({code})]")
    print(f"##[set-output prefix={(sums.parent / prefix).as_posix()}]")
    print(f"##[set-output sums={sums.as_posix()}]")
    print(f"##[set-output sums_sha256={hashlib.sha256(raw).hexdigest()}]")


if __name__ == "__main__":
    prepare(os.environ["CNB_COMMIT"])
