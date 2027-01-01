"""TrafArch repository webhook and notification senders (Python 3.9+)."""

import hashlib
import hmac
import html
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import logging
import os
from pathlib import Path
import sqlite3
import threading
import time
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from uuid import UUID, NAMESPACE_URL, uuid5
import feishu_run
import feishu

import survey
import cnb

REPO = "TrafArch/TrafArch"
REPO_URL = "https://github.com/" + REPO
HOOK_PATH = "/hooks/github/trafarch"
SURVEY_PATH = "/hooks/feishu/survey"
CNB_PATH = "/hooks/cnb/trafarch"
MAX_BODY = 25 * 1024 * 1024
DB = "deliveries.sqlite3"
FEISHU_DB = "feishu-deliveries.sqlite3"


def build_card(event, data):
    url = REPO_URL
    if event == "ping" and "zen" in data:
        title = "通知已连通"
        lines = [REPO]
        button = "查看仓库"
    elif event == "issues" and data["action"] == "opened":
        issue = data["issue"]
        title = f"新 Issue #{int(issue['number'])}"
        lines = [issue["title"][:150], "创建人：" + issue["user"]["login"]]
        url = issue["html_url"]
        button = "查看详情"
    elif event == "push" and data["ref"].startswith("refs/heads/"):
        branch = data["ref"][len("refs/heads/"):]
        actor = data["sender"]["login"]
        lines = ["分支：" + branch[:100], "操作人：" + actor]
        if data["deleted"]:
            title, button = "删除分支", "查看仓库"
        else:
            title, button = "代码推送", "查看改动"
            commit = data.get("head_commit") or {}
            summary = (commit.get("message") or "").splitlines()
            lines.append("内容：" + (summary[0][:150] if summary else "无提交信息"))
            url = data.get("compare") or commit.get("url") or REPO_URL
    else:
        return None
    if not (url == REPO_URL or url.startswith(REPO_URL + "/")):
        url = REPO_URL
    card = {"title": f"GitHub · {title}",
            "description": "\n".join(html.escape(line) for line in lines),
            "url": url, "btntxt": button}
    if event == "push" and not data["deleted"]:
        card["_push"] = {"sha": data["after"], "branch": branch, "actor": actor,
                         "pushed_at": data["repository"]["pushed_at"]}
    return card


def open_queue():
    conn = sqlite3.connect(DB)
    conn.execute("ATTACH DATABASE ? AS numbering", (str(Path(DB).with_name("push-numbers.sqlite3")),))
    conn.execute("ATTACH DATABASE ? AS feishu_queue", (str(Path(DB).with_name(FEISHU_DB)),))
    return conn


def initialize(conn):
    conn.execute("""CREATE TABLE IF NOT EXISTS deliveries (
        id TEXT PRIMARY KEY, card TEXT, due REAL NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0, sent REAL)""")
    conn.execute("CREATE INDEX IF NOT EXISTS pending ON deliveries(due) WHERE sent IS NULL")
    conn.execute("""CREATE TABLE IF NOT EXISTS feishu_queue.deliveries (
        id TEXT NOT NULL, open_id TEXT NOT NULL, card TEXT, due REAL NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0, sent REAL, failed REAL, last_error TEXT,
        first_attempt REAL,
        PRIMARY KEY(id, open_id))""")
    conn.execute("CREATE INDEX IF NOT EXISTS feishu_queue.pending ON deliveries(due) WHERE sent IS NULL")
    conn.execute("""CREATE TABLE IF NOT EXISTS numbering.pushes (
        number INTEGER PRIMARY KEY, delivery TEXT NOT NULL UNIQUE)""")
    conn.commit()


