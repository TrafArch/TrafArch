"""Resolve a GitHub push to the run of the repository's Feishu workflow."""

from datetime import datetime, timedelta, timezone
import json
from urllib.parse import urlencode
from urllib.request import Request, urlopen


def run_number(repo, push):
    stamp = push["pushed_at"]
    start = (datetime.fromtimestamp(stamp, timezone.utc) if isinstance(stamp, (float, int))
             else datetime.fromisoformat(stamp.replace("Z", "+00:00")))
    end = start + timedelta(minutes=5)
    query = urlencode({"event": "push", "branch": push["branch"], "head_sha": push["sha"],
                       "actor": push["actor"], "created": f"{start.isoformat()}..{end.isoformat()}",
                       "per_page": 2})
    endpoint = f"https://api.github.com/repos/{repo}/actions/workflows/feishu-notify.yml/runs"
    request = Request(endpoint + "?" + query, headers={"Accept": "application/vnd.github+json",
                                                       "User-Agent": "TrafArch-WeCom"})
    with urlopen(request, timeout=12) as response:
        result = json.load(response)
    if result["total_count"] == 1:
        run, = result["workflow_runs"]
        if (run["event"] == "push" and run["head_sha"] == push["sha"]
                and run["head_branch"] == push["branch"] and run["actor"]["login"] == push["actor"]):
            return int(run["run_number"])
    return None
