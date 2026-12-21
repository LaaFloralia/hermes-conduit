"""Tests for the one-shot GPT Live (API) exchange script.

Covers the allowlisted error classification and the mocked HTTPError path: the
script must never echo OpenAI's error body (messages, account/org ids, key
fragments) and must read at most MAX_ERROR_BYTES of it.
"""
import importlib.util
import io
import json
import os
import sys
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "gpt-live-api-exchange.py"
spec = importlib.util.spec_from_file_location("gpt_live_api_exchange", SCRIPT)
exchange = importlib.util.module_from_spec(spec)
spec.loader.exec_module(exchange)


def body(doc):
    return json.dumps(doc).encode("utf-8")


class CountingBody(io.BytesIO):
    def __init__(self, data):
        super().__init__(data)
        self.read_sizes = []

    def read(self, size=-1):
        self.read_sizes.append(size)
        return super().read(size)


class ClassifyErrorBodyTest(unittest.TestCase):
    def test_quota_codes(self):
        for code in ("insufficient_quota", "billing_hard_limit_reached", "billing_not_active",
                     "credit_balance_too_low", "quota_exceeded", "account_deactivated",
                     "organization_suspended"):
            self.assertEqual(exchange.classify_error_body(body({"error": {"code": code}})), code)

    def test_rate_limit_codes(self):
        for code in ("rate_limit_exceeded", "slow_down"):
            self.assertEqual(exchange.classify_error_body(body({"error": {"code": code}})), code)

    def test_code_is_normalized(self):
        self.assertEqual(
            exchange.classify_error_body(body({"error": {"code": "  Insufficient_Quota "}})),
            "insufficient_quota")

    def test_error_type_mapping(self):
        self.assertEqual(
            exchange.classify_error_body(body({"error": {"type": "rate_limit_error"}})),
            "rate_limit_exceeded")
        self.assertEqual(
            exchange.classify_error_body(body({"error": {"type": "insufficient_quota"}})),
            "insufficient_quota")

    def test_code_wins_over_type(self):
        self.assertEqual(
            exchange.classify_error_body(body({"error": {"code": "slow_down", "type": "rate_limit_error"}})),
            "slow_down")

    def test_non_json_and_non_dict(self):
        for raw in (b"", b"not json", b"<html>502</html>", b"[]", b'"text"', b"null", b"123"):
            self.assertIsNone(exchange.classify_error_body(raw))
        self.assertIsNone(exchange.classify_error_body(body({"error": "insufficient_quota"})))
        self.assertIsNone(exchange.classify_error_body(body({"message": "insufficient_quota"})))
        self.assertIsNone(exchange.classify_error_body(body({"error": {"code": 429, "type": 7}})))

    def test_unknown_code_and_sensitive_fields_are_dropped(self):
        raw = body({"error": {"code": "org-secret-12345", "type": "sk-test", "message": "sk-live-abcdef",
                              "account_id": "acct_123", "organization_id": "org_456"}})
        self.assertIsNone(exchange.classify_error_body(raw))

    def test_unknown_code_falls_back_to_safe_type(self):
        raw = body({"error": {"code": "org-secret-12345", "type": "rate_limit_error"}})
        self.assertEqual(exchange.classify_error_body(raw), "rate_limit_exceeded")

    def test_oversized_body_is_bounded(self):
        self.assertEqual(exchange.MAX_ERROR_BYTES, 8 * 1024)
        big = body({"error": {"code": "insufficient_quota", "message": "x" * (64 * 1024)}})
        self.assertGreater(len(big), exchange.MAX_ERROR_BYTES)
        # The caller truncates to MAX_ERROR_BYTES, which is no longer valid JSON.
        self.assertIsNone(exchange.classify_error_body(big[:exchange.MAX_ERROR_BYTES]))