def enqueue(conn, delivery, card, *, number_push, feishu_recipients=()):
    with conn:
        if number_push:
            # Remember push delivery IDs even after the worker prunes old queue entries.
            conn.execute("BEGIN IMMEDIATE")
            allocation = conn.execute("""INSERT INTO numbering.pushes(delivery)
                SELECT ? WHERE NOT EXISTS (SELECT 1 FROM deliveries WHERE id=?)
                ON CONFLICT(delivery) DO NOTHING""", (delivery, delivery))
            if not allocation.rowcount:
                return
        conn.execute("INSERT INTO deliveries(id, card) VALUES (?, ?) ON CONFLICT(id) DO NOTHING",
                     (delivery, json.dumps(card, ensure_ascii=False)))
        for open_id in feishu_recipients:
            conn.execute("""INSERT INTO feishu_queue.deliveries(id, open_id, card)
                VALUES (?, ?, ?) ON CONFLICT(id, open_id) DO NOTHING""",
                         (delivery, open_id, json.dumps(card, ensure_ascii=False)))


def make_handler(secret, survey_token, cnb_config=None, feishu_open_ids=()):
    class Webhook(BaseHTTPRequestHandler):
        def survey_status(self, *, body):
            if self.path != SURVEY_PATH:
                self.send_error(404)
                return
            message = b'{"status":"ready","method":"POST"}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(message)))
            self.end_headers()
            if body:
                self.wfile.write(message)

        def do_GET(self):
            self.survey_status(body=True)

        def do_HEAD(self):
            self.survey_status(body=False)

        def do_POST(self):
            if self.path not in (HOOK_PATH, SURVEY_PATH, CNB_PATH):
                self.send_error(404)
                return
            is_survey = self.path == SURVEY_PATH
            is_cnb = self.path == CNB_PATH
            if is_survey or is_cnb:
                token = (cnb_config or {}).get("token", "").encode() if is_cnb else survey_token
                authorization = self.headers.get("Authorization", "").encode("latin-1")
                if not token or not hmac.compare_digest(authorization, b"Bearer " + token):
                    self.send_error(401)
                    return
                if self.headers.get_content_type() != "application/json":
                    self.send_error(415)
                    return
            try:
                size = int(self.headers.get("Content-Length", ""))
            except ValueError:
                self.send_error(411)
                return
            if not 0 < size <= (256 * 1024 if is_survey or is_cnb else MAX_BODY):
                self.send_error(413)
                return
            raw = self.rfile.read(size)
            if is_cnb:
                signing_key = cnb_config["signature_secret"].encode()
                expected = "sha256=" + hmac.new(signing_key, raw, hashlib.sha256).hexdigest()
                signature = self.headers.get("X-CNB-Signature", "")
                if not signature.isascii() or not hmac.compare_digest(expected, signature):
                    self.send_error(403)
                    return
                try:
                    delivery, card = cnb.build_notification(json.loads(raw))
                except (KeyError, AttributeError, ValueError, TypeError, IndexError):
                    self.send_error(400, "Invalid CNB context")
                    return
                self.queue_response(delivery, card, number_push=card is not None)
                return
            if is_survey:
                try:
                    delivery, card = survey.build_notification(json.loads(raw))
                except (KeyError, AttributeError, ValueError, TypeError):
                    self.send_error(400, "Invalid survey fields or JSON")
                    return
                self.queue_response(delivery, card, number_push=False)
                return
            expected = "sha256=" + hmac.new(secret, raw, hashlib.sha256).hexdigest()
            signature = self.headers.get("X-Hub-Signature-256", "")
            if not signature.isascii() or not hmac.compare_digest(expected, signature):
                self.send_error(403)
                return
            try:
                delivery = str(UUID(self.headers.get("X-GitHub-Delivery", "")))
                data = json.loads(raw)
                if data["repository"]["full_name"] != REPO:
                    self.send_error(403)
                    return
                event = self.headers.get("X-GitHub-Event")
                card = build_card(event, data)
            except (KeyError, AttributeError, ValueError, TypeError):
                self.send_error(400)
                return
            self.queue_response(delivery, card, number_push=event == "push" and not data.get("deleted"))

        def queue_response(self, delivery, card, *, number_push):
            if card:
                conn = open_queue()
                try:
                    enqueue(conn, delivery, card, number_push=number_push,
                            feishu_recipients=feishu_open_ids)
                finally:
                    conn.close()
            self.send_response(202 if card else 204)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def log_request(self, code="-", size="-"):
            logging.info("Webhook HTTP %s", code)

    return Webhook


