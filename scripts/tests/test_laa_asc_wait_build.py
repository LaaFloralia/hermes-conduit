"""Fixture-only tests for `asc.mjs wait-build`.

Runs the real script in Node with an in-memory App Store Connect and a virtual
clock (sleeps advance it). No socket is opened and no real credential is used;
any write or unknown request makes the run fail.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

REPO_ROOT = Path(__file__).resolve().parents[2]
ASC_MJS = Path(os.environ.get("ASC_SCRIPT_UNDER_TEST") or REPO_ROOT / "scripts/laa/asc.mjs")
DEADLINE_MS = 45 * 60 * 1000
DETAIL = "/v1/builds/b-1/buildBetaDetail"
LINKS = "/v1/betaGroups/g-1/relationships/builds"

PRELOAD = """
import { writeFileSync } from 'node:fs';
const config = JSON.parse(process.env.FIXTURE);
const requests = [];
let now = 1700000000000;
Date.now = () => now;
globalThis.setTimeout = (fn, ms = 0) => { now += ms; queueMicrotask(fn); return 0; };
let round = -1;
const json = (status, body) => new Response(JSON.stringify(body), { status });
globalThis.fetch = async (input, { method }) => {
  const url = new URL(input);
  requests.push(`${method} ${url.pathname}`);
  writeFileSync(process.env.FIXTURE_LOG, JSON.stringify(requests));
  if (method !== 'GET') throw new Error('wait-build must stay read-only');
  if (config.advance?.path === url.pathname) now += config.advance.ms;
  // Like App Store Connect, answer only the attributes named in fields[builds].
  const names = (url.searchParams.get('fields[builds]') ?? '').split(',');
  const attributes = Object.fromEntries(Object.entries({ version: '7', processingState: config.processing,
    expired: config.expired, expirationDate: config.expirationDate }).filter(([name]) => names.includes(name)));
  const poll = () => config.polls[Math.min(Math.max(round, 0), config.polls.length - 1)];
  switch (url.pathname) {
    case '/v1/builds': return json(200, { data: [{ id: 'b-1', attributes }] });
    case '/v1/builds/b-1':
      round += 1;
      if (config.buildStatus !== 200) return json(config.buildStatus, { errors: [{ detail: 'fixture' }] });
      return json(200, { data: { id: 'b-1', attributes } });
    case '/v1/betaGroups/g-1': return json(200, { data: { attributes: {
      name: 'LAA Internal', isInternalGroup: config.internal, hasAccessToAllBuilds: config.allBuilds } } });
    case '/v1/betaGroups/g-1/relationships/builds': {
      if (config.linkStatus !== 200) return json(config.linkStatus, { errors: [] });
      const data = poll().linked ? [{ type: 'builds', id: 'b-1' }] : [];
      if (!config.secondPage || url.searchParams.has('page')) return json(200, { data });
      return json(200, { data: [{ type: 'builds', id: 'b-old' }], links: { next: `${url.origin}${url.pathname}?page=2` } });
    }
    case '/v1/builds/b-1/buildBetaDetail': {
      const { state, status = 200 } = poll();
      if (status === 0) throw new TypeError('fetch failed');
      if (status !== 200) return json(status, { errors: [{ detail: 'fixture' }] });
      return json(200, { data: { attributes: config.internal
        ? { internalBuildState: state } : { internalBuildState: 'IN_BETA_TESTING', externalBuildState: state } } });
    }
    default: throw new Error(`Unhandled fixture request: ${url.pathname}`);
  }
};
"""

LIVE = {"linked": True, "state": "IN_BETA_TESTING"}


class WaitBuildTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = ec.generate_private_key(ec.SECP256R1()).private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        ).decode()

    def run_wait(self, *polls, **overrides):
        config = {
            "processing": "VALID", "expired": False, "expirationDate": None, "buildStatus": 200, "internal": True, "allBuilds": True,
            "linkStatus": 200, "secondPage": False, "advance": None, "polls": polls or [LIVE],
        } | overrides
        with tempfile.TemporaryDirectory() as tmp:
            preload, log = Path(tmp, "preload.mjs"), Path(tmp, "requests.json")
            preload.write_text(PRELOAD)
            result = subprocess.run(
                [shutil.which("node"), "--import", preload.as_uri(), str(ASC_MJS), "wait-build", "app-1", "7", "g-1"],
                env={"PATH": os.environ["PATH"], "ASC_KEY": self.key, "ASC_KEY_ID": "FIXTUREKEY",
                     "ASC_ISSUER_ID": "fixture-issuer", "FIXTURE": json.dumps(config), "FIXTURE_LOG": str(log)},
                capture_output=True, text=True, timeout=60,
            )
            self.requests = json.loads(log.read_text())
        self.output = result.stdout + result.stderr
        self.assertTrue(all(r.startswith("GET ") for r in self.requests), self.requests)
        return result

    def assert_failed(self, result, pattern):
        self.assertEqual(result.returncode, 1, self.output)
        self.assertNotIn("is VALID and available", result.stdout)
        self.assertRegex(result.stderr, pattern)

    def count(self, path):
        return self.requests.count(f"GET {path}")

    def test_linked_and_in_beta_testing_succeeds(self):
        for overrides in ({}, {"allBuilds": False}, {"secondPage": True}, {"internal": False, "allBuilds": None}):
            with self.subTest(overrides):
                result = self.run_wait(**overrides)
                self.assertEqual(result.returncode, 0, self.output)
                self.assertIn("build 7 is VALID and available to LAA Internal (g-1);", result.stdout)
                self.assertEqual(self.count(DETAIL), 1)

    def test_waits_for_the_link_and_the_state(self):
        result = self.run_wait(
            {"linked": False, "state": "READY_FOR_BETA_TESTING"},
            {"linked": True, "state": "READY_FOR_BETA_TESTING"}, LIVE)
        self.assertEqual(result.returncode, 0, self.output)
        self.assertEqual(self.count(DETAIL), 3)

    def test_expired_build_is_refused(self):
        for processing in ("VALID", "PROCESSING"):
            with self.subTest(processing):
                self.assert_failed(self.run_wait(expired=True, processing=processing), "build 7 is expired")

    def test_reached_expiration_date_is_refused_while_the_flag_is_false(self):
        # The fixture clock starts at 2023-11-14T14:13:20-08:00.
        for processing in ("VALID", "PROCESSING"):
            with self.subTest(processing):
                self.assert_failed(self.run_wait(expirationDate="2023-11-14T14:13:20-08:00", processing=processing),
                                   "build 7 is expired")
                self.assertEqual(self.count(DETAIL), 0)
        for date in ("2023-11-14T14:13:20.001-08:00", None, "not a date"):
            with self.subTest(date):
                self.assertEqual(self.run_wait(expirationDate=date).returncode, 0, self.output)

    def test_build_that_expires_while_waiting_is_refused(self):
        ready = {"linked": True, "state": "READY_FOR_BETA_TESTING"}
        self.assert_failed(self.run_wait(ready, LIVE, expirationDate="2023-11-14T14:13:50-08:00"), "build 7 is expired")
        self.assertEqual(self.count(DETAIL), 1)

    def test_unreadable_build_is_not_success(self):
        for status in (403, 503):
            with self.subTest(status):
                self.assert_failed(self.run_wait(buildStatus=status), "still UNKNOWN at the deadline")
                self.assertEqual(self.count(DETAIL), 0)

    def test_unlinked_ready_build_in_all_builds_group_is_not_success(self):
        self.assert_failed(self.run_wait({"linked": False, "state": "READY_FOR_BETA_TESTING"}),
                           r"not linked to LAA Internal, internal state READY_FOR_BETA_TESTING\) at the deadline")

    def test_unlinked_all_builds_group_fails_at_the_deadline(self):
        self.assert_failed(self.run_wait({"linked": False, "state": "IN_BETA_TESTING"}),
                           r"not linked to LAA Internal, internal state IN_BETA_TESTING\) at the deadline")
        self.assertEqual(self.count(LINKS), 90)

    def test_unlinked_group_without_all_builds_fails_at_once(self):
        self.assert_failed(self.run_wait({"linked": False, "state": "IN_BETA_TESTING"}, allBuilds=False),
                           "not available to LAA Internal")
        self.assertEqual(self.count(LINKS), 1)

    def test_ready_for_beta_testing_is_not_success(self):
        self.assert_failed(self.run_wait({"linked": True, "state": "READY_FOR_BETA_TESTING"}),
                           r"\(linked to LAA Internal, internal state READY_FOR_BETA_TESTING\) at the deadline")

    def test_external_group_uses_the_external_state(self):
        self.assert_failed(self.run_wait({"linked": True, "state": "WAITING_FOR_BETA_REVIEW"}, internal=False),
                           "external state WAITING_FOR_BETA_REVIEW")

    def test_transient_detail_failures_are_retried(self):
        polls = [{"linked": True, "status": s} for s in (404, 408, 429, 500, 503, 0)]
        result = self.run_wait(*polls, LIVE)
        self.assertEqual(result.returncode, 0, self.output)
        self.assertEqual(self.count(DETAIL), 7)

    def test_lasting_detail_failure_fails_at_the_deadline(self):
        for status, text in ((503, "HTTP 503"), (0, "no answer")):
            with self.subTest(status):
                self.assert_failed(self.run_wait({"linked": True, "status": status}), rf"unread \({text}\)\) at the deadline")

    def test_permanent_detail_failure_fails_at_once(self):
        for status in (400, 401, 403):
            with self.subTest(status):
                self.assert_failed(self.run_wait({"linked": True, "status": status}), f"beta detail of build 7 answered {status}")
                self.assertEqual(self.count(DETAIL), 1)

    def test_unreadable_links_fail(self):
        self.assert_failed(self.run_wait(linkStatus=403), "relationships/builds answered 403")

    def test_terminal_state_fails_at_once(self):
        self.assert_failed(self.run_wait({"linked": True, "state": "PROCESSING_EXCEPTION"}), "cannot be tested")
        self.assertEqual(self.count(DETAIL), 1)

    def test_no_further_poll_after_the_deadline(self):
        ready = {"linked": True, "state": "READY_FOR_BETA_TESTING"}
        # A sleep that ends exactly on the deadline starts no further poll; 1 ms earlier starts one.
        for ms, polls in ((DEADLINE_MS, 1), (DEADLINE_MS - 30_000, 1), (DEADLINE_MS - 30_001, 2)):
            with self.subTest(ms):
                self.assert_failed(self.run_wait(ready, LIVE if polls == 1 else ready,
                                                 advance={"path": "/v1/betaGroups/g-1", "ms": ms}), "at the deadline")
                self.assertEqual(self.count(DETAIL), polls)


if __name__ == "__main__":
    unittest.main()
