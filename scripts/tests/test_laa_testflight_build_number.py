"""Fixture-only tests for Hortensia testflight.sh + asc.mjs build-number reconciliation.

Exercises real bash + Node execution against a local 127.0.0.1 HTTP fixture server
with an ephemeral synthetic EC P-256 key. Zero live builds, zero real credentials,
zero App Store Connect mutations.
"""
from __future__ import annotations

import http.server
import json
import os
import shutil
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec


REPO_ROOT = Path(__file__).resolve().parents[2]
TESTFLIGHT_SH = REPO_ROOT / "scripts/laa/testflight.sh"
ASC_MJS = REPO_ROOT / "scripts/laa/asc.mjs"


def make_ephemeral_pem() -> str:
    key = ec.generate_private_key(ec.SECP256R1())
    return key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode()


class _FixtureAscServer:
    def __init__(self, handler_fn):
        self._handler_fn = handler_fn
        self.requests: list[tuple[str, str]] = []
        parent = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                parent.requests.append(("GET", self.path))
                status, payload = parent._handler_fn(self.path, parent.base_url)
                raw = json.dumps(payload).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def log_message(self, _fmt, *_args):
                pass

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.base_url = f"http://127.0.0.1:{self._server.server_address[1]}"
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

    def __enter__(self):
        self._thread.start()
        return self

    def __exit__(self, *_exc):
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=5)


class TestflightBuildNumberReconciliationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ephemeral_key = make_ephemeral_pem()

    def _prepare_harness(self, root: Path) -> tuple[Path, Path, Path, Path, Path]:
        repo = root / "repo"
        (repo / "scripts/laa").mkdir(parents=True)
        shutil.copy2(ASC_MJS, repo / "scripts/laa/asc.mjs")

        storage = root / "storage.py"
        storage.write_text(
            "import os, pathlib, sys\n"
            "if sys.argv[1] == 'create':\n"
            "    d = pathlib.Path(os.environ['TEST_WORK']) / 'run'\n"
            "    d.mkdir(parents=True, exist_ok=True)\n"
            "    print(d)\n"
            "else:\n"
            "    os.execvp(sys.argv[2], sys.argv[2:])\n"
        )
        slot = root / "slot.sh"
        slot.write_text("#!/bin/bash\nexec \"$@\"\n")
        slot.chmod(0o755)

        script = repo / "scripts/laa/testflight.sh"
        source = TESTFLIGHT_SH.read_text()
        source = source.replace("storage=/Users/laa/hq/harness/build_storage.py", f"storage={storage}")
        source = source.replace("slot=/Users/laa/hq/harness/build-slot.sh", f"slot={slot}")
        script.write_text(source)
        script.chmod(0o755)

        fakebin = root / "bin"
        fakebin.mkdir()
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node must be available in test environment")
        os.symlink(node_bin, fakebin / "node")

        record = root / "xcode-calls.log"
        xcodegen = fakebin / "xcodegen"
        xcodegen.write_text(
            "#!/bin/bash\n"
            "printf 'xcodegen %s\\n' \"$*\" >> \"$TEST_XCODE_LOG\"\n"
            "exit 0\n"
        )
        xcodegen.chmod(0o755)

        xcodebuild = fakebin / "xcodebuild"
        xcodebuild.write_text(
            "#!/bin/bash\n"
            "if [ \"${1:-}\" = -version ]; then echo 'Xcode 27.2'; exit 0; fi\n"
            "if [ \"${1:-}\" = -resolvePackageDependencies ]; then exit 0; fi\n"
            "printf 'xcodebuild %s\\n' \"$*\" >> \"$TEST_XCODE_LOG\"\n"
            "# Stop right at archive boundary: fixture test never runs real builds.\n"
            "exit 99\n"
        )
        xcodebuild.chmod(0o755)

        # Ensure `defaults` doesn't consult real host Xcode provisioning state.
        defaults_bin = fakebin / "defaults"
        defaults_bin.write_text("#!/bin/bash\nexit 1\n")
        defaults_bin.chmod(0o755)

        home = root / "home"
        home.mkdir()
        lock_dir = root / "release-locks"
        lock_dir.mkdir()
        result_file = root / "result-number"
        return script, fakebin, home, lock_dir, result_file

    def _run_build_phase(
        self,
        root: Path,
        base_url: str,
        *,
        local_last: str | None = None,
        candidate: str | None = None,
        explicit: str | None = None,
    ) -> tuple[subprocess.CompletedProcess[str], Path, Path, Path]:
        script, fakebin, home, lock_dir, result_file = self._prepare_harness(root)
        last_file = lock_dir / "laa-ios-last-number"
        if local_last is not None:
            last_file.write_text(f"{local_last}\n")
        xcode_log = root / "xcode-calls.log"
        env = {
            "HOME": str(home),
            "PATH": f"{fakebin}:/usr/bin:/bin:/usr/sbin:/sbin",
            "LAA_BRIDGE_URL": "https://bridge.fixture.test:8445",
            "LAA_RELAY_PUBLIC_URL": "https://relay.fixture.test:9443",
            "LAA_TF_BUILD_PHASE": "1",
            "LAA_TF_RESULT_FILE": str(result_file),
            "LAA_RELEASE_LOCK_DIR": str(lock_dir),
            "LAA_RELEASE_DERIVED_DATA": str(root / "dd"),
            "LAA_WEBRTC_AUTO_CACHE": "0",
            "ASC_KEY": self.ephemeral_key,
            "ASC_KEY_ID": "TESTKEY123",
            "ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000",
            "ASC_TEST_API_BASE": base_url,
            "TEST_WORK": str(root / "work"),
            "TEST_XCODE_LOG": str(xcode_log),
        }
        if candidate is not None:
            env["LAA_TF_CANDIDATE_NUMBER"] = candidate
        if explicit is not None:
            env["CURRENT_PROJECT_VERSION"] = explicit
        proc = subprocess.run(
            ["/bin/bash", str(script)],
            env=env,
            capture_output=True,
            text=True,
            timeout=20,
        )
        return proc, result_file, last_file, xcode_log

    def test_reconciles_when_local_state_is_older_than_asc(self):
        def handler(path, _base):
            self.assertIn("filter[app]=6828276003", path)
            self.assertIn("limit=200", path)
            return 200, {
                "data": [
                    {"id": "b1", "attributes": {"version": "2612200415"}},
                    {"id": "b2", "attributes": {"version": "2612200410"}},
                ],
                "links": {},
            }

        with tempfile.TemporaryDirectory() as tmp, _FixtureAscServer(handler) as srv:
            proc, result_file, last_file, xcode_log = self._run_build_phase(
                Path(tmp),
                srv.base_url,
                local_last="2612100001",
                candidate="2612200400",
            )
            # Reached stubbed xcodebuild archive (exit 99 -> testflight fails at archive step).
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(result_file.read_text().strip(), "2612200416")
            self.assertEqual(last_file.read_text().strip(), "2612200416")
            self.assertIn("CURRENT_PROJECT_VERSION=2612200416", xcode_log.read_text())

    def test_paginates_past_20_and_picks_max_at_index_21_plus(self):
        page1 = [{"id": f"b-{i}", "attributes": {"version": str(101 + i)}} for i in range(20)]
        page2 = [
            {"id": "b-21", "attributes": {"version": "99"}},
            {"id": "b-22", "attributes": {"version": "2612209900"}},
            {"id": "b-23", "attributes": {"version": "non-numeric"}},
        ]

        def handler(path, base):
            qs = parse_qs(urlparse(path).query)
            if qs.get("page") == ["2"]:
                return 200, {"data": page2, "links": {}}
            return 200, {
                "data": page1,
                "links": {"next": f"{base}/v1/builds?filter[app]=6828276003&page=2&limit=200"},
            }

        with tempfile.TemporaryDirectory() as tmp, _FixtureAscServer(handler) as srv:
            proc, result_file, last_file, xcode_log = self._run_build_phase(
                Path(tmp),
                srv.base_url,
                local_last="120",
                candidate="2612200400",
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(len(srv.requests), 2)
            self.assertEqual(result_file.read_text().strip(), "2612209901")
            self.assertEqual(last_file.read_text().strip(), "2612209901")
            self.assertIn("CURRENT_PROJECT_VERSION=2612209901", xcode_log.read_text())

    def test_explicit_build_number_colliding_with_asc_is_rejected_before_build(self):
        def handler(_path, _base):
            return 200, {
                "data": [{"id": "b1", "attributes": {"version": "2612200415"}}],
                "links": {},
            }

        with tempfile.TemporaryDirectory() as tmp, _FixtureAscServer(handler) as srv:
            proc, result_file, last_file, xcode_log = self._run_build_phase(
                Path(tmp),
                srv.base_url,
                local_last="2612100001",
                explicit="2612200415",
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("must exceed App Store Connect max build number (2612200415)", proc.stderr)
            self.assertFalse(xcode_log.exists(), "xcodegen/xcodebuild must not run on build-number collision")
            self.assertEqual(last_file.read_text().strip(), "2612100001")
            self.assertFalse(result_file.exists())

    def test_respects_newer_local_reserved_number_during_inflight_upload(self):
        def handler(_path, _base):
            return 200, {
                "data": [{"id": "b1", "attributes": {"version": "2612200599"}}],
                "links": {},
            }

        with tempfile.TemporaryDirectory() as tmp, _FixtureAscServer(handler) as srv:
            proc, result_file, last_file, xcode_log = self._run_build_phase(
                Path(tmp),
                srv.base_url,
                local_last="2612200600",
                candidate="2612200600",
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(result_file.read_text().strip(), "2612200601")
            self.assertEqual(last_file.read_text().strip(), "2612200601")
            self.assertIn("CURRENT_PROJECT_VERSION=2612200601", xcode_log.read_text())

    def test_fails_closed_when_asc_returns_error(self):
        def handler(_path, _base):
            return 500, {"errors": [{"code": "INTERNAL", "detail": "boom"}]}

        with tempfile.TemporaryDirectory() as tmp, _FixtureAscServer(handler) as srv:
            proc, result_file, last_file, xcode_log = self._run_build_phase(
                Path(tmp),
                srv.base_url,
                local_last="2612100001",
                candidate="2612200400",
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("failed to reconcile build number", proc.stderr)
            self.assertFalse(xcode_log.exists())
            self.assertEqual(last_file.read_text().strip(), "2612100001")
            self.assertFalse(result_file.exists())

    def test_asc_rejects_non_loopback_base_foreign_origin_and_loops(self):
        env_base = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "ASC_KEY": self.ephemeral_key,
            "ASC_KEY_ID": "TESTKEY123",
            "ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000",
        }
        bad_base = subprocess.run(
            ["node", str(ASC_MJS), "max-build-number", "6828276003"],
            env=dict(env_base, ASC_TEST_API_BASE="https://evil.example"),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotEqual(bad_base.returncode, 0)
        self.assertIn("must be a loopback", bad_base.stderr)

        with _FixtureAscServer(
            lambda _p, _b: (200, {"data": [{"id": "1", "attributes": {"version": "10"}}], "links": {"next": "https://evil.example/v1/builds"}})
        ) as srv:
            foreign = subprocess.run(
                ["node", str(ASC_MJS), "max-build-number", "6828276003"],
                env=dict(env_base, ASC_TEST_API_BASE=srv.base_url),
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertNotEqual(foreign.returncode, 0)
            self.assertIn("unexpected pagination origin", foreign.stderr)

        with _FixtureAscServer(
            lambda p, b: (200, {"data": [{"id": "1", "attributes": {"version": "10"}}], "links": {"next": f"{b}{p}"}})
        ) as srv:
            loop = subprocess.run(
                ["node", str(ASC_MJS), "max-build-number", "6828276003"],
                env=dict(env_base, ASC_TEST_API_BASE=srv.base_url),
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertNotEqual(loop.returncode, 0)
            self.assertIn("pagination loop", loop.stderr)


if __name__ == "__main__":
    unittest.main()