def api_request(path, query, body=None):
    url = "https://qyapi.weixin.qq.com/cgi-bin/" + path + "?" + urlencode(query)
    req = Request(url, data=json.dumps(body).encode() if body is not None else None,
                  headers={"Content-Type": "application/json"})
    with urlopen(req, timeout=12) as response:
        return json.load(response)


class WeCom:
    def __init__(self, config):
        self.config = config
        self.expires = 0
        self.token = ""

    def send(self, card):
        for _ in range(2):
            if time.monotonic() >= self.expires:
                result = api_request("gettoken", {"corpid": self.config["corpid"],
                                                 "corpsecret": self.config["secret"]})
                if result.get("errcode") != 0:
                    raise ValueError("gettoken", result.get("errcode"))
                self.token = result["access_token"]
                self.expires = time.monotonic() + max(0, int(result["expires_in"]) - 60)
            result = api_request("message/send", {"access_token": self.token}, {
                "agentid": self.config["agentid"], "touser": self.config["touser"],
                "msgtype": "textcard", "textcard": card, "enable_duplicate_check": 1,
            })
            code = result.get("errcode")
            if code == 0:
                if result.get("invaliduser") or result.get("unlicenseduser"):
                    logging.warning("部分成员未能接收消息，请核对 UserID、应用范围和许可")
                return
            if code not in (40014, 42001):
                break
            self.expires = 0
        raise ValueError("message/send", code)


def deliver_next(conn, sender):
    row = conn.execute("""SELECT id, card, attempts FROM deliveries
        WHERE sent IS NULL AND due <= ? ORDER BY due, rowid LIMIT 1""", (time.time(),)).fetchone()
    if not row:
        return False
    delivery, card, attempts = row
    try:
        message = json.loads(card)
        if "_push" in message:
            number = feishu_run.run_number(REPO, message.pop("_push"))
            if number is None and attempts < 7:
                raise LookupError("Waiting for a unique Feishu workflow run")
            if number is not None:
                message["title"] += f" #{number}"
            else:
                logging.warning("No unique Feishu workflow run for %s", delivery)
            with conn:
                conn.execute("UPDATE deliveries SET card=? WHERE id=?", (json.dumps(message), delivery))
        sender.send(message)
    except Exception as exc:
        # Transport errors can include a URL containing secrets. Log only API codes or types.
        reason = exc.args if type(exc) is ValueError and len(exc.args) == 2 else type(exc).__name__
        logging.warning("Retry %s: %s", delivery, reason)
        delay = min(3600, 5 * 2 ** min(attempts, 10))
        with conn:
            conn.execute("UPDATE deliveries SET due=?, attempts=attempts+1 WHERE id=?",
                         (time.time() + delay, delivery))
    else:
        with conn:
            conn.execute("UPDATE deliveries SET sent=?, card=NULL WHERE id=?", (time.time(), delivery))
        logging.info("Sent %s", delivery)
    return True


