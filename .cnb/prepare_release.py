"""Prepare CNB metadata for the verified Universal APK, outside the signing job."""

import hashlib
import os
from pathlib import Path
import re

from build_apk import source_version


def prepare(commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Expected the full CNB commit SHA")
    directory = Path("build/cnb-apk")
    apk, = directory.glob("*.apk")
    sums, = directory.glob("*.txt")
    # build_apk.py names the file only after checking the APK's actual manifest.
    match = re.fullmatch(r"TrafArch-([0-9A-Za-z.-]+)-([1-9][0-9]*)-universal\.apk", apk.name)
    if not match:
        raise ValueError("Expected one verified TrafArch Universal APK")
    version, code = match.groups()
    if source_version() != (version, int(code) + 1):
        raise ValueError("APK does not match the build just completed")
    with apk.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if (sums.name != f"SHA256SUMS-{code}-universal.txt" or
            sums.read_text("ascii") != f"{digest}  {apk.name}\n"):
        raise ValueError("APK and SHA256SUMS do not agree")

    display = re.sub(r"-beta\.(\d+)$", r"-beta\1", version)
    Path("build/cnb-release.md").write_text(
        f"下载附件 **`{apk.name}`** 即可安装。通用包支持 Android 8.0 及以上，"
        "包含 ARM64、ARMv7 和 x86_64。读取实体交通卡需要 NFC。\n\n"
        "本包由 main 自动构建，使用 TrafArch 开发者原签名。"
        "如遇签名冲突或版本降级提示，请先备份卡包，直接卸载可能丢失档案。\n\n"
        f"- Android 包名 `com.kajolno.TrafArch`，版本 `{version}`，versionCode `{code}`\n"
        f"- SHA256 `{digest}`\n"
        f"- 源码提交 [`{commit}`](https://cnb.cool/TrafArch/TrafArch/-/commit/{commit})"
        f" · [更新记录](https://cnb.cool/TrafArch/TrafArch/-/blob/{commit}/CHANGELOG.md)\n",
        encoding="utf-8",
    )
    print(f"##[set-output tag=v{version}-{code}]")
    print(f"##[set-output title=TrafArch {display}({code})]")
    print(f"##[set-output apk={apk.as_posix()}]")
    print(f"##[set-output sums={sums.as_posix()}]")


if __name__ == "__main__":
    prepare(os.environ["CNB_COMMIT"])
