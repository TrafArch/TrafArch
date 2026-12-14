"""Check all four signed outputs and their shared digest list before creating a CNB release."""

import os
from pathlib import Path
import re

from build_apk import VARIANTS, sha256, source_version


def prepare(commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Expected the full CNB commit SHA")
    directory = Path("build/cnb-apk")
    # Gradle advanced the checkout once. build_apk.py verified this code in every manifest.
    version, next_code = source_version()
    code = next_code - 1
    if code < 1:
        raise ValueError("No valid build number precedes the reserved versionCode")
    prefix = f"TrafArch-{version}-{code}"
    apks = {variant: directory / f"{prefix}-{variant}.apk" for variant in VARIANTS["all"]}
    universal = apks["universal"]
    sums = directory / f"SHA256SUMS-{code}.txt"
    required = {*apks.values(), sums}
    actual = set(directory.iterdir())
    if actual != required:
        missing = sorted(file.name for file in required - actual)
        extra = sorted(file.name for file in actual - required)
        raise ValueError(f"Release files differ for {prefix}: missing={missing}, extra={extra}")
    checksums = sums.read_bytes().decode("ascii")
    lines = checksums.splitlines(keepends=True)
    if len(lines) != len(apks):
        raise ValueError(f"Expected {len(apks)} entries in {sums.name}, found {len(lines)}")
    for apk, line in zip(apks.values(), lines):
        if line != f"{sha256(apk)}  {apk.name}\n":
            raise ValueError(f"{sums.name} has a missing or incorrect SHA256 entry for {apk.name}")

    display = re.sub(r"-beta\.(\d+)$", r"-beta\1", version)
    Path("build/cnb-release.md").write_text(
        f"**只需安装一个 APK。** 不确定设备架构时，请下载通用包 `{universal.name}`。"
        "也可按设备架构选择较小的 `arm64-v8a`、`armeabi-v7a` 或 `x86_64` 独立安装包。"
        "支持 Android 8.0 及以上，读取实体交通卡需要 NFC。\n\n"
        "四个安装包来自同一次 main 自动构建，使用 TrafArch 开发者原签名。"
        "如遇签名冲突或版本降级提示，请先备份卡包，直接卸载可能丢失档案。\n\n"
        f"- Android 包名 `com.kajolno.TrafArch`，版本 `{version}`，versionCode `{code}`\n"
        f"- 共用校验清单 `{sums.name}`，请按下载的文件名核对 SHA256。\n"
        f"- 源码提交 [`{commit}`](https://cnb.cool/TrafArch/TrafArch/-/commit/{commit})"
        f" · [更新记录](https://cnb.cool/TrafArch/TrafArch/-/blob/{commit}/CHANGELOG.md)\n\n"
        f"### SHA256\n\n```text\n{checksums}```\n",
        encoding="utf-8",
    )
    print(f"##[set-output tag=v{version}-{code}]")
    print(f"##[set-output title=TrafArch {display}({code})]")
    print(f"##[set-output prefix={(directory / prefix).as_posix()}]")
    print(f"##[set-output sums={sums.as_posix()}]")


if __name__ == "__main__":
    prepare(os.environ["CNB_COMMIT"])
