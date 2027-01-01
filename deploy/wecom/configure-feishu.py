#!/usr/bin/python3
"""Securely configure the Feishu sender on its Debian host."""

import getpass
import json
import os
from pathlib import Path
import re
import tempfile


MOBILE = re.compile(r"\+[1-9][0-9]{7,14}\Z")
DEFAULT_APP_ID = "cli_aba4fc1d1a785bdf"


def main():
    if os.geteuid() != 0:
        raise SystemExit("请使用 sudo 运行此命令")
    dest = Path("/etc/trafarch-wecom/feishu.json")
    existing = {}
    if dest.exists():
        try:
            existing = json.loads(dest.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            raise SystemExit("现有飞书配置无法读取，未做修改")
    default_app_id = existing.get("app_id", DEFAULT_APP_ID)
    app_id = input(f"飞书自建应用 App ID [{default_app_id}]: ").strip() or default_app_id
    secret_prompt = ("飞书 App Secret（留空保留现有值）: " if existing.get("app_secret")
                     else "飞书自建应用 App Secret（输入时隐藏）: ")
    app_secret = getpass.getpass(secret_prompt) or existing.get("app_secret", "")
    print("逐行输入成员手机号，需包含 + 国家/地区码，输入空行结束。")
    recipients = []
    while True:
        mobile = re.sub(r"[\s()-]", "", input("手机号: ").strip())
        if not mobile:
            break
        if not MOBILE.fullmatch(mobile):
            raise SystemExit("手机号格式不正确，请使用 +国家/地区码和号码")
        if mobile in [item["mobile"] for item in recipients]:
            raise SystemExit("手机号不可重复")
        recipients.append({"mobile": mobile})
    if not app_id or not app_secret or not recipients:
        raise SystemExit("请填写 App ID、App Secret 和至少一个手机号")

    fd, temporary = tempfile.mkstemp(prefix=".feishu-", dir=dest.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as file:
            json.dump({"app_id": app_id, "app_secret": app_secret, "recipients": recipients},
                      file, ensure_ascii=False)
            file.write("\n")
        os.replace(temporary, dest)
        os.chmod(dest, 0o600)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print("飞书配置已安全保存，请在安装新服务单元后重启通知服务。")


if __name__ == "__main__":
    main()
