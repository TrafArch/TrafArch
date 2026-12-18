"""Exercise the actual release entry point with in-memory CNB and storage endpoints."""

from contextlib import chdir, redirect_stderr, redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import upload_release


TAG = "v2.0.0-beta.5-31001"
SLUG = "TrafArch/TrafArch"
API = "https://api.cnb.cool"
BASE = f"/{SLUG}/-/releases"
RELEASE = BASE + "/123"
ORDER = ["arm64-v8a", "armeabi-v7a", "x86_64", "universal"]
APKS = [f"TrafArch-{TAG[1:]}-{abi}.apk" for abi in ORDER]
SUMS = "SHA256SUMS-31001.txt"
NAMES = [*APKS, SUMS, "latest.json"]


def digest(data):
    return hashlib.sha256(data).hexdigest()


class Clock:
    now = 0.0

    def sleep(self, seconds):
        self.now += seconds

    def monotonic(self):
        return self.now


class Response:
    def __init__(self, status=200, data=None):
        self.status = status
        self.body = b"" if data is None else json.dumps(data).encode()

    def read(self, limit=None):
        return self.body[:limit]


class Storage:
    """Fake HTTP transport. Never opens a network connection."""

    def __init__(self, case, clock):
        self.test = case
        self.clock = clock
        self.connections = []
        self.closed = []
        self.assets = []
        self.events = []
        self.gets = []
        self.puts = {}
        self.confirmed = []
        self.before = lambda state: None
        self.after = lambda state: None
        self.change_ticket = lambda state: None
        self.fail_put = 0
        self.fail_confirm = False
        self.stale = 0
        self.elapsed = [0.01, 0.28, 2.10, 1.15, 1.03, 1.15]

    def connect(self, host, *args, **kwargs):
        self.connections.append(host)
        owner = self

        class Connection:
            def request(self, method, path, body=None, headers=None):
                self.result = owner.handle(host, method, path, body, headers or {})

            def getresponse(self):
                return self.result

            def close(self):
                owner.closed.append(host)

        return Connection()

    def handle(self, host, method, path, data, headers):
        case = self.test
        if host == "storage.test":
            case.assertEqual(method, "PUT")
            case.assertNotIn("Authorization", headers)
            case.assertEqual(headers["Content-Type"], "application/octet-stream")
            case.assertTrue(hasattr(data, "read"))
            body = data.read()
            case.assertEqual(int(headers["Content-Length"]), len(body))
            self.clock.sleep(self.elapsed[len(self.assets)])
            if self.fail_put:
                self.fail_put -= 1
                return Response(503, {"error": "sensitive-error"})
            self.puts[self.name] = body
            return Response()

        case.assertEqual(host, "api.cnb.cool")
        scheme = "token" if method == "GET" else "Bearer"
        case.assertEqual(headers["Authorization"], scheme + " secret-token")
        if method == "GET":
            case.assertIn(path, (f"{BASE}/tags/{TAG}", RELEASE))
            self.gets.append(path)
            state = dict(id="123", tag_name=TAG, prerelease=True, is_latest=False,
                         assets=[dict(asset) for asset in self.assets])
            if len(self.assets) == len(NAMES):
                if self.stale:
                    self.stale -= 1
                    state["assets"].pop(0)
                else:
                    self.after(state)
            elif not self.assets:
                self.before(state)
            return Response(data=state)

        case.assertEqual(method, "POST")
        if path == RELEASE + "/asset-upload-url":
            body = json.loads(data)
            self.name = body["asset_name"]
            case.assertFalse(body.get("overwrite", False))
            case.assertEqual(body["ttl"], 0)
            case.assertEqual(body["size"], len(case.files[self.name]))
            self.events.append(("ticket", self.clock.now))
            self.clock.sleep(0.03)
            self.verify = RELEASE + f"/asset-upload-confirmation/private-token/{len(self.events)}"
            state = dict(upload_url="https://storage.test/apk?signature=secret-url",
                         verify_url=API + self.verify, expires_in_sec=10)
            self.change_ticket(state)
            return Response(201, state)

        case.assertEqual(path, self.verify)
        self.events.append(("confirm", self.clock.now))
        self.confirmed.append(self.name)
        self.clock.sleep(0.27)
        blob = self.puts[self.name]
        self.assets.insert(0, dict(name=self.name, size=len(blob), hash_algo="sha256", hash_value=digest(blob),
                                   created_at=f"2026-12-17T00:00:{int(self.clock.now):02d}Z"))
        if self.fail_confirm:
            self.fail_confirm = False
            raise ConnectionResetError("sensitive-error")
        return Response()


class UploadTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.enterContext(chdir(temp.name))
        Path("pubspec.yaml").write_text("version: 2.0.0-beta.5+31002\n")
        self.output = Path("build/cnb-apk")
        self.output.mkdir(parents=True)
        self.files = {name: f"test {name}".encode() for name in APKS}
        self.files[SUMS] = "".join(f"{digest(data)}  {name}\n" for name, data in self.files.items()).encode()
        for name, blob in self.files.items():
            (self.output / name).write_bytes(blob)
        self.latest = Path("build/latest.json")
        self.files["latest.json"] = json.dumps({"format_version": 1, "app": {
            "version": "2.0.0-beta.5", "build": 31001, "min_sdk": 26, "tag": TAG,
            "download_url": f"https://cnb.cool{BASE}/tag/{TAG}", "notes": "", "previous_tag": None,
            "apks": {abi: {"file": name, "bytes": len(self.files[name]), "sha256": digest(self.files[name])}
                     for abi, name in zip(ORDER, APKS, strict=True)},
            "checksums": {"file": SUMS, "sha256": digest(self.files[SUMS])},
        }}).encode()
        self.latest.write_bytes(self.files["latest.json"])
        self.enterContext(patch.dict(os.environ, dict(
            CNB_API_ENDPOINT=API, CNB_REPO_SLUG=SLUG, CNB_TOKEN="secret-token",
            RELEASE_TAG=TAG, RELEASE_SUMS_SHA256=digest(self.files[SUMS]),
            RELEASE_JSON_SHA256=digest(self.files["latest.json"]),
        )))
        self.clock = Clock()
        self.server = Storage(self, self.clock)
        self.enterContext(patch("upload_release.monotonic", self.clock.monotonic))
        self.enterContext(patch("upload_release.sleep", self.clock.sleep))
        self.enterContext(patch("upload_release.HTTPSConnection", self.server.connect))

    def run_upload(self, success=True):
        stream = io.StringIO()
        with redirect_stderr(stream), redirect_stdout(stream):
            result = upload_release.main()
        log = stream.getvalue()
        for secret in ("secret-token", "private-token", "secret-url", "sensitive-error", "https://"):
            self.assertNotIn(secret, log)
        self.assertEqual(result, 0 if success else 1, log)
        self.assertCountEqual(self.server.connections, self.server.closed)
        return log

    def test_json_is_uploaded_first_and_displayed_last_after_the_manual_checksums(self):
        log = self.run_upload()
        self.assertEqual(self.server.puts, self.files)
        self.assertEqual(self.server.confirmed, NAMES[::-1])
        self.assertEqual(self.server.gets, [f"{BASE}/tags/{TAG}", RELEASE])
        self.assertCountEqual(self.server.connections, ["api.cnb.cool", "storage.test"])
        self.assertEqual([row["name"] for row in self.server.assets], NAMES)
        self.assertLess(self.clock.now, 9.6)
        self.assertIn("[cnb-perf]", log)
        self.assertIn("verified 6 attachments", log)
        self.assertIn("6/6", log)

    def test_fast_transfers_cannot_collide_at_ticket_or_confirmation(self):
        self.server.elapsed = [0.01] * len(NAMES)
        self.run_upload()
        for event in ("ticket", "confirm"):
            times = [t for action, t in self.server.events if action == event]
            self.assertEqual(len(times), len(NAMES))
            self.assertTrue(all(b - a >= 1.099 for a, b in zip(times, times[1:])))

    def test_transient_put_reissues_ticket_and_lost_confirmation_is_reconciled(self):
        self.server.fail_put = 1
        self.server.fail_confirm = True
        self.server.stale = 1
        self.run_upload()
        self.assertEqual(self.server.confirmed, NAMES[::-1])
        self.assertEqual(sum(op == "ticket" for op, _ in self.server.events), len(NAMES) + 1)

    def test_failed_transfer_stops_without_confirmation(self):
        self.server.fail_put = 10
        self.run_upload(False)
        self.assertFalse(self.server.confirmed)
        self.assertEqual(len(self.server.events), 3)

    def test_formal_or_wrong_release_is_never_modified(self):
        for changes in (dict(prerelease=False), dict(is_latest=True), dict(tag_name="v0"),
                        dict(assets=[{"name": "unrelated"}])):
            with self.subTest(changes=changes):
                self.server.before = lambda state: state.update(changes)
                self.run_upload(False)
                self.assertFalse(self.server.events)

    def test_initial_empty_list_and_delayed_metadata_are_safe(self):
        self.server.before = lambda state: state.update(assets=None)
        self.server.stale = 2
        self.run_upload()
        self.assertEqual(self.server.confirmed, NAMES[::-1])

    def test_final_release_identity_cannot_change_during_upload(self):
        for changes in (dict(id="999"), dict(prerelease=False), dict(tag_name="v-other"), dict(is_latest=True)):
            with self.subTest(changes=changes):
                self.clock.now = 0
                self.server.assets.clear()
                self.server.after = lambda state: state.update(changes)
                self.run_upload(False)

    def test_rejects_insecure_destinations_and_misdirected_confirmations(self):
        for key, bad in (("verify_url", "https://evil.test/private-token"),
                         ("verify_url", API + "/anywhere"), ("upload_url", "http://storage.test/token")):
            with self.subTest(key=key):
                self.server.change_ticket = lambda state: state.update({key: bad})
                self.run_upload(False)
                self.assertFalse(self.server.confirmed)
                self.assertFalse(self.server.puts)

    def test_remote_discrepancies_block_final_release(self):
        def edit(change):
            def alter(state):
                change(state["assets"])
            return alter

        for change in (lambda a: a.pop(), lambda a: a.append(dict(a[0])),
                       lambda a: a[0].update(name=a[1]["name"]), lambda a: a[0].update(size=1),
                       lambda a: a.reverse(),
                       lambda a: a[-2].update(hash_value="0" * 64),
                       lambda a: a[-1].update(hash_value="0" * 64),
                       lambda a: a[0].update(hash_value="bad"),
                       lambda a: a[0].update(created_at=a[1]["created_at"]),
                       lambda a: a[0].update(created_at="2026-12-16T00:00:00Z")):
            with self.subTest(change=change):
                self.server.assets.clear()
                self.clock.now = 0
                self.server.after = edit(change)
                self.run_upload(False)

    def test_missing_hash_supported_but_missing_timestamps_are_not(self):
        self.server.after = lambda state: [x.update(hash_algo="", hash_value="") for x in state["assets"]]
        self.run_upload()
        self.server.assets.clear()
        self.server.after = lambda state: state["assets"][0].pop("created_at")
        self.run_upload(False)

    def test_manifest_swap_is_caught_before_network_access(self):
        (self.output / SUMS).write_bytes(b"changed")
        self.run_upload(False)
        self.assertFalse(self.server.gets)

    def test_missing_and_changed_latest_block_every_upload(self):
        self.latest.unlink()
        self.run_upload(False)
        self.latest.write_bytes(self.files["latest.json"].replace(b"31001", b"31000"))
        self.run_upload(False)
        self.assertFalse(self.server.connections)

    def test_latest_changed_during_upload_cannot_be_confirmed(self):
        self.server.before = lambda state: self.latest.write_bytes(b"x" * len(self.files["latest.json"]))
        self.run_upload(False)
        self.assertFalse(self.server.confirmed)

    def test_json_must_match_checked_assets_even_if_its_own_digest_is_valid(self):
        for wrong in ({"sha256": "e" * 64}, {"bytes": 50000}, {"file": "other.apk"}):
            with self.subTest(wrong=wrong):
                doc = json.loads(self.files["latest.json"])
                doc["app"]["apks"]["arm64-v8a"].update(wrong)
                raw = json.dumps(doc).encode()
                self.latest.write_bytes(raw)
                with patch.dict(os.environ, RELEASE_JSON_SHA256=digest(raw)):
                    self.run_upload(False)
                self.assertFalse(self.server.connections)

    def test_changed_file_is_not_confirmed_even_if_server_omits_hash(self):
        self.server.after = lambda state: [x.update(hash_algo="", hash_value="") for x in state["assets"]]
        (self.output / APKS[-1]).write_bytes(b"x" * len(self.files[APKS[-1]]))
        self.run_upload(False)
        self.assertEqual(self.server.confirmed, ["latest.json", SUMS])

    def test_confirmed_asset_time_must_remain_unique_to_the_second(self):
        def same_second(state):
            state["assets"][0]["created_at"] = state["assets"][1]["created_at"].replace("Z", ".789Z")

        self.server.after = same_second
        self.run_upload(False)

    def test_unexpected_remote_error_cannot_print_raw_endpoint_or_token(self):
        with patch.object(self.server, "handle", side_effect=ValueError("https://storage.test/?secret-url")):
            self.run_upload(False)