def deliver_next_feishu(conn, sender):
    row = conn.execute("""SELECT id, open_id, card, attempts, first_attempt FROM feishu_queue.deliveries
        WHERE sent IS NULL AND failed IS NULL AND due <= ? ORDER BY due, rowid LIMIT 1""",
                       (time.time(),)).fetchone()
    if not row:
        return False
    delivery, open_id, card, attempts, first_attempt = row
    now = time.time()
    if first_attempt is not None and now - first_attempt >= 55 * 60:
        with conn:
            conn.execute("""UPDATE feishu_queue.deliveries SET failed=?,
                last_error='uuid_dedup_window_expired' WHERE id=? AND open_id=?""",
                         (now, delivery, open_id))
        logging.error("Failed Feishu %s after the safe retry window", delivery)
        return True
    if first_attempt is None:
        first_attempt = now
        with conn:
            conn.execute("UPDATE feishu_queue.deliveries SET first_attempt=? WHERE id=? AND open_id=?",
                         (first_attempt, delivery, open_id))
    try:
        message = json.loads(card)
        if "_push" in message:
            number = feishu_run.run_number(REPO, message.pop("_push"))
            if number is None and attempts < 7:
                raise LookupError("Waiting for a unique Feishu workflow run")
            if number is not None:
                message["title"] += f" #{number}"
            else:
                logging.warning("No unique Feishu workflow run for %s", delivery)
            with conn:
                conn.execute("UPDATE feishu_queue.deliveries SET card=? WHERE id=? AND open_id=?",
                             (json.dumps(message, ensure_ascii=False), delivery, open_id))
        request_uuid = str(uuid5(NAMESPACE_URL, "TrafArch Feishu:" + delivery + ":" + open_id))
        sender.send(message, open_id, request_uuid)
    except Exception as exc:
        # Do not log recipient IDs, message contents, tokens, or transport URLs.
        reason = exc.args if type(exc) is ValueError and len(exc.args) == 2 else type(exc).__name__
        if attempts + 1 >= 12:
            logging.error("Failed Feishu %s after 12 attempts: %s", delivery, reason)
            with conn:
                conn.execute("""UPDATE feishu_queue.deliveries
                    SET failed=?, attempts=attempts+1, last_error=? WHERE id=? AND open_id=?""",
                             (time.time(), str(reason)[:120], delivery, open_id))
        else:
            logging.warning("Retry Feishu %s: %s", delivery, reason)
            delay = min(3600, 5 * 2 ** min(attempts, 10))
            delay = min(delay, max(0, first_attempt + 55 * 60 - time.time()))
            with conn:
                conn.execute("""UPDATE feishu_queue.deliveries SET due=?, attempts=attempts+1
                    WHERE id=? AND open_id=?""", (time.time() + delay, delivery, open_id))
    else:
        with conn:
            conn.execute("""UPDATE feishu_queue.deliveries SET sent=?, card=NULL
                WHERE id=? AND open_id=?""", (time.time(), delivery, open_id))
        logging.info("Sent Feishu %s to recipient %s", delivery,
                     hashlib.sha256(open_id.encode()).hexdigest()[:10])
    return True


def worker(sender, feishu_sender=None):
    conn = open_queue()
    next_cleanup = 0
    while True:
        if time.monotonic() >= next_cleanup:
            with conn:
                conn.execute("DELETE FROM deliveries WHERE sent < ?", (time.time() - 7 * 86400,))
                conn.execute("""DELETE FROM feishu_queue.deliveries
                    WHERE sent < ? OR failed < ?""",
                             (time.time() - 7 * 86400, time.time() - 7 * 86400))
            next_cleanup = time.monotonic() + 86400
        did_work = deliver_next(conn, sender) if sender else False
        if feishu_sender:
            did_work = deliver_next_feishu(conn, feishu_sender) or did_work
        if not did_work:
            time.sleep(1)


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    credentials = Path(os.environ["CREDENTIALS_DIRECTORY"])
    secret = (credentials / "github.secret").read_bytes().strip()
    if not secret:
        raise SystemExit("Missing GitHub webhook secret")
    config = json.loads((credentials / "application.json").read_text())
    conn = open_queue()
    initialize(conn)
    conn.close()
    survey_token = (credentials / "survey.token").read_bytes().strip()
    cnb_path = credentials / "cnb.json"
    cnb_config = json.loads(cnb_path.read_text()) if cnb_path.exists() else None
    feishu_path = credentials / "feishu.json"
    feishu_config = None
    feishu_sender = None
    if feishu_path.exists():
        try:
            feishu_config = json.loads(feishu_path.read_text())
            feishu_sender = feishu.Feishu(feishu_config)
        except (OSError, json.JSONDecodeError, AttributeError, TypeError, ValueError) as exc:
            logging.error("Feishu configuration is invalid: %s", type(exc).__name__)
    feishu_open_ids = feishu_sender.open_ids if feishu_sender else ()
    server = ThreadingHTTPServer(("127.0.0.1", 8765),
                                 make_handler(secret, survey_token, cnb_config, feishu_open_ids))
    if not config and not feishu_sender:
        logging.info("Waiting for application settings. Webhooks will be queued.")
        server.serve_forever()
        return
    threading.Thread(target=server.serve_forever, daemon=True).start()
    worker(WeCom(config) if config else None, feishu_sender)


if __name__ == "__main__":
    main()