class ExchangeMainTest(unittest.TestCase):
    def run_main(self, error=None):
        stdin = io.StringIO(json.dumps({"sdp": "v=0\r\n", "session": {"model": "gpt-live-1.2"}}))
        stdout = io.StringIO()
        opener = mock.Mock()
        if error is not None:
            opener.open.side_effect = error
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test-key"}, clear=False), \
                mock.patch.object(sys, "stdin", stdin), \
                mock.patch.object(sys, "stdout", stdout), \
                mock.patch.object(exchange.urllib.request, "build_opener", return_value=opener):
            exchange.main()
        return json.loads(stdout.getvalue())

    def http_error(self, status, raw):
        return urllib.error.HTTPError(exchange.URL, status, "error", {}, CountingBody(raw))

    def test_insufficient_quota_429(self):
        err = self.http_error(429, body({"error": {"code": "insufficient_quota", "message": "secret"}}))
        doc = self.run_main(err)
        self.assertEqual(doc, {
            "ok": False, "answered": False, "status": 429, "code": "http_429",
            "reasonCode": "insufficient_quota",
            "message": "OpenAI APIの残高不足または利用上限に達しています（HTTP 429）。",
        })
        self.assertTrue(err.fp.closed, "error body closed")
        self.assertEqual(err.fp.read_sizes, [exchange.MAX_ERROR_BYTES])

    def test_billing_hard_limit_reached_429(self):
        err = self.http_error(429, body({"error": {"code": "billing_hard_limit_reached"}}))
        doc = self.run_main(err)
        self.assertEqual(doc["status"], 429)
        self.assertEqual(doc["reasonCode"], "billing_hard_limit_reached")
        self.assertEqual(doc["message"], "OpenAI APIの残高不足または利用上限に達しています（HTTP 429）。")

    def test_rate_limit_exceeded_429(self):
        err = self.http_error(429, body({"error": {"code": "rate_limit_exceeded"}}))
        doc = self.run_main(err)
        self.assertEqual(doc["status"], 429)
        self.assertEqual(doc["reasonCode"], "rate_limit_exceeded")
        self.assertEqual(doc["message"],
                         "OpenAI APIのレート制限に達しました（HTTP 429）。しばらく待ってから再試行してください。")

    def test_error_type_rate_limit_error_429(self):
        err = self.http_error(429, body({"error": {"type": "rate_limit_error"}}))
        doc = self.run_main(err)
        self.assertEqual(doc["reasonCode"], "rate_limit_exceeded")
        self.assertEqual(doc["message"],
                         "OpenAI APIのレート制限に達しました（HTTP 429）。しばらく待ってから再試行してください。")

    def test_non_json_429_uses_generic_message(self):
        err = self.http_error(429, b"<html>gateway</html>")
        doc = self.run_main(err)
        self.assertEqual(doc, {
            "ok": False, "answered": False, "status": 429, "code": "http_429",
            "reasonCode": None,
            "message": "OpenAIの利用上限または残高不足です（HTTP 429）。",
        })

    def test_unknown_code_never_leaks_org_account_or_key(self):
        raw = body({"error": {"code": "org-secret-12345", "type": "sk-test",
                              "message": "sk-live-abcdef", "account_id": "acct_123",
                              "organization_id": "org_456"}})
        err = self.http_error(429, raw)
        doc = self.run_main(err)
        self.assertIsNone(doc["reasonCode"])
        self.assertEqual(doc["message"], "OpenAIの利用上限または残高不足です（HTTP 429）。")
        serialized = json.dumps(doc, ensure_ascii=False)
        for secret in ("org-secret-12345", "sk-test", "sk-live-abcdef", "acct_123", "org_456"):
            self.assertNotIn(secret, serialized)

    def test_oversized_body_is_read_bounded(self):
        raw = body({"error": {"code": "insufficient_quota", "message": "x" * (64 * 1024)}})
        err = self.http_error(429, raw)
        doc = self.run_main(err)
        self.assertEqual(err.fp.read_sizes, [exchange.MAX_ERROR_BYTES])
        self.assertIsNone(doc["reasonCode"])
        self.assertEqual(doc["message"], "OpenAIの利用上限または残高不足です（HTTP 429）。")

    def test_read_failure_falls_back_to_no_reason(self):
        class Broken(io.BytesIO):
            def read(self, size=-1):
                raise OSError("socket gone")

        err = urllib.error.HTTPError(exchange.URL, 429, "error", {}, Broken(b""))
        doc = self.run_main(err)
        self.assertIsNone(doc["reasonCode"])
        self.assertEqual(doc["message"], "OpenAIの利用上限または残高不足です（HTTP 429）。")

    def test_401_keeps_existing_message(self):
        err = self.http_error(401, body({"error": {"code": "invalid_api_key"}}))
        doc = self.run_main(err)
        self.assertEqual(doc, {
            "ok": False, "answered": False, "status": 401, "code": "http_401",
            "reasonCode": "invalid_api_key",
            "message": "OpenAIがAPIキーを拒否しました（HTTP 401）。",
        })

    def test_other_status_keeps_default_message(self):
        err = self.http_error(500, body({"error": {"code": "model_not_found"}}))
        doc = self.run_main(err)
        self.assertEqual(doc["status"], 500)
        self.assertEqual(doc["code"], "http_500")
        self.assertEqual(doc["reasonCode"], "model_not_found")
        self.assertEqual(doc["message"], "GPT Live（API）が拒否されました（HTTP 500）。")


if __name__ == "__main__":
    unittest.main()
