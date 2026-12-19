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
        exc.close()
        messages = {401: "OpenAIがAPIキーを拒否しました（HTTP 401）。",
                    429: "OpenAIの利用上限または残高不足です（HTTP 429）。"}
        return emit({"ok": False, "answered": False, "status": status, "code": f"http_{status}",
                     "message": messages.get(status, f"GPT Live（API）が拒否されました（HTTP {status}）。")})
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
