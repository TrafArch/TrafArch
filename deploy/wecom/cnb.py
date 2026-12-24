"""Convert CNB webhook plugin context into the existing WeCom card layout."""

import re

import survey

REPO = "TrafArch/TrafArch"
REPO_URL = "https://cnb.cool/" + REPO
SHA = re.compile(r"[0-9a-f]{40}")


def build_notification(data):
    if data["CNB_REPO_SLUG"].lower() != REPO.lower():
        raise ValueError("Unexpected CNB repository")
    event = data["CNB_EVENT"]
    if event not in ("push", "branch.delete", "web_trigger_notify"):
        return None, None
    build_id = data["CNB_BUILD_ID"]
    branch = data["CNB_BRANCH"]
    actor = data["CNB_BUILD_USER"]
    if event == "push":
        committer = data.get("CNB_COMMITTER")
        if isinstance(committer, str) and committer.strip():
            actor = committer.strip()
    if any(not isinstance(value, str) or not value.strip() or len(value) > 256
           for value in (build_id, branch, actor)):
        raise ValueError("Missing CNB notification context")
    lines = ["分支：" + survey.bounded_text(branch, 150, escape=True),
             "操作人：" + survey.bounded_text(actor, 120, escape=True)]
    url = REPO_URL
    title, button = "删除分支", "查看仓库"
    if event != "branch.delete":
        sha = data["CNB_COMMIT"]
        if not isinstance(sha, str) or not SHA.fullmatch(sha) or sha == "0" * 40:
            raise ValueError("Invalid CNB commit")
        before = data.get("CNB_BEFORE_SHA", "")
        url += "/-/commit/" + sha
        if event == "push" and isinstance(before, str) and SHA.fullmatch(before) and before != "0" * 40:
            url = REPO_URL + "/-/compare/" + before + ".." + sha
        summary = data.get("CNB_COMMIT_MESSAGE_TITLE") or data.get("CNB_COMMIT_MESSAGE") or "无提交信息"
        if not isinstance(summary, str):
            raise ValueError("Invalid CNB summary")
        lines.append("内容：" + summary.splitlines()[0])
        title, button = "代码推送", "查看改动"
        if event == "web_trigger_notify":
            title += "（测试）"
    description = "\n".join(lines[:2])
    if len(lines) == 3:
        # Keep the same three-line layout within the WeCom UTF-8 limit.
        description += "\n" + survey.bounded_text(lines[2], 511 - len(description.encode()), escape=True)
    return "cnb:" + event + ":" + build_id, {
        "title": "CNB · " + title, "description": description,
        "url": url, "btntxt": button,
    }
