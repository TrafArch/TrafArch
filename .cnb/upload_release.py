"""Publish all verified files to an existing CNB pre-release, then check it."""

from dataclasses import dataclass
from datetime import datetime
import hashlib
from http.client import HTTPException, HTTPSConnection
import json
import os
from pathlib import Path
import re
import sys
from time import monotonic, sleep
from urllib.parse import quote, urljoin, urlsplit

from prepare_release import LATEST, MAX_LATEST_BYTES, app_metadata, release_files


INTERVAL = 1.1
ATTEMPTS = 3


class ReleaseError(Exception):
    """Only fixed, non-sensitive diagnostics may reach the build log."""


class TransientError(ReleaseError):
    pass


@dataclass(frozen=True)
class Asset:
    path: Path
    size: int
    digest: str


class CheckedStream:
    """Hash the bytes as http.client reads them, including on a retried PUT."""

    def __init__(self, file):
        self.file = file
        self.digest = hashlib.sha256()

    def read(self, size=-1):
        block = self.file.read(size)
        self.digest.update(block)
        return block


def verified_build_assets(tag, expected):
    version, code, _, apks, sums = release_files()
    manifest = sums.read_bytes()
    if tag != f"v{version}-{code}" or hashlib.sha256(manifest).hexdigest() != expected:
        raise ReleaseError("Release tag or verified manifest changed")
    # prepare_release checked the ordered lines and hashed each APK before
    # the pre-release was created. The digest pins those exact bytes.
    assets = []
    for path, line in zip(apks.values(), manifest.decode("ascii").splitlines(), strict=True):
        digest, name = line.split("  ", 1)
        if name != path.name or not re.fullmatch("[0-9a-f]{64}", digest):
            raise ReleaseError("Invalid release manifest")
        assets.append(Asset(path, path.stat().st_size, digest))
    assets.append(Asset(sums, len(manifest), expected))
    return assets


def planned_assets(tag, expected_sums, expected_json):
    assets = verified_build_assets(tag, expected_sums)
    if LATEST.is_symlink() or not LATEST.is_file() or LATEST.stat().st_size > MAX_LATEST_BYTES:
        raise ReleaseError("Missing or invalid latest.json")
    raw = LATEST.read_bytes()
    if hashlib.sha256(raw).hexdigest() != expected_json:
        raise ReleaseError("Verified latest.json changed")
    doc = json.loads(raw.decode("utf-8"))
    app = doc["app"]
    if (doc["format_version"] != 1 or not isinstance(app.get("notes"), str)
            or any(app.get(k) != v for k, v in app_metadata(tag, assets).items())):
        raise ReleaseError("latest.json does not match the checked release files")
    assets.append(Asset(LATEST, len(raw), expected_json))
    return assets


class Client:
    """Keep API and object store connections separate. Never follow redirects."""

    def __init__(self):
        self.endpoint = os.environ["CNB_API_ENDPOINT"].rstrip("/")
        self.token = os.environ["CNB_TOKEN"]
        slug = quote(os.environ["CNB_REPO_SLUG"], safe="/")
        self.base = f"{self.endpoint}/{slug}/-/releases"
        self.connections = {}

    def close(self):
        for connection in self.connections.values():
            connection.close()
        self.connections.clear()

    @staticmethod
    def address(url):
        parts = urlsplit(url)
        if (parts.scheme != "https" or not parts.hostname or parts.username is not None
                or parts.fragment or "\\" in parts.netloc):
            raise ReleaseError("Invalid CNB or object storage address")
        return parts

    def request(self, method, url, *, body=None, size=None):
        parts = self.address(url)
        headers = {}
        if method == "PUT":
            headers["Content-Type"] = "application/octet-stream"
            headers["Content-Length"] = str(size)
        else:
            if not url.startswith(self.base + "/"):
                raise ReleaseError("Refusing an unexpected API destination")
            # Match cnbcool/attachments for release lookup, grants and confirmations.
            headers["Accept"] = "application/json" if method == "GET" else "application/vnd.cnb.api+json"
            headers["Authorization"] = ("token " if method == "GET" else "Bearer ") + self.token
            if body is not None:
                headers["Content-Type"] = "application/json"
                body = json.dumps(body).encode()
        key = (method == "PUT", parts.netloc)
        if key not in self.connections:
            self.connections[key] = HTTPSConnection(parts.netloc, timeout=45, blocksize=1024 * 1024)
        conn = self.connections[key]
        target = parts.path + ("?" + parts.query if parts.query else "")
        try:
            conn.request(method, target, body=body, headers=headers)
            response = conn.getresponse()
            raw = response.read()
        except (OSError, HTTPException):
            self.connections.pop(key).close()
            raise TransientError("Network error during " + method) from None
        # CNB defines 404 only on this lookup as "no Latest release yet".
        if method == "GET" and url == self.base + "/latest" and response.status == 404:
            return None
        if not 200 <= response.status < 300:
            retry = response.status in (408, 429) or response.status >= 500
            error = TransientError if retry else ReleaseError
            raise error(f"CNB {method} returned HTTP {response.status}")
        if method == "GET" or url.endswith("/asset-upload-url"):
            value = json.loads(raw)
            if not isinstance(value, dict):
                raise ReleaseError("Malformed CNB response")
            return value

    def ticket(self, release, asset):
        result = self.request("POST", release + "/asset-upload-url", body={
            "asset_name": asset.path.name, "size": asset.size, "ttl": 0, "overwrite": False,
        })
        put = result["upload_url"]
        self.address(put)
        confirm = urljoin(self.endpoint + "/", result["verify_url"])
        # CNB may return a lower-case slug. Use only our configured API
        # origin and release ID for authenticated confirmation requests.
        prefix = release + "/asset-upload-confirmation/"
        if not confirm.lower().startswith(prefix.lower()):
            raise ReleaseError("Unexpected upload confirmation target")
        return put, prefix + confirm[len(prefix):]


