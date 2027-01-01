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

import feishu
import service


class WebhookTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        db = patch.object(service, "DB", str(Path(temp.name) / "test.sqlite"))
        db.start()
        self.addCleanup(db.stop)
        feishu_db = patch.object(service, "FEISHU_DB", "feishu-test.sqlite")
        feishu_db.start()
        self.addCleanup(feishu_db.stop)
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

    def _post(self, path, body, headers):
        http = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            # A 401 can close the loopback connection before the second write
            # on Windows. Send the same headers and body together.
            chunks = []
            with patch.object(http, "send", chunks.append):
                http.request("POST", path, body, headers)
            http.send(b"".join(chunks))
            return http.getresponse().status
        finally:
            http.close()

    def post(self, event, data, delivery=None, key=b"unit-test"):
        body = json.dumps(data).encode()
        signature = hmac.new(key, body, hashlib.sha256).hexdigest()
        return self._post(service.HOOK_PATH, body, {
            "X-Hub-Signature-256": "sha256=" + signature,
            "X-GitHub-Delivery": delivery or str(uuid4()), "X-GitHub-Event": event,
        })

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

    def test_feishu_queue_is_independent_per_recipient(self):
        recipients = ("ou_testmember00000001", "ou_testmember00000002", "ou_testmember00000003")
        card = {"title": "GitHub · 新 Issue #3", "description": "标题：测试",
                "url": service.REPO_URL + "/issues/3", "btntxt": "查看详情"}
        service.enqueue(self.conn, "issue-event", card, number_push=False,
                        feishu_recipients=recipients)
        service.enqueue(self.conn, "issue-event", card, number_push=False,
                        feishu_recipients=recipients)
        self.assertEqual(self.conn.execute("SELECT count(*) FROM deliveries").fetchone(), (1,))
        self.assertEqual(self.conn.execute("SELECT count(*) FROM feishu_queue.deliveries").fetchone(), (3,))

        wecom = Mock()
        self.assertTrue(service.deliver_next(self.conn, wecom))
        self.assertIsNone(self.conn.execute("SELECT card FROM deliveries").fetchone()[0])
        self.assertEqual(self.conn.execute(
            "SELECT count(*) FROM feishu_queue.deliveries WHERE sent IS NULL AND card IS NOT NULL").fetchone(), (3,))

        sender = Mock()
        sender.send.side_effect = [None, TimeoutError(), None, None]
        for _ in range(3):
            self.assertTrue(service.deliver_next_feishu(self.conn, sender))
        self.assertEqual(self.conn.execute(
            "SELECT count(*) FROM feishu_queue.deliveries WHERE sent IS NOT NULL AND card IS NULL").fetchone(), (2,))
        failed = self.conn.execute(
            "SELECT open_id, attempts, card FROM feishu_queue.deliveries WHERE sent IS NULL").fetchone()
        self.assertEqual(failed[0], recipients[1])
        self.assertEqual(failed[1], 1)
        self.assertIsNotNone(failed[2])
        with self.conn:
            self.conn.execute("UPDATE feishu_queue.deliveries SET due=0 WHERE open_id=?", (recipients[1],))
        self.assertTrue(service.deliver_next_feishu(self.conn, sender))
        self.assertEqual(self.conn.execute(
            "SELECT count(*) FROM feishu_queue.deliveries WHERE sent IS NOT NULL AND card IS NULL").fetchone(), (3,))
        calls = sender.send.call_args_list
        self.assertEqual([call.args[1] for call in calls],
                         [recipients[0], recipients[1], recipients[2], recipients[1]])
        self.assertEqual(calls[1].args[2], calls[3].args[2])

    def test_webhook_fans_out_to_configured_feishu_open_ids(self):
        recipients = ("ou_testmember00000001", "ou_testmember00000002", "ou_testmember00000003")
        server = ThreadingHTTPServer(("127.0.0.1", 0), service.make_handler(
            b"unit-test", b"survey-token", self.cnb_config, recipients))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        original_server = self.server
        self.server = server
        try:
            payload = {"repository": {"full_name": service.REPO}, "zen": "test"}
            self.assertEqual(self.post("ping", payload), 202)
        finally:
            self.server = original_server
            server.shutdown()
            server.server_close()
        self.assertEqual(self.conn.execute("SELECT count(*) FROM deliveries").fetchone(), (1,))
        rows = self.conn.execute("""SELECT open_id FROM feishu_queue.deliveries ORDER BY rowid""").fetchall()
        self.assertEqual(tuple(row[0] for row in rows), recipients)

    def test_feishu_message_payload_and_invalid_token_refresh(self):
        client = feishu.Feishu({
            "app_id": "cli_aba4fc1d1a785bdf", "app_secret": "test-secret",
            "open_ids": ["ou_testmember00000001"],
        })
        responses = [
            {"code": 0, "tenant_access_token": "old-token", "expire": 7200},
            {"code": 99991663},
            {"code": 0, "tenant_access_token": "new-token", "expire": 7200},
            {"code": 0, "data": {"message_id": "om_test"}},
        ]
        card = {"title": "GitHub · 新 Issue #3", "description": "标题：<测试> *内容*",
                "url": service.REPO_URL + "/issues/3", "btntxt": "查看详情"}
        with patch.object(feishu, "api_request", side_effect=responses) as api:
            client.send(card, client.open_ids[0], "stable-request-uuid")
        self.assertEqual([call.args[0] for call in api.call_args_list],
                         [feishu.TOKEN_URL, feishu.MESSAGE_URL,
                          feishu.TOKEN_URL, feishu.MESSAGE_URL])
        first_message = api.call_args_list[1]
        second_message = api.call_args_list[3]
        self.assertEqual(first_message.args[2], "old-token")
        self.assertEqual(second_message.args[2], "new-token")
        body = second_message.args[1]
        self.assertEqual(body["receive_id"], client.open_ids[0])
        self.assertEqual(body["msg_type"], "interactive")
        self.assertEqual(body["uuid"], "stable-request-uuid")
        payload = json.loads(body["content"])
        self.assertEqual(payload["header"]["title"]["content"], card["title"])
        self.assertEqual(payload["elements"][0]["text"]["content"],
                         "标题：\\<测试\\> \\*内容\\*")
        self.assertEqual(payload["elements"][1]["actions"][0]["multi_url"]["url"], card["url"])

    def test_feishu_stops_retrying_after_limit(self):
        card = {"title": "问卷提交", "description": "内容", "url": "https://example.feishu.cn/base/x",
                "btntxt": "查看答卷"}
        with self.conn:
            self.conn.execute("""INSERT INTO feishu_queue.deliveries
                (id, open_id, card, attempts) VALUES (?, ?, ?, 11)""",
                              ("failed-event", "ou_testmember00000001", json.dumps(card)))
        sender = Mock()
        sender.send.side_effect = ValueError("im/v1/messages", 999999)
        self.assertTrue(service.deliver_next_feishu(self.conn, sender))
        row = self.conn.execute("""SELECT attempts, failed, last_error
            FROM feishu_queue.deliveries WHERE id='failed-event'""").fetchone()
        self.assertEqual(row[0], 12)
        self.assertIsNotNone(row[1])
        self.assertIn("999999", row[2])
        self.assertFalse(service.deliver_next_feishu(self.conn, sender))

    def test_feishu_does_not_retry_past_uuid_dedup_window(self):
        card = {"title": "GitHub · 新 Issue", "description": "内容",
                "url": service.REPO_URL + "/issues/1", "btntxt": "查看详情"}
        with self.conn:
            self.conn.execute("""INSERT INTO feishu_queue.deliveries
                (id, open_id, card, first_attempt) VALUES (?, ?, ?, ?)""",
                              ("expired-event", "ou_testmember00000001", json.dumps(card),
                               service.time.time() - 56 * 60))
        sender = Mock()
        self.assertTrue(service.deliver_next_feishu(self.conn, sender))
        sender.send.assert_not_called()
        failed, error = self.conn.execute("""SELECT failed, last_error FROM feishu_queue.deliveries
            WHERE id='expired-event'""").fetchone()
        self.assertIsNotNone(failed)
        self.assertEqual(error, "uuid_dedup_window_expired")

    def test_feishu_config_rejects_invalid_or_duplicate_open_ids(self):
        config = {"app_id": "cli_test", "app_secret": "secret",
                  "open_ids": ["ou_12345678", "ou_12345678"]}
        with self.assertRaisesRegex(ValueError, "open_ids"):
            feishu.Feishu(config)
        with self.assertRaisesRegex(ValueError, "open_ids"):
            feishu.Feishu({**config, "open_ids": ["email@example.com"]})

    def test_feishu_config_accepts_unique_member_mobiles(self):
        client = feishu.Feishu({"app_id": "cli_test", "app_secret": "secret",
                                "recipients": [{"name": "member", "mobile": "+1 (202) 555-0100"}]})
        self.assertEqual(client.open_ids, ("+12025550100",))
        with self.assertRaisesRegex(ValueError, "recipients"):
            feishu.Feishu({"app_id": "cli_test", "app_secret": "secret",
                           "recipients": [{"mobile": "+12025550100"},
                                          {"mobile": "+1 (202) 555-0100"}]})

    def test_feishu_resolves_mobile_with_current_app_and_caches(self):
        client = feishu.Feishu({"app_id": "cli_test", "app_secret": "secret",
                                "recipients": [{"mobile": "+1 202 555 0100"}]})
        responses = [
            {"code": 0, "tenant_access_token": "tenant-token", "expire": 7200},
            {"code": 0, "data": {"user_list": [{"user_id": "ou_currentapp12345678",
                                                     "mobile": "1 202 555 0100"}]}},
            {"code": 0, "data": {"message_id": "om_test"}},
        ]
        card = {"title": "测试", "description": "内容", "url": "https://example.com/", "btntxt": "查看"}
        with patch.object(feishu, "api_request", side_effect=responses) as api:
            self.assertEqual(client.resolve_open_id("+1 202 555 0100"), "ou_currentapp12345678")
            client.send(card, client.open_ids[0], "test-uuid")
        self.assertEqual(api.call_count, 3)
        self.assertEqual(api.call_args_list[1].args[0], feishu.LOOKUP_URL)
        self.assertEqual(api.call_args_list[1].args[1],
                         {"mobiles": ["+12025550100"], "include_resigned": False})
        self.assertEqual(api.call_args_list[1].args[2], "tenant-token")
        self.assertEqual(api.call_args.args[0], feishu.MESSAGE_URL)
        self.assertEqual(api.call_args.args[1]["receive_id"], "ou_currentapp12345678")
        self.assertEqual(api.call_args.args[2], "tenant-token")

    def test_feishu_lookup_requires_single_user(self):
        client = feishu.Feishu({"app_id": "cli_test", "app_secret": "secret",
                                "recipients": [{"mobile": "+12025550100"}]})
        with patch.object(client, "_access_token", return_value="tenant-token"), \
                patch.object(feishu, "api_request", return_value={
                    "code": 0, "data": {"user_list": [
                        {"user_id": "ou_otheruser12345678"},
                        {"user_id": "ou_otheruser87654321"}]}}):
            with self.assertRaisesRegex(ValueError, "unresolved_member"):
                client.resolve_open_id("+12025550100")

    def test_feishu_lookup_rejects_wrong_or_missing_mobile(self):
        mobile = "+12025550100"
        client = feishu.Feishu({"app_id": "cli_test", "app_secret": "secret",
                                "recipients": [{"mobile": mobile}]})
        for returned_mobile in ("+12025550101", "2025550100", None):
            with self.subTest(returned_mobile=returned_mobile), \
                    patch.object(client, "_access_token", return_value="tenant-token"), \
                    patch.object(feishu, "api_request", return_value={"code": 0, "data": {
                        "user_list": [{"user_id": "ou_testmember00000001", "mobile": returned_mobile}]
                    }}) as api:
                with self.assertRaisesRegex(ValueError, "unresolved_member"):
                    client.send({}, mobile, "test-uuid")
                self.assertEqual(api.call_count, 1)
                self.assertEqual(api.call_args.args[0], feishu.LOOKUP_URL)
                self.assertFalse(client.identity_cache)

    def survey_post(self, data, token="survey-token"):
        return self._post(service.SURVEY_PATH, json.dumps(data).encode(), {
            "Authorization": "Bearer " + token, "Content-Type": "application/json",
        })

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
        return self._post(service.CNB_PATH, raw, {
            "Authorization": "Bearer " + token, "Content-Type": "application/json",
            "X-CNB-Signature": signature,
        })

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
