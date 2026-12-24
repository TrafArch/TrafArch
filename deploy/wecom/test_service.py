import hashlib
import hmac
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
from io import BytesIO
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch
from uuid import uuid4

import service


class WebhookTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        db = patch.object(service, "DB", str(Path(temp.name) / "test.sqlite"))
        db.start()
        self.addCleanup(db.stop)
        self.conn = service.open_queue()
        self.addCleanup(self.conn.close)
        service.initialize(self.conn)
        self.cnb_config = {"token": "cnb-token", "signature_secret": "cnb-secret"}
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), service.make_handler(
            b"unit-test", b"survey-token", self.cnb_config))
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def post(self, event, data, delivery=None, key=b"unit-test"):
        body = json.dumps(data).encode()
        signature = hmac.new(key, body, hashlib.sha256).hexdigest()
        http = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            http.request("POST", service.HOOK_PATH, body, {
                "X-Hub-Signature-256": "sha256=" + signature,
                "X-GitHub-Delivery": delivery or str(uuid4()), "X-GitHub-Event": event,
            })
            return http.getresponse().status
        finally:
            http.close()

    @patch.object(service.feishu_run, "run_number", side_effect=[None, 230])
    def test_push_redelivery_and_retry(self, lookup):
        data = {"repository": {"full_name": service.REPO, "pushed_at": 1796703882}, "after": "a" * 40, "ref": "refs/heads/dev",
                "sender": {"login": "tester"}, "deleted": False,
                "head_commit": {"message": "修复 <首页>\n详情"}, "compare": service.REPO_URL + "/compare/a...b"}
        delivery = str(uuid4())
        self.assertEqual(self.post("push", data, delivery, key=b"wrong"), 403)
        self.assertEqual(self.post("push", data, delivery), 202)
        self.assertEqual(self.post("push", data, delivery), 202)
        ((raw,),) = self.conn.execute("SELECT card FROM deliveries").fetchall()
        card = json.loads(raw)
        self.assertEqual(card["title"], "GitHub · 代码推送")
        self.assertIn("操作人：tester", card["description"])
        self.assertEqual(card["url"], data["compare"])
        self.assertEqual(card["description"].splitlines()[-1], "内容：修复 &lt;首页&gt;")
        self.assertNotIn("详情", card["description"])
        sender = Mock()
        sender.send.side_effect = [TimeoutError(), None]
        service.deliver_next(self.conn, sender)
        self.assertFalse(service.deliver_next(self.conn, sender))
        sender.send.assert_not_called()
        with self.conn:
            self.conn.execute("UPDATE deliveries SET due=0")
        service.deliver_next(self.conn, sender)
        with self.conn:
            self.conn.execute("UPDATE deliveries SET due=0")
        service.deliver_next(self.conn, sender)
        self.post("push", data, delivery)
        self.assertFalse(service.deliver_next(self.conn, sender))
        self.assertEqual(sender.send.call_count, 2)
        self.assertEqual([call.args[0]["title"] for call in sender.send.call_args_list],
                         ["GitHub · 代码推送 #230"] * 2)
        self.assertEqual(lookup.call_count, 2)
        self.assertNotIn("_push", sender.send.call_args.args[0])
        # The worker prunes old queue entries. A redelivery must still keep its number.
        with self.conn:
            self.conn.execute("DELETE FROM deliveries WHERE id=?", (delivery,))
        self.post("push", data, delivery)
        self.assertFalse(service.deliver_next(self.conn, sender))

    def test_concurrent_push_deliveries(self):
        data = {"repository": {"full_name": service.REPO, "pushed_at": 1796703882}, "after": "a" * 40, "ref": "refs/heads/dev",
                "sender": {"login": "tester"}, "deleted": False}
        deliveries = [str(uuid4()) for _ in range(4)] * 2
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda delivery: self.post("push", data, delivery), deliveries))
        self.assertEqual(results, [202] * len(deliveries))
        self.assertEqual(self.conn.execute("SELECT count(*) FROM deliveries").fetchone(), (4,))

    def test_lookup_only_identifies_unique_feishu_push(self):
        push = {"sha": "a" * 40, "actor": "tester", "branch": "dev/test", "pushed_at": 1796703882}
        run = {"event": "push", "actor": {"login": "tester"}, "head_branch": push["branch"],
               "head_sha": push["sha"], "run_number": 230}
        for runs, expected in [([run], 230), ([], None), ([run, run], None),
                               ([dict(run, head_branch="main")], None)]:
            body = json.dumps({"total_count": len(runs), "workflow_runs": runs}).encode()
            with patch.object(service.feishu_run, "urlopen", return_value=BytesIO(body)) as api:
                self.assertEqual(service.feishu_run.run_number(service.REPO, push), expected)
                self.assertIn("/workflows/feishu-notify.yml/runs?", api.call_args.args[0].full_url)

    def test_subscriptions(self):
        base = {"repository": {"full_name": service.REPO}}
        self.assertEqual(self.post("ping", {**base, "zen": "ok"}), 202)
        self.assertEqual(self.post("push", {**base, "ref": "refs/tags/v1"}), 204)
        self.assertEqual(self.post("issues", {**base, "action": "closed"}), 204)
        self.assertEqual(self.post("ping", {"repository": {"full_name": "other/repo"}}), 403)
        issue = {"number": 3, "title": "测试", "user": {"login": "someone"},
                 "html_url": service.REPO_URL + "/issues/3"}
        self.assertEqual(self.post("issues", {**base, "action": "opened", "issue": issue}), 202)
        self.assertEqual(self.post("push", {**base, "ref": "refs/heads/x", "deleted": True,
                                            "sender": {"login": "someone"}}), 202)
        cards = [json.loads(row[0]) for row in self.conn.execute("SELECT card FROM deliveries ORDER BY rowid")]
        self.assertEqual([card["title"] for card in cards],
                         ["GitHub · 通知已连通", "GitHub · 新 Issue #3", "GitHub · 删除分支"])
        self.assertIn("创建人：someone", cards[1]["description"])
        self.assertIn("操作人：someone", cards[2]["description"])
        self.assertEqual([card["url"] for card in cards], [service.REPO_URL, issue["html_url"], service.REPO_URL])

    def test_refresh_token_then_reuse(self):
        app = service.WeCom({"corpid": "c", "secret": "s", "agentid": 1, "touser": "member"})
        token = {"errcode": 0, "access_token": "tok", "expires_in": 7200}
        with patch.object(service, "api_request", side_effect=[
                token, {"errcode": 42001}, token, {"errcode": 0}, {"errcode": 0}]) as api:
            app.send({"title": "1"})
            app.send({"title": "2"})
        self.assertEqual([c.args[0] for c in api.call_args_list],
                         ["gettoken", "message/send", "gettoken", "message/send", "message/send"])
        self.assertEqual(api.call_args.args[2]["touser"], "member")

    def survey_post(self, data, token="survey-token"):
        http = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            http.request("POST", service.SURVEY_PATH, json.dumps(data).encode(),
                         {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            return http.getresponse().status
        finally:
            http.close()

    def test_survey_card_and_duplicate_delivery(self):
        data = {"submitter_qq": "0123456789", "submitted_at": "2026-12-08T13:45:00Z",
                "issue_type": ["读取", "显示"], "issue_content": "第一行\n第二行 <详情>",
                "record_id": "rec123", "record_url": "https://example.feishu.cn/base/example?record=rec123"}
        self.assertEqual(self.survey_post(data, "unit-test"), 401)
        self.assertEqual(self.survey_post({**data, "record_url": "https://feishu.cn.invalid/test"}), 400)
        self.assertEqual(self.survey_post({**data, "record_id": ""}), 400)
        self.assertEqual(self.survey_post(data), 202)
        self.assertEqual(self.survey_post(data), 202)
        sender = Mock()
        self.assertTrue(service.deliver_next(self.conn, sender))
        card = sender.send.call_args.args[0]
        self.assertEqual(card["title"], "问卷提交：TrafArch问题反馈收集")
        self.assertEqual(card["description"], "提交时间：2026-12-08 21:45（北京时间）"
                         "\n问题类型：读取、显示\n问题内容：第一行\n第二行 &lt;详情&gt;\n提交人QQ号：0123456789")
        self.assertEqual(card["url"], data["record_url"])
        self.assertEqual(self.survey_post(data), 202)
        self.assertFalse(service.deliver_next(self.conn, sender))
        self.assertEqual(self.conn.execute("SELECT count(*) FROM numbering.pushes").fetchone(), (0,))

    def test_survey_url_probe(self):
        for method in ("GET", "HEAD"):
            http = HTTPConnection(*self.server.server_address, timeout=3)
            try:
                http.request(method, service.SURVEY_PATH)
                response = http.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(response.read(), b'{"status":"ready","method":"POST"}' if method == "GET" else b"")
            finally:
                http.close()
        self.assertEqual(self.conn.execute("SELECT count(*) FROM deliveries").fetchone(), (0,))

    def test_survey_display_limits_and_time(self):
        data = {"submitter": 123456789, "submitted_at": 1796737500000,
                "issue_type": "类别" * 100, "issue_content": "<&\n" * 300,
                "record_id": "rec321", "record_url": {"link": "https://example.feishu.cn/wiki/test"}}
        _, card = service.survey.build_notification(data)
        self.assertLessEqual(len(card["title"].encode()), 128)
        self.assertLessEqual(len(card["description"].encode()), 512)
        self.assertTrue(card["description"].endswith("…\n提交人QQ号：123456789"))
        _, blank = service.survey.build_notification({**data, "submitter": {"name": "小林"}, "submitted_at": "2026/12/08 22:15"})
        self.assertTrue(blank["description"].endswith("\n提交人QQ号：未填写"))
        self.assertIn("2026/12/08 22:15", blank["description"])
        self.assertEqual(service.survey.submission_time("1704067200000"), "2024-01-01 08:00（北京时间）")

    def cnb_post(self, data, token="cnb-token", key=b"cnb-secret"):
        raw = json.dumps(data, ensure_ascii=False).encode()
        signature = "sha256=" + hmac.new(key, raw, hashlib.sha256).hexdigest()
        http = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            http.request("POST", service.CNB_PATH, raw, {
                "Authorization": "Bearer " + token, "Content-Type": "application/json",
                "X-CNB-Signature": signature,
            })
            return http.getresponse().status
        finally:
            http.close()

    def test_cnb_card_auth_and_deduplication(self):
        data = {"CNB_EVENT": "push", "CNB_REPO_SLUG": "trafarch/trafarch",
                "CNB_BRANCH": "feature/test", "CNB_BUILD_USER": "tester",
                "CNB_COMMIT": "b" * 40, "CNB_BEFORE_SHA": "a" * 40,
                "CNB_BUILD_ID": "build-1", "CNB_COMMIT_MESSAGE_TITLE": '修复 "页面" <&> \\ 示例'}
        self.assertEqual(self.cnb_post(data, token="wrong"), 401)
        self.assertEqual(self.cnb_post(data, key=b"wrong"), 403)
        self.assertEqual(self.cnb_post({**data, "CNB_REPO_SLUG": "other/repo"}), 400)
        self.assertEqual(self.cnb_post(data), 202)
        self.assertEqual(self.cnb_post(data), 202)
        self.assertEqual(self.conn.execute("SELECT count(*) FROM deliveries").fetchone(), (1,))
        sender = Mock()
        self.assertTrue(service.deliver_next(self.conn, sender))
        card = sender.send.call_args.args[0]
        self.assertEqual(card["title"], "CNB · 代码推送")
        self.assertEqual(card["description"], '分支：feature/test\n操作人：tester\n内容：修复 "页面" &lt;&amp;&gt; \\ 示例')
        self.assertEqual(card["url"], service.cnb.REPO_URL + "/-/compare/" + "a" * 40 + ".." + "b" * 40)
        self.assertEqual(card["btntxt"], "查看改动")
        with self.conn:
            self.conn.execute("DELETE FROM deliveries")
        self.assertEqual(self.cnb_post(data), 202)
        self.assertFalse(service.deliver_next(self.conn, sender))

    def test_cnb_events_and_limits(self):
        data = {"CNB_EVENT": "push", "CNB_REPO_SLUG": "TrafArch/TrafArch",
                "CNB_BRANCH": "<&" * 100, "CNB_BUILD_USER": "<&" * 100,
                "CNB_COMMIT": "b" * 40, "CNB_BEFORE_SHA": "0" * 40,
                "CNB_BUILD_ID": "build-2", "CNB_COMMIT_MESSAGE_TITLE": "<&" * 1000}
        _, card = service.cnb.build_notification(data)
        self.assertLessEqual(len(card["description"].encode()), 512)
        self.assertEqual(card["url"], service.cnb.REPO_URL + "/-/commit/" + "b" * 40)
        self.assertEqual(self.cnb_post({**data, "CNB_EVENT": "tag_push"}), 204)
        self.assertEqual(self.cnb_post({**data, "CNB_COMMIT": "invalid"}), 400)
        _, deletion = service.cnb.build_notification({**data, "CNB_EVENT": "branch.delete"})
        self.assertEqual(deletion["title"], "CNB · 删除分支")
        _, test = service.cnb.build_notification({**data, "CNB_EVENT": "web_trigger_notify"})
        self.assertEqual(test["title"], "CNB · 代码推送（测试）")

    def test_cnb_push_prefers_committer_over_sync_account(self):
        data = {"CNB_EVENT": "push", "CNB_REPO_SLUG": "TrafArch/TrafArch",
                "CNB_BRANCH": "main", "CNB_BUILD_USER": "BI3TKL",
                "CNB_COMMITTER": "kajolno", "CNB_COMMIT": "b" * 40,
                "CNB_BUILD_ID": "build-3", "CNB_COMMIT_MESSAGE_TITLE": "测试"}
        _, card = service.cnb.build_notification(data)
        self.assertIn("操作人：kajolno", card["description"])
        _, fallback = service.cnb.build_notification({**data, "CNB_COMMITTER": " "})
        self.assertIn("操作人：BI3TKL", fallback["description"])
        _, deletion = service.cnb.build_notification({**data, "CNB_EVENT": "branch.delete"})
        self.assertIn("操作人：BI3TKL", deletion["description"])
