"""Generate the app update manifest before CNB creates a pre-release."""

import hashlib
from http.client import HTTPException
import json
import os
import re
import subprocess
import sys

from prepare_release import LATEST, MAX_LATEST_BYTES, REPOSITORY, app_metadata
from upload_release import Client, ReleaseError, get_release, verified_build_assets


REMOTE = REPOSITORY + ".git"
# --no-merges handles real merges, including custom titles. Also drop generated
# merge subjects retained by rebases or cherry-picks, not ordinary "(#123)" suffixes.
MERGE_SUBJECT = re.compile(
    r"^merged?\s+(?:(?:pull request|merge request|pr|mr)\s+[#!]?\d+\b|"
    r"(?:remote-tracking )?(?:branch|tag)\s+|"
    r"(?:latest\s+)?\S+\s+(?:into\s+\S+|for\s+PR\s+#?\d+\b))",
    re.IGNORECASE,
)


def previous_tag():
    client = Client()
    try:
        state = get_release(client, client.base + "/latest")
    finally:
        client.close()
    if state is None:
        return None
    tag = state.get("tag_name")
    if (state.get("is_latest") is not True or state.get("prerelease") is not False
            or state.get("draft") or not isinstance(tag, str)
            or not re.fullmatch(r"v[0-9A-Za-z.-]+-[0-9]+", tag)):
        raise ReleaseError("Invalid previous Latest release")
    return tag


def git(*args):
    return subprocess.check_output(
        ["git", *args], encoding="utf-8", stderr=subprocess.PIPE, timeout=180,
        env=dict(os.environ, GIT_TERMINAL_PROMPT="0"),
    ).rstrip("\n")


def release_notes(previous, commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ReleaseError("Invalid build commit")
    if git("rev-parse", "--is-shallow-repository") == "true":
        # A shallow merge can hide changes from just one parent. Fetch history
        # without requesting historical APKs, databases and other blobs.
        git("fetch", "--no-tags", "--unshallow", "--filter=tree:0", REMOTE, "refs/heads/main")
    revisions = commit
    if previous:
        ref = "refs/tags/" + previous
        # CNB publishes annotated tags. Use the peeled commit when present,
        # even if the runner did not clone release tags.
        rows = git("ls-remote", "--tags", "--exit-code", REMOTE, ref, ref + "^{}")
        refs = {name: oid for oid, name in (line.split("\t") for line in rows.splitlines())}
        base = refs.get(ref + "^{}", refs.get(ref, ""))
        if not re.fullmatch(r"[0-9a-f]{40}", base):
            raise ReleaseError("Cannot resolve the previous release commit")
        revisions = f"{base}..{commit}"
    log = git("log", "--reverse", "--topo-order", "--no-merges", "--no-show-signature",
              "--encoding=UTF-8", "--abbrev=7", "--format=%h %s", revisions, "--")
    return "\n".join(line for line in log.split("\n") if not MERGE_SUBJECT.match(line.partition(" ")[2]))


def main():
    try:
        LATEST.unlink(missing_ok=True)
        tag = os.environ["RELEASE_TAG"]
        assets = verified_build_assets(tag, os.environ["RELEASE_SUMS_SHA256"])
        app = app_metadata(tag, assets)
        app["previous_tag"] = previous_tag()
        app["notes"] = release_notes(app["previous_tag"], os.environ["CNB_COMMIT"])
        raw = (json.dumps({"format_version": 1, "app": app}, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        if len(raw) > MAX_LATEST_BYTES:
            raise ReleaseError("latest.json exceeds the 256 KiB client limit")
        with LATEST.open("xb") as file:
            file.write(raw)
        print(f"##[set-output latest_sha256={hashlib.sha256(raw).hexdigest()}]")
    except ReleaseError as error:
        print(f"Update manifest stopped: {error}", file=sys.stderr)
        return 1
    except subprocess.SubprocessError:
        print("Update manifest stopped: cannot read Git release history", file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, AttributeError, HTTPException):
        print("Update manifest stopped: invalid release inputs or CNB response", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
