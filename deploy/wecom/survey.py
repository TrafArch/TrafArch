"""Convert a Feishu questionnaire record to a WeCom text card."""

from datetime import datetime, timedelta, timezone
import hashlib
import html
from urllib.parse import urlsplit


def text_field(value):
    if isinstance(value, list):
        return "、".join(filter(None, map(text_field, value)))
    if isinstance(value, dict):
        value = value.get("name") or value.get("text")
    if value is None:
        return ""
    if not isinstance(value, str):
        raise ValueError("Invalid text field")
    return value.strip()


def submission_time(value):
    stamp = str(value).strip() if value is not None else ""
    if not stamp:
        return "未提供"
    beijing = timezone(timedelta(hours=8))
    if stamp.isascii() and stamp.isdigit() and len(stamp) in (10, 13):
        seconds = int(stamp) / (1000 if len(stamp) == 13 else 1)
        parsed = datetime.fromtimestamp(seconds, timezone.utc)
    else:
        try:
            parsed = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        except ValueError:
            return stamp  # Feishu may already have formatted the time for display.
        if parsed.tzinfo is None:
            return stamp
    return parsed.astimezone(beijing).strftime("%Y-%m-%d %H:%M（北京时间）")


def bounded_text(text, limit, *, escape=False):
    """Fit a UTF-8 byte budget without splitting a code point or HTML entity."""
    parts = []
    length = 0
    for char in text:
        part = html.escape(char, quote=False) if escape else char
        size = len(part.encode("utf-8"))
        if length + size > limit:
            while length + 3 > limit:
                length -= len(parts.pop().encode("utf-8"))
            return "".join(parts) + "…"
        parts.append(part)
        length += size
    return "".join(parts)


def build_notification(data):
    record_id = data["record_id"].strip()
    if not record_id or len(record_id) > 256:
        raise ValueError("Invalid record_id")
    url = data["record_url"]
    if isinstance(url, dict):
        url = url.get("link") or url.get("url")
    if not isinstance(url, str):
        raise ValueError("Invalid record_url")
    url = url.strip()
    parsed = urlsplit(url)
    host = parsed.hostname or ""
    if (parsed.scheme != "https" or parsed.username is not None or parsed.port not in (None, 443)
            or not any(host == d or host.endswith("." + d) for d in ("feishu.cn", "larksuite.com"))
            or any(c.isspace() or c == "\\" for c in url) or len(url.encode("utf-8")) > 2048):
        raise ValueError("Invalid Feishu record URL")
    # Existing workflows may still send the QQ answer under the former name field.
    raw_qq = data.get("submitter_qq", data.get("submitter"))
    qq = str(raw_qq) if type(raw_qq) is int else text_field(raw_qq)
    if not (qq.isascii() and qq.isdigit()):
        qq = "未填写"
    kind = text_field(data["issue_type"]) or "未填写"
    content = text_field(data["issue_content"]) or "未填写"
    submitted = submission_time(data["submitted_at"])
    title = "问卷提交：TrafArch问题反馈收集"
    # Reserve room for each field within the WeCom description's UTF-8 budget.
    prefix = (f"提交时间：{bounded_text(submitted, 75, escape=True)}\n"
              f"问题类型：{bounded_text(kind, 70, escape=True)}\n问题内容：")
    suffix = f"\n提交人QQ号：{bounded_text(qq, 60)}"
    content_limit = 512 - len((prefix + suffix).encode("utf-8"))
    description = prefix + bounded_text(content, content_limit, escape=True) + suffix
    delivery = "survey:" + hashlib.sha256(record_id.encode("utf-8")).hexdigest()
    return delivery, {"title": title, "description": description, "url": url, "btntxt": "查看答卷"}
