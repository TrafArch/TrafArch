"""Feishu self-built app sender for per-user private messages."""

import html
import json
import re
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from urllib.parse import urlsplit


TOKEN_URL = "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal"
MESSAGE_URL = "https://open.feishu.cn/open-apis/im/v1/messages?receive_id_type=open_id"
LOOKUP_URL = "https://open.feishu.cn/open-apis/contact/v3/users/batch_get_id?user_id_type=open_id"
MOBILE = re.compile(r"\+[1-9][0-9]{7,14}\Z")
OPEN_ID = re.compile(r"ou_[A-Za-z0-9_-]{8,128}\Z")
MARKDOWN_SPECIAL = re.compile(r"([\\`*_{}\[\]()#+.!|<>~-])")


def markdown_text(value):
    """Render existing escaped card text without enabling user Markdown."""
    return MARKDOWN_SPECIAL.sub(r"\\\1", html.unescape(value))


def card_content(card):
    url = card["url"]
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.password is not None or parsed.port not in (None, 443)):
        raise ValueError("Invalid card URL")
    return {
        "config": {"wide_screen_mode": True},
        "header": {
            "template": "blue",
            "title": {"tag": "plain_text", "content": card["title"]},
        },
        "elements": [
            {"tag": "div", "text": {"tag": "lark_md", "content": markdown_text(card["description"])}},
            {"tag": "action", "actions": [{
                "tag": "button",
                "type": "primary",
                "text": {"tag": "plain_text", "content": card["btntxt"]},
                "multi_url": {"url": url, "android_url": url, "ios_url": url, "pc_url": url},
            }]},
        ],
    }


def api_request(url, body, token=None):
    headers = {"Content-Type": "application/json; charset=utf-8"}
    if token:
        headers["Authorization"] = "Bearer " + token
    request = Request(url, data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
                      headers=headers, method="POST")
    try:
        with urlopen(request, timeout=12) as response:
            return json.load(response)
    except HTTPError as exc:
        try:
            result = json.load(exc)
            if isinstance(result, dict) and type(result.get("code")) is int and result["code"] != 0:
                return {"code": result["code"]}
        except (ValueError, OSError):
            pass
        raise ValueError("feishu_http", exc.code) from None


class Feishu:
    def __init__(self, config):
        app_id = config.get("app_id")
        app_secret = config.get("app_secret")
        open_ids = config.get("open_ids")
        recipients = config.get("recipients")
        if not isinstance(app_id, str) or not app_id.strip():
            raise ValueError("Missing Feishu app_id")
        if not isinstance(app_secret, str) or not app_secret:
            raise ValueError("Missing Feishu app_secret")
        if recipients is not None:
            if (not isinstance(recipients, list) or not recipients
                    or any(not isinstance(item, dict) or not isinstance(item.get("mobile"), str)
                           or not MOBILE.fullmatch(self.normalize_mobile(item["mobile"]))
                           for item in recipients)):
                raise ValueError("Invalid Feishu recipients")
            open_ids = [self.normalize_mobile(item["mobile"]) for item in recipients]
            if len(set(open_ids)) != len(open_ids):
                raise ValueError("Duplicate Feishu recipients")
        elif (not isinstance(open_ids, list) or not open_ids
                or any(not isinstance(value, str) or not OPEN_ID.fullmatch(value) for value in open_ids)
                or len(set(open_ids)) != len(open_ids)):
            raise ValueError("Invalid Feishu open_ids")
        self.app_id = app_id
        self.app_secret = app_secret
        self.open_ids = tuple(open_ids)
        self.token = ""
        self.expires = 0
        self.identity_cache = {}

    @staticmethod
    def normalize_mobile(mobile):
        if not isinstance(mobile, str):
            return ""
        return re.sub(r"[\s()-]", "", mobile)

    def resolve_open_id(self, mobile, *, refresh=False):
        mobile = self.normalize_mobile(mobile)
        if not MOBILE.fullmatch(mobile):
            raise ValueError("contact_lookup", "invalid_mobile")
        cached = self.identity_cache.get(mobile)
        if not refresh and cached and cached[1] > time.monotonic():
            return cached[0]
        for attempt in range(2):
            result = api_request(LOOKUP_URL, {"mobiles": [mobile], "include_resigned": False},
                                 self._access_token())
            code = result.get("code", -1)
            if code == 99991663 and not attempt:
                self.expires = 0
                continue
            if code != 0:
                raise ValueError("contact_lookup", code)
            data = result.get("data")
            matches = data.get("user_list") if isinstance(data, dict) else None
            if (not isinstance(matches, list) or len(matches) != 1
                    or not isinstance(matches[0], dict)):
                raise ValueError("contact_lookup", "unresolved_member")
            # Some responses omit the leading plus; still require the full number.
            returned_mobile = self.normalize_mobile(matches[0].get("mobile"))
            open_id = matches[0].get("user_id")
            if (returned_mobile not in (mobile, mobile[1:])
                    or not isinstance(open_id, str) or not OPEN_ID.fullmatch(open_id)):
                raise ValueError("contact_lookup", "unresolved_member")
            self.identity_cache[mobile] = (open_id, time.monotonic() + 86400)
            return open_id

    def _access_token(self):
        if time.monotonic() < self.expires:
            return self.token
        result = api_request(TOKEN_URL, {"app_id": self.app_id, "app_secret": self.app_secret})
        code = result.get("code", result.get("errcode", 0))
        token = result.get("tenant_access_token") or result.get("access_token")
        if code != 0 or not token:
            raise ValueError("tenant_access_token", code)
        self.token = token
        lifetime = max(60, int(result.get("expire", result.get("expires_in", 7200))))
        self.expires = time.monotonic() + max(1, lifetime - 300)
        return self.token

    def send(self, card, open_id, request_uuid):
        mobile = open_id if open_id.startswith("+") else None
        if mobile:
            open_id = self.resolve_open_id(mobile)
        content = json.dumps(card_content(card), ensure_ascii=False, separators=(",", ":"))
        for attempt in range(2):
            token = self._access_token()
            result = api_request(MESSAGE_URL, {
                "receive_id": open_id,
                "msg_type": "interactive",
                "content": content,
                "uuid": request_uuid,
            }, token)
            code = result.get("code", result.get("errcode", 0))
            if code == 0:
                if not result.get("data", {}).get("message_id"):
                    raise ValueError("im/v1/messages", "missing_message_id")
                return
            if code != 99991663 or attempt:
                if mobile and code in (99992361,):
                    self.identity_cache.pop(mobile, None)
                raise ValueError("im/v1/messages", code)
            self.expires = 0
