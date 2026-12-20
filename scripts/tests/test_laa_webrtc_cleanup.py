"""Isolated exit/failure tests proving mac-release.sh and testflight.sh never leave
stale WebRTC-local references in shared Conduit.xcodeproj or leftover temp files.

Zero uploads, zero distribution, zero physical device operations, zero real builds.
"""
from __future__ import annotations

import http.server
import json
import os
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

REPO_ROOT = Path(__file__).resolve().parents[2]
MAC_RELEASE_SH = REPO_ROOT / "scripts/laa/mac-release.sh"
TESTFLIGHT_SH = REPO_ROOT / "scripts/laa/testflight.sh"
ASC_MJS = REPO_ROOT / "scripts/laa/asc.mjs"

SENTINEL_PBXPROJ = b"// SENTINEL CONCURRENT CONDUIT.XCODEPROJ CONTENT\n"


def _make_ephemeral_pem() -> str:
    key = ec.generate_private_key(ec.SECP256R1())
    return key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode()


class _FakeAscServer:
    def __init__(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                payload = json.dumps({
                    "data": [{"id": "b1", "attributes": {"version": "100"}}],
                    "links": {},
                }).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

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


class IsolatedWebRTCCleanupTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ephemeral_key = _make_ephemeral_pem()

    def _make_repo_fixture(self, root: Path, *, space_in_webrtc: bool = False) -> tuple[Path, Path, Path, Path, Path]:
        repo = root / "repo"
        scripts_dir = repo / "scripts/laa"
        scripts_dir.mkdir(parents=True)
        (repo / "project-laa.yml").write_text("include: []\n")

        shared_pbx = repo / "Conduit.xcodeproj/project.pbxproj"
        shared_pbx.parent.mkdir(parents=True)
        shared_pbx.write_bytes(SENTINEL_PBXPROJ)

        shutil.copy2(ASC_MJS, scripts_dir / "asc.mjs")
        for helper in ("keep-dsym.py", "check-brand-bundle.py"):
            (scripts_dir / helper).write_text("import sys\nraise SystemExit(0)\n")
        weak_date = scripts_dir / "check-weak-date-ops.sh"
        weak_date.write_text("#!/bin/sh\nexit 0\n")
        weak_date.chmod(0o755)

        fake_storage = root / "storage.py"
        fake_storage.write_text(
            "import os, pathlib, subprocess, sys\n"
            "if sys.argv[1] == 'create':\n"
            "    d = pathlib.Path(os.environ['TEST_EXT_RUN'])\n"
            "    d.mkdir(parents=True, exist_ok=True)\n"
            "    print(d)\n"
            "elif sys.argv[1] == 'guard':\n"
            "    raise SystemExit(subprocess.run(sys.argv[2:]).returncode)\n"
        )
        fake_slot = root / "slot.sh"
        fake_slot.write_text("#!/bin/bash\nexec \"$@\"\n")
        fake_slot.chmod(0o755)

        mac_script = scripts_dir / "mac-release.sh"
        mac_src = (
            MAC_RELEASE_SH.read_text()
            .replace("/Users/laa/hq/harness/build_storage.py", str(fake_storage))
            .replace("/Users/laa/hq/harness/build-slot.sh", str(fake_slot))
            .replace("/usr/bin/lipo", str(root / "bin/lipo"))
        )
        mac_script.write_text(mac_src)
        mac_script.chmod(0o755)

        tf_script = scripts_dir / "testflight.sh"
        tf_src = (
            TESTFLIGHT_SH.read_text()
            .replace("storage=/Users/laa/hq/harness/build_storage.py", f"storage={fake_storage}")
            .replace("slot=/Users/laa/hq/harness/build-slot.sh", f"slot={fake_slot}")
        )
        tf_script.write_text(tf_src)
        tf_script.chmod(0o755)

        bin_dir = root / "bin"
        bin_dir.mkdir()
        node_bin = shutil.which("node")
        if node_bin:
            os.symlink(node_bin, bin_dir / "node")

        lipo = bin_dir / "lipo"
        lipo.write_text("#!/bin/sh\nexit 0\n")
        lipo.chmod(0o755)

        defaults = bin_dir / "defaults"
        defaults.write_text("#!/bin/sh\nexit 1\n")
        defaults.chmod(0o755)

        # Fake xcodegen that reads the overlay spec name/path and creates the matching .xcodeproj.
        xcodegen = bin_dir / "xcodegen"
        xcodegen.write_text(
            "#!/usr/bin/env python3\n"
            "import os, pathlib, re, sys\n"
            "args = sys.argv[1:]\n"
            "spec = pathlib.Path(args[args.index('--spec') + 1])\n"
            "proj_dir = pathlib.Path(args[args.index('--project') + 1])\n"
            "spec_text = spec.read_text()\n"
            "m = re.search(r'^name:\\s*(\\S+)', spec_text, re.M)\n"
            "name = m.group(1) if m else 'Conduit'\n"
            "proj = proj_dir / f'{name}.xcodeproj'\n"
            "proj.mkdir(parents=True, exist_ok=True)\n"
            "(proj / 'project.pbxproj').write_text(spec_text)\n"
            "with open(os.environ['TEST_CALLS_LOG'], 'a') as f:\n"
            "    f.write(f'xcodegen name={name} has_webrtc={\"WebRTC:REPLACE\" in spec_text}\\n')\n"
            "    f.write(spec_text + '\\n---\\n')\n"
            "if os.environ.get('TEST_XCODEGEN_FAIL') == '1':\n"
            "    sys.exit(23)\n"
        )
        xcodegen.chmod(0o755)

        # Fake xcodebuild that logs invocations, supports normal/fail/sleep-for-TERM.
        xcodebuild = bin_dir / "xcodebuild"
        xcodebuild.write_text(
            "#!/usr/bin/env python3\n"
            "import os, pathlib, plistlib, sys, time\n"
            "args = sys.argv[1:]\n"
            "if args == ['-version']:\n"
            "    print('Xcode 27.2')\n"
            "    sys.exit(0)\n"
            "with open(os.environ['TEST_CALLS_LOG'], 'a') as f:\n"
            "    f.write('xcodebuild ' + ' '.join(args) + '\\n')\n"
            "if '-resolvePackageDependencies' in args:\n"
            "    sys.exit(int(os.environ.get('TEST_RESOLVE_RC', '0')))\n"
            "mode = os.environ.get('TEST_XCODEBUILD_MODE', 'ok')\n"
            "if mode == 'sleep' and 'archive' in args:\n"
            "    pathlib.Path(os.environ['TEST_READY_FILE']).write_text('ready')\n"
            "    time.sleep(30)\n"
            "if mode == 'fail' and 'archive' in args:\n"
            "    sys.exit(65)\n"
            "if 'archive' in args:\n"
            "    arc = pathlib.Path(args[args.index('-archivePath') + 1])\n"
            "    app = arc / 'Products/Applications/Hortensia.app'\n"
            "    (app / 'Contents/MacOS').mkdir(parents=True, exist_ok=True)\n"
            "    (app / 'Contents/MacOS/Hortensia').write_bytes(b'bin')\n"
            "    with open(app / 'Contents/Info.plist', 'wb') as fh:\n"
            "        plistlib.dump({'CFBundleExecutable': 'Hortensia', 'CFBundleVersion': '999', 'CFBundleIdentifier': 'com.laa-inc.laa'}, fh)\n"
            "    with open(arc / 'Info.plist', 'wb') as fh:\n"
            "        plistlib.dump({'ApplicationProperties': {'CFBundleVersion': '999', 'CFBundleShortVersionString': '0.1.0', 'SigningIdentity': 'Dev'}}, fh)\n"
            "elif '-exportArchive' in args:\n"
            "    exp = pathlib.Path(args[args.index('-exportPath') + 1])\n"
            "    exp.mkdir(parents=True, exist_ok=True)\n"
            "    (exp / 'Hortensia.ipa').write_bytes(b'ipa')\n"
        )
        xcodebuild.chmod(0o755)

        xcfw_name = "WebRTC local dir/WebRTC.xcframework" if space_in_webrtc else "WebRTC.xcframework"
        xcfw = root / xcfw_name
        xcfw.mkdir(parents=True)
        (xcfw / "Info.plist").write_text("<plist/>")

        return repo, bin_dir, shared_pbx, xcfw, root / "calls.log"

    def _assert_repo_clean(self, repo: Path, shared_pbx: Path, work: Path, isolated_name: str):
        self.assertEqual(shared_pbx.read_bytes(), SENTINEL_PBXPROJ)
        self.assertNotIn(b"WebRTC-local", shared_pbx.read_bytes())
        self.assertFalse((repo / f"{isolated_name}.xcodeproj").exists())
        self.assertEqual(list(repo.glob("project-laa-local-*.yml")), [])
        self.assertFalse((work / "WebRTC-local").exists())

    def test_mac_release_build_phase_exits_and_failures(self):
        for scenario in ("ok", "fail", "xcodegen-fail", "sigterm", "no-webrtc"):
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                repo, bin_dir, shared_pbx, xcfw, calls_log = self._make_repo_fixture(
                    root, space_in_webrtc=(scenario == "ok")
                )
                work = repo / "build/laa/mac/2612210001"
                work.mkdir(parents=True)
                ready = root / "ready"
                env = {
                    "HOME": str(root / "home"),
                    "PATH": f"{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin",
                    "LAA_MAC_BUILD_PHASE": "1",
                    "LAA_MAC_BUILD_NUMBER": "2612210001",
                    "LAA_MAC_WORK": str(work),
                    "LAA_RELEASE_DERIVED_DATA": str(root / "dd"),
                    "LAA_WEBRTC_AUTO_CACHE": "0",
                    "TEST_EXT_RUN": str(root / "ext-run"),
                    "TEST_CALLS_LOG": str(calls_log),
                    "TEST_READY_FILE": str(ready),
                }
                if scenario != "no-webrtc":
                    env["LAA_WEBRTC_XCFRAMEWORK"] = str(xcfw)
                if scenario == "fail":
                    env["TEST_XCODEBUILD_MODE"] = "fail"
                elif scenario == "xcodegen-fail":
                    env["TEST_XCODEGEN_FAIL"] = "1"
                elif scenario == "sigterm":
                    env["TEST_XCODEBUILD_MODE"] = "sleep"

                cmd = ["/bin/bash", str(repo / "scripts/laa/mac-release.sh"), "--archive-only"]
                if scenario == "sigterm":
                    proc = subprocess.Popen(
                        cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True
                    )
                    deadline = time.monotonic() + 5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(ready.exists(), "stub xcodebuild did not start")
                    os.killpg(proc.pid, signal.SIGTERM)
                    _out, err = proc.communicate(timeout=10)
                    rc = proc.returncode
                else:
                    res = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=20)
                    rc = res.returncode
                    err = res.stderr

                if scenario in ("ok", "no-webrtc"):
                    self.assertEqual(rc, 0, err)
                else:
                    self.assertNotEqual(rc, 0)

                calls = calls_log.read_text()
                self.assertIn("xcodegen name=Conduit-laa-mac ", calls)
                self.assertIn(
                    f"has_webrtc={scenario != 'no-webrtc'}",
                    calls,
                )
                if scenario != "xcodegen-fail":
                    self.assertIn(f"-project {repo}/Conduit-laa-mac.xcodeproj", calls)
                self._assert_repo_clean(repo, shared_pbx, work, "Conduit-laa-mac")

    def test_mac_release_outer_lock_preserves_other_holder_and_cleans_stale(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo, bin_dir, shared_pbx, xcfw, calls_log = self._make_repo_fixture(root)
            stale_proj = repo / "Conduit-laa-mac.xcodeproj"
            stale_proj.mkdir()
            (stale_proj / "project.pbxproj").write_text("stale")
            lock = repo / "build/laa/mac/.lock"
            lock.mkdir(parents=True)
            (lock / "pid").write_text(f"{os.getpid()}\n")

            env = {
                "HOME": str(root / "home"),
                "PATH": f"{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin",
                "CURRENT_PROJECT_VERSION": "2612210002",
                "LAA_RELEASE_DERIVED_DATA": str(root / "dd"),
                "LAA_WEBRTC_AUTO_CACHE": "0",
                "LAA_WEBRTC_XCFRAMEWORK": str(xcfw),
                "TEST_EXT_RUN": str(root / "ext-run"),
                "TEST_CALLS_LOG": str(calls_log),
            }
            blocked = subprocess.run(
                ["/bin/bash", str(repo / "scripts/laa/mac-release.sh"), "--archive-only"],
                env=env,
                capture_output=True,
                text=True,
                timeout=20,
            )
            self.assertNotEqual(blocked.returncode, 0)
            self.assertTrue(stale_proj.exists(), "blocked invocation must not remove active holder's isolated project")

            # Remove lock so the next run owns it and cleans the stale project on exit.
            (lock / "pid").unlink()
            lock.rmdir()
            res = subprocess.run(
                ["/bin/bash", str(repo / "scripts/laa/mac-release.sh"), "--archive-only"],
                env=env,
                capture_output=True,
                text=True,
                timeout=20,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self._assert_repo_clean(repo, shared_pbx, repo / "build/laa/mac/2612210002", "Conduit-laa-mac")

    def test_testflight_build_phase_exits_and_failures(self):
        for scenario in ("ok", "fail", "xcodegen-fail", "sigterm", "no-webrtc"):
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as tmp, _FakeAscServer() as srv:
                root = Path(tmp)
                repo, bin_dir, shared_pbx, xcfw, calls_log = self._make_repo_fixture(
                    root, space_in_webrtc=(scenario == "ok")
                )
                ext_run = root / "ext-run"
                lock_dir = root / "locks"
                lock_dir.mkdir()
                result_file = root / "result"
                ready = root / "ready"
                env = {
                    "HOME": str(root / "home"),
                    "PATH": f"{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin",
                    "LAA_BRIDGE_URL": "https://bridge.fixture.test:8445",
                    "LAA_RELAY_PUBLIC_URL": "https://relay.fixture.test:9443",
                    "LAA_EXPORT_DESTINATION": "export",
                    "LAA_TF_BUILD_PHASE": "1",
                    "LAA_TF_RESULT_FILE": str(result_file),
                    "LAA_TF_CANDIDATE_NUMBER": "2612210010",
                    "LAA_RELEASE_LOCK_DIR": str(lock_dir),
                    "LAA_RELEASE_DERIVED_DATA": str(root / "dd"),
                    "LAA_WEBRTC_AUTO_CACHE": "0",
                    "ASC_KEY": self.ephemeral_key,
                    "ASC_KEY_ID": "TESTKEY123",
                    "ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000",
                    "ASC_TEST_API_BASE": srv.base_url,
                    "TEST_EXT_RUN": str(ext_run),
                    "TEST_CALLS_LOG": str(calls_log),
                    "TEST_READY_FILE": str(ready),
                }
                if scenario != "no-webrtc":
                    env["LAA_WEBRTC_XCFRAMEWORK"] = str(xcfw)
                if scenario == "fail":
                    env["TEST_XCODEBUILD_MODE"] = "fail"
                elif scenario == "xcodegen-fail":
                    env["TEST_XCODEGEN_FAIL"] = "1"
                elif scenario == "sigterm":
                    env["TEST_XCODEBUILD_MODE"] = "sleep"

                cmd = ["/bin/bash", str(repo / "scripts/laa/testflight.sh")]
                if scenario == "sigterm":
                    proc = subprocess.Popen(
                        cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True
                    )
                    deadline = time.monotonic() + 5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(ready.exists(), "stub xcodebuild did not start")
                    os.killpg(proc.pid, signal.SIGTERM)
                    _out, err = proc.communicate(timeout=10)
                    rc = proc.returncode
                else:
                    res = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=20)
                    rc = res.returncode
                    err = res.stderr

                if scenario in ("ok", "no-webrtc"):
                    self.assertEqual(rc, 0, err)
                else:
                    self.assertNotEqual(rc, 0)

                calls = calls_log.read_text()
                self.assertIn("xcodegen name=Conduit-laa-ios ", calls)
                self.assertIn(f"has_webrtc={scenario != 'no-webrtc'}", calls)
                if scenario == "no-webrtc":
                    self.assertIn(f"-resolvePackageDependencies -jobs 4 -project {repo}/Conduit-laa-ios.xcodeproj", calls)
                if scenario != "xcodegen-fail":
                    self.assertIn(f"-project {repo}/Conduit-laa-ios.xcodeproj", calls)
                self._assert_repo_clean(repo, shared_pbx, ext_run, "Conduit-laa-ios")

    def test_real_xcodegen_overlay_preserves_shared_project_and_cleans_up(self):
        if shutil.which("xcodegen") is None:
            self.skipTest("xcodegen not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            calls_log = root / "calls.log"
            xcodebuild = bin_dir / "xcodebuild"
            xcodebuild.write_text(
                "#!/usr/bin/env python3\n"
                "import os, sys\n"
                "with open(os.environ['TEST_CALLS_LOG'], 'a') as f:\n"
                "    f.write('xcodebuild ' + ' '.join(sys.argv[1:]) + '\\n')\n"
                "sys.exit(65)\n"
            )
            xcodebuild.chmod(0o755)
            lipo = bin_dir / "lipo"
            lipo.write_text("#!/bin/sh\nexit 0\n")
            lipo.chmod(0o755)

            shared_pbx = REPO_ROOT / "Conduit.xcodeproj/project.pbxproj"
            existed_before = shared_pbx.exists()
            before_bytes = shared_pbx.read_bytes() if existed_before else None

            work = root / "mac-work"
            work.mkdir()
            xcfw = Path("/Volumes/LAA-Build/Caches/hortensia-packages/artifacts/webrtc/WebRTC/WebRTC.xcframework")
            if not (xcfw / "Info.plist").is_file():
                xcfw = root / "WebRTC.xcframework"
                xcfw.mkdir()
                (xcfw / "Info.plist").write_text("<plist/>")

            fake_storage = root / "storage.py"
            fake_storage.write_text(
                "import os, pathlib, subprocess, sys\n"
                "if sys.argv[1] == 'create':\n"
                "    d = pathlib.Path(os.environ['TEST_EXT_RUN'])\n"
                "    d.mkdir(parents=True, exist_ok=True)\n"
                "    print(d)\n"
                "elif sys.argv[1] == 'guard':\n"
                "    raise SystemExit(subprocess.run(sys.argv[2:]).returncode)\n"
            )
            env = {
                "HOME": str(root / "home"),
                "USER": os.environ.get("USER", "nobody"),
                "LOGNAME": os.environ.get("LOGNAME", os.environ.get("USER", "nobody")),
                "PATH": f"{bin_dir}:{shutil.which('xcodegen').rsplit('/', 1)[0]}:/usr/bin:/bin:/usr/sbin:/sbin",
                "LAA_MAC_BUILD_PHASE": "1",
                "LAA_MAC_BUILD_NUMBER": "2612219999",
                "LAA_MAC_WORK": str(work),
                "LAA_RELEASE_DERIVED_DATA": str(root / "dd"),
                "LAA_WEBRTC_AUTO_CACHE": "0",
                "LAA_WEBRTC_XCFRAMEWORK": str(xcfw),
                "TEST_EXT_RUN": str(root / "ext-run"),
                "TEST_CALLS_LOG": str(calls_log),
            }
            repo = root / "repo"
            scripts_dir = repo / "scripts/laa"
            scripts_dir.mkdir(parents=True)
            for item in REPO_ROOT.iterdir():
                if item.name in {"Conduit.xcodeproj", "Conduit-laa-mac.xcodeproj", "Conduit-laa-ios.xcodeproj", "build", "scripts", ".git"}:
                    continue
                os.symlink(item, repo / item.name)
            for item in (REPO_ROOT / "scripts").iterdir():
                if item.name == "laa":
                    continue
                os.symlink(item, repo / "scripts" / item.name)
            for item in (REPO_ROOT / "scripts/laa").iterdir():
                if item.name == "mac-release.sh":
                    continue
                os.symlink(item, scripts_dir / item.name)

            patched = scripts_dir / "mac-release.sh"
            patched.write_text(
                MAC_RELEASE_SH.read_text().replace("/Users/laa/hq/harness/build_storage.py", str(fake_storage))
            )
            patched.chmod(0o755)
            fake_shared = repo / "Conduit.xcodeproj/project.pbxproj"
            fake_shared.parent.mkdir(parents=True)
            fake_shared.write_bytes(SENTINEL_PBXPROJ)

            res = subprocess.run(
                ["/bin/bash", str(patched), "--archive-only"],
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertTrue(calls_log.exists(), f"xcodebuild was not called; stderr={res.stderr!r}")
            self.assertIn(f"-project {repo}/Conduit-laa-mac.xcodeproj", calls_log.read_text())
            self._assert_repo_clean(repo, fake_shared, work, "Conduit-laa-mac")
            self.assertEqual(shared_pbx.exists(), existed_before)
            if existed_before:
                self.assertEqual(shared_pbx.read_bytes(), before_bytes)


if __name__ == "__main__":
    unittest.main()
