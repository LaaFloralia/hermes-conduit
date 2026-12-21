#!/usr/bin/env python3
"""One GPT Live (API) WebRTC exchange for the Bridge's staff calls.

Runs only under op-run-batch.sh with openai-api.env.tpl, so OPENAI_API_KEY lives
in this short-lived process alone (never the Bridge, the dashboard or Hermes).
stdin: {"sdp": "<offer>", "session": {...}}   stdout: one JSON line, never the key
or OpenAI's error body (it can echo account details): only the status.
"""
import json
import os
import sys
import urllib.error
import urllib.request

URL = "https://api.openai.com/v1/live/sessions"
MAX_ANSWER = 64 * 1024
# An error body is read only to classify the refusal; it is never echoed.
MAX_ERROR_BYTES = 8 * 1024

# Static allowlists: only these exact OpenAI error codes/types may leave this
# process. Messages, account ids, org ids and key fragments never do.
SAFE_ERROR_CODES = frozenset({
    "insufficient_quota",
    "billing_hard_limit_reached",
    "billing_not_active",
    "credit_balance_too_low",
    "quota_exceeded",
    "rate_limit_exceeded",
    "slow_down",
    "invalid_api_key",
    "account_deactivated",
    "model_not_found",
    "organization_suspended",
})
SAFE_ERROR_TYPES = {
    "insufficient_quota": "insufficient_quota",
    "rate_limit_error": "rate_limit_exceeded",
}
QUOTA_REASON_CODES = frozenset({
    "insufficient_quota",
    "billing_hard_limit_reached",
    "billing_not_active",
    "credit_balance_too_low",
    "quota_exceeded",
    "account_deactivated",
    "organization_suspended",
})
RATE_LIMIT_REASON_CODES = frozenset({"rate_limit_exceeded", "slow_down"})


def classify_error_body(raw_bytes):
    """Map an OpenAI error body to one allowlisted reason code, or None."""
    try:
        parsed = json.loads(raw_bytes.decode("utf-8", "replace"))
    except Exception:
        return None
    if not isinstance(parsed, dict):
        return None
    err = parsed.get("error")
    if not isinstance(err, dict):
        return None
    code = err.get("code")
    if isinstance(code, str):
        normalized = code.strip().lower()
        if normalized in SAFE_ERROR_CODES:
            return normalized
    kind = err.get("type")
    if isinstance(kind, str):
        return SAFE_ERROR_TYPES.get(kind.strip().lower())
    return None


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):  # the bearer must never follow a redirect
        return None


def emit(doc):
    sys.stdout.write(json.dumps(doc, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def main():
    key = os.environ.get("OPENAI_API_KEY", "").strip()
    if not key:
        return emit({"ok": False, "answered": False, "code": "key_missing",
                     "message": "OpenAI APIキーを1Passwordから取得できませんでした。"})
    try:
        req = json.loads(sys.stdin.read(800 * 1024))
        sdp, session = req["sdp"], req["session"]
        assert isinstance(sdp, str) and sdp.startswith("v=0") and isinstance(session, dict)
    except Exception:
        return emit({"ok": False, "answered": False, "code": "bad_request", "message": "GPT Live（API）の要求が不正です。"})
    body = json.dumps({"session": session, "transport": {"type": "webrtc", "sdp": sdp}}).encode("utf-8")
    request = urllib.request.Request(URL, data=body, method="POST", headers={
        "Authorization": f"Bearer {key}", "Content-Type": "application/json"})
    del key
    opener = urllib.request.build_opener(NoRedirect)
    try:
        with opener.open(request, timeout=30) as response:
            status = response.status
            text = response.read(MAX_ANSWER + 1)
    except urllib.error.HTTPError as exc:
        status = exc.code
        try:
            raw = exc.read(MAX_ERROR_BYTES)
        except Exception:
            raw = b""
        exc.close()
        reason_code = classify_error_body(raw)
        del raw
        if status == 429:
            if reason_code in QUOTA_REASON_CODES:
                msg = "OpenAI APIの残高不足または利用上限に達しています（HTTP 429）。"
            elif reason_code in RATE_LIMIT_REASON_CODES:
                msg = "OpenAI APIのレート制限に達しました（HTTP 429）。しばらく待ってから再試行してください。"
            else:
                msg = "OpenAIの利用上限または残高不足です（HTTP 429）。"
        elif status == 401:
            msg = "OpenAIがAPIキーを拒否しました（HTTP 401）。"
        else:
            msg = f"GPT Live（API）が拒否されました（HTTP {status}）。"
        return emit({"ok": False, "answered": False, "status": status, "code": f"http_{status}",
                     "reasonCode": reason_code, "message": msg})
    except Exception as exc:  # network/timeout: the type only
        return emit({"ok": False, "answered": False, "code": type(exc).__name__,
                     "message": "GPT Live（API）に接続できませんでした。"})
    answered = 200 <= status < 300
    try:
        if len(text) > MAX_ANSWER:
            raise ValueError("too large")
        answer = json.loads(text.decode("utf-8", "replace"))
        session_out, transport = answer.get("session") or {}, answer.get("transport") or {}
        session_id, answer_sdp = session_out.get("id"), transport.get("sdp")
        if not (answered and isinstance(answer_sdp, str) and answer_sdp.startswith("v=0")
                and transport.get("type") == "webrtc" and isinstance(session_id, str)
                and 0 < len(session_id) <= 256 and session_id.isprintable()):
            raise ValueError("invalid answer")
    except Exception:
        return emit({"ok": False, "answered": answered, "status": status, "code": "invalid_answer",
                     "message": "GPT Live（API）の応答が不正でした。"})
    emit({"ok": True, "answered": True, "status": status, "sessionId": session_id, "sdp": answer_sdp})


if __name__ == "__main__":
    main()
