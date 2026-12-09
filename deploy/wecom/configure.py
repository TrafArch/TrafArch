#!/usr/bin/python3
"""Configure the WeCom application on its Debian host."""

import getpass
import json
import os
from pathlib import Path
import subprocess
import tempfile


def main():
    if os.geteuid() != 0:
        raise SystemExit("请使用 sudo 运行此命令")
    corp_id = input("企业 ID (CorpID): ").strip()
    agent_id = input("自建应用 AgentId: ").strip()
    secret = getpass.getpass("自建应用 Secret（输入时隐藏）: ").strip()
    recipients = input("接收成员 UserID（多人用 | 隔开）: ").strip()
    if not (corp_id and agent_id.isascii() and agent_id.isdigit()
            and int(agent_id) > 0 and secret and all(recipients.split("|"))):
        raise SystemExit("请填写完整的企业、应用和接收人信息")
    config = {"corpid": corp_id, "agentid": int(agent_id), "secret": secret,
              "touser": recipients}
    dest = Path("/etc/trafarch-wecom/application.json")
    with tempfile.NamedTemporaryFile(mode="w", dir=dest.parent, delete=False) as file:
        json.dump(config, file)
    os.replace(file.name, dest)
    subprocess.run(["systemctl", "restart", "trafarch-wecom.service"], check=True)
    print("应用配置已保存，通知服务已重新启动。")


if __name__ == "__main__":
    main()