def get_release(client, url):
    for attempt in range(ATTEMPTS):
        try:
            return client.request("GET", url)
        except TransientError:
            if attempt == ATTEMPTS - 1:
                raise
            sleep(0.25 * (attempt + 1))


def read_release(client, url, tag, release_id=None):
    state = get_release(client, url)
    identity = state.get("id")
    # An empty asset slice can be encoded as JSON null before the first
    # upload. The final check still requires all six complete entries.
    if "assets" in state and state["assets"] is None:
        state["assets"] = []
    if (not isinstance(identity, str) or not identity.isdecimal()
            or (release_id is not None and identity != release_id)
            or state.get("tag_name") != tag or state.get("prerelease") is not True
            or state.get("is_latest") or not isinstance(state.get("assets"), list)):
        raise ReleaseError("Expected the same non-latest pre-release")
    return state


def verify_remote(rows, expected):
    if len(rows) != len(expected):
        raise ReleaseError("Incorrect remote attachment count")
    previous = None
    for row, asset in zip(rows, expected, strict=True):
        if row.get("name") != asset.path.name or row.get("size") != asset.size:
            raise ReleaseError("Remote attachment name, order or size mismatch")
        algo = (row.get("hash_algo") or "").lower().replace("-", "")
        digest = (row.get("hash_value") or "").lower()
        if (algo == "sha256" or (not algo and digest)) and digest != asset.digest:
            raise ReleaseError("Remote SHA256 mismatch")
        created = datetime.fromisoformat(row["created_at"])
        if created.tzinfo is None:
            raise ReleaseError("Remote creation time lacks a timezone")
        second = int(created.timestamp())
        if previous is not None and second >= previous:
            raise ReleaseError("Remote attachment creation times conflict")
        previous = second


def wait_until(deadline):
    remaining = max(0, deadline - monotonic())
    if remaining:
        sleep(remaining)
    return remaining


def publish(client, tag, assets):
    started = monotonic()
    state = read_release(client, client.base + "/tags/" + tag, tag)
    identity = state["id"]
    release = f"{client.base}/{identity}"
    if state["assets"]:
        raise ReleaseError("New pre-release already contains attachments")

    # CNB displays attachments newest first, with second-resolution timestamps.
    # Space both URL grants and confirmations. Transfers count toward the gaps.
    next_ticket = next_confirm = waited = 0.0
    for index, asset in enumerate(reversed(assets), 1):
        begin = monotonic()
        for attempt in range(ATTEMPTS):
            confirming = False
            try:
                waited += wait_until(next_ticket)
                put, confirm = client.ticket(release, asset)
                next_ticket = monotonic() + INTERVAL
                with asset.path.open("rb") as file:
                    stream = CheckedStream(file)
                    client.request("PUT", put, body=stream, size=asset.size)
                    if stream.digest.hexdigest() != asset.digest:
                        raise ReleaseError("File changed after verification")
                waited += wait_until(next_confirm)
                confirming = True
                client.request("POST", confirm, body={})
                break
            except TransientError:
                # A lost confirmation response can mean success. Reconcile
                # before requesting another single-use URL. Never overwrite.
                if confirming:
                    rows = read_release(client, release, tag, identity)["assets"]
                    if len(rows) == index:
                        verify_remote(rows, assets[-index:])
                        break
                    verify_remote(rows, assets[-index + 1:] if index > 1 else [])
                if attempt == ATTEMPTS - 1:
                    raise
                sleep(0.5 * (attempt + 1))
        next_confirm = monotonic() + INTERVAL
        print(f"[cnb-perf] Release upload {index}/{len(assets)} elapsed={monotonic() - begin:.3f}s attempts={attempt + 1}")

    # Only a complete, ordered remote release can reach the Latest guard.
    for attempt in range(ATTEMPTS):
        rows = read_release(client, release, tag, identity)["assets"]
        if len(rows) >= len(assets):
            break
        if attempt < ATTEMPTS - 1:
            sleep(0.3 * (attempt + 1))
    verify_remote(rows, assets)
    print(f"[cnb-perf] Release verified {len(assets)} attachments elapsed={monotonic() - started:.3f}s wait={waited:.3f}s")


def main():
    try:
        tag = os.environ["RELEASE_TAG"]
        assets = planned_assets(tag, os.environ["RELEASE_SUMS_SHA256"], os.environ["RELEASE_JSON_SHA256"])
        client = Client()
        try:
            publish(client, tag, assets)
        finally:
            client.close()
    except ReleaseError as error:
        print(f"Release stopped: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, AttributeError, HTTPException):
        # Do not emit exception text, response bodies or pre-signed URLs.
        print("Release stopped: invalid release inputs or CNB response", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
