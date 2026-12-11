"""Regression tests for cron_note_compat against the installed Hermes persistence layer.

Uses temporary directories only; never touches production state or triggers AI turns.
"""
from __future__ import annotations

import concurrent.futures
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

HERMES_ROOT = Path.home() / ".local/share/hermes-agent"
if HERMES_ROOT.is_dir() and str(HERMES_ROOT) not in sys.path:
    sys.path.insert(0, str(HERMES_ROOT))
    try:
        from pm.environments import activate_dependencies
        activate_dependencies(HERMES_ROOT)
    except Exception:  # noqa: BLE001
        pass

BRIDGE_SRC = Path(__file__).resolve().parents[1] / "src/routines"


def _load(name: str, filename: str):
    spec = importlib.util.spec_from_file_location(name, BRIDGE_SRC / filename)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


compat = _load("test_cron_note_compat", "cron_note_compat.py")
delivery = _load("test_routine_delivery_compat", "delivery.py")


def _has_persistence() -> bool:
    try:
        import persistence_assembly  # noqa: F401
        return True
    except ImportError:
        return False


@unittest.skipUnless(_has_persistence(), "installed Hermes persistence_assembly required")
class CronNoteCompatPersistenceTests(unittest.TestCase):
    def setUp(self):
        import persistence_assembly as pa
        from persistence.conversation.sessions import NewSession

        self.pa = pa
        self.NewSession = NewSession
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name) / "profile"
        self.home.mkdir()
        with pa.open_persistence(pa.profile_scope(home=self.home)) as store:
            store.sessions.create(NewSession(session_id="routines-root", source="cli"))
            store.sessions.set_title("routines-root", "Bot Chat")

    def _rows(self, session_id: str = "routines-root"):
        from persistence.conversation.messages import TranscriptRead, TranscriptView
        with self.pa.open_persistence_reader(self.home) as store:
            return store.messages.read_transcript(session_id, TranscriptRead(view=TranscriptView.ALL))

    def test_supported_true_with_persistence_even_without_legacy_session_db(self):
        self.assertTrue(compat._persistence_supported())
        self.assertTrue(compat.supported())

    def test_fail_closed_when_neither_persistence_nor_legacy_available(self):
        with patch.object(compat, "_persistence_supported", return_value=False), \
             patch.object(compat, "_legacy_supported", return_value=False):
            self.assertFalse(compat.supported())
            with self.assertRaisesRegex(ValueError, "Report-only storage unavailable; no AI turn"):
                compat.write_staff_note(self.home, "routines-root", "k1", "report", {})

    def test_bot_chat_tip_does_not_create_missing_db_and_follows_compression(self):
        missing = Path(self.temp.name) / "does-not-exist"
        self.assertIsNone(compat.bot_chat_tip(missing))
        self.assertFalse(missing.exists())
        self.assertEqual(compat.bot_chat_tip(self.home), "routines-root")

        with self.pa.open_persistence(self.pa.profile_scope(home=self.home)) as store:
            store.sessions.end("routines-root", "compression")
            store.sessions.create(self.NewSession(
                session_id="routines-child", source="cli", parent_session_id="routines-root"
            ))
        self.assertEqual(compat.bot_chat_tip(self.home), "routines-child")

    def test_write_staff_note_is_idempotent_and_preserves_first_text(self):
        meta = {
            "completion_note": ["conduit-cron:j1:r1"],
            "conduit_cron_report": True,
            "speaker": "laa-cto",
            "laa_group": "routines",
        }
        tip1 = compat.write_staff_note(self.home, "routines-root", "conduit-cron:j1:r1", "first composed text", meta)
        tip2 = compat.write_staff_note(self.home, "routines-root", "conduit-cron:j1:r1", "raw retry text", meta)
        self.assertEqual(tip1, "routines-root")
        self.assertEqual(tip2, "routines-root")

        rows = self._rows("routines-root")
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0].role, "user")
        self.assertEqual(rows[0].display_kind, "internal_notification")
        self.assertEqual(rows[0].content, "first composed text")
        self.assertEqual(rows[0].display_metadata["conduit_cron_delivery_id"], "conduit-cron:j1:r1")
        self.assertEqual(rows[0].display_metadata["completion_admission"], "conduit-cron:j1:r1")
        self.assertEqual(rows[0].display_metadata["speaker"], "laa-cto")
        self.assertEqual(rows[0].display_metadata["laa_group"], "routines")

    def test_compression_rotation_dedupes_and_targets_tip(self):
        compat.write_staff_note(self.home, "routines-root", "k1", "initial", {"speaker": "laa-cto"})
        with self.pa.open_persistence(self.pa.profile_scope(home=self.home)) as store:
            store.sessions.end("routines-root", "compression")
            store.sessions.create(self.NewSession(
                session_id="routines-child", source="cli", parent_session_id="routines-root"
            ))

        # Retry of k1 against root or child must not duplicate.
        self.assertEqual(compat.write_staff_note(self.home, "routines-root", "k1", "dup", {}), "routines-child")
        self.assertEqual(compat.write_staff_note(self.home, "routines-child", "k1", "dup2", {}), "routines-child")
        self.assertEqual(len(self._rows("routines-root")), 1)
        self.assertEqual(len(self._rows("routines-child")), 0)

        # New key targeting stale root lands on child tip.
        self.assertEqual(compat.write_staff_note(self.home, "routines-root", "k2", "second", {}), "routines-child")
        child_rows = self._rows("routines-child")
        self.assertEqual(len(child_rows), 1)
        self.assertEqual(child_rows[0].content, "second")

    def test_pre_upgrade_platform_message_id_dedupes_across_compression(self):
        from persistence.conversation.messages import NewMessage

        with self.pa.open_persistence(self.pa.profile_scope(home=self.home)) as store:
            store.messages.append(
                "routines-root",
                NewMessage(
                    role="user",
                    content="legacy composed note",
                    display_kind="internal_notification",
                    display_metadata={"conduit_cron_delivery_id": "legacy-k", "conduit_cron_report": True},
                    platform_message_id="legacy-k",
                ),
            )
            store.sessions.end("routines-root", "compression")
            store.sessions.create(self.NewSession(
                session_id="routines-child", source="cli", parent_session_id="routines-root"
            ))

        tip = compat.write_staff_note(self.home, "routines-root", "legacy-k", "raw retry", {})
        self.assertEqual(tip, "routines-child")
        self.assertEqual(len(self._rows("routines-root")), 1)
        self.assertEqual(len(self._rows("routines-child")), 0)

    def test_active_turn_lease_blocks_write_with_retryable_error(self):
        from persistence.core.errors import TurnLeaseLost

        with self.pa.open_persistence(self.pa.profile_scope(home=self.home)) as store:
            self.assertTrue(
                store.coordination.try_acquire_turn_lease(session_id="routines-root", holder="fg-turn", ttl_seconds=60.0)
            )
            try:
                with self.assertRaises(TurnLeaseLost) as ctx:
                    compat.write_staff_note(self.home, "routines-root", "k-leased", "blocked", {})
                self.assertNotIsInstance(ctx.exception, ValueError)
                self.assertEqual(len(self._rows("routines-root")), 0)
            finally:
                store.coordination.release_turn_lease(session_id="routines-root", holder="fg-turn")

        tip = compat.write_staff_note(self.home, "routines-root", "k-leased", "unblocked", {})
        self.assertEqual(tip, "routines-root")
        self.assertEqual(len(self._rows("routines-root")), 1)

    def test_concurrent_staff_writes_admit_once(self):
        def write(_):
            return compat.write_staff_note(self.home, "routines-root", "race-k", "report", {"speaker": "laa-cto"})

        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            tips = list(pool.map(write, range(10)))
        self.assertEqual(set(tips), {"routines-root"})
        self.assertEqual(len(self._rows("routines-root")), 1)

    def test_missing_session_raises_value_error(self):
        with self.assertRaisesRegex(ValueError, "Bot Chat no longer exists"):
            compat.write_staff_note(self.home, "no-such-session", "k1", "text", {})

    def test_end_to_end_report_only_staff_delivery_without_ai_turn(self):
        sent = []
        receipt_db = Path(self.temp.name) / "receipts.db"
        ai_turn = Mock(side_effect=AssertionError("AI turn must never run for report-only delivery"))

        def write_note(body, key):
            return delivery.write_group_note(
                self.home, body, key, "laa-cto", for_failure=False,
                chat_of=lambda: "routines-root", notes=compat,
            )

        job = {"id": "cto-check", "name": "CTO Daily", "execution_id": "exec-20261211"}
        receipt = delivery.store_report(
            job, "システム正常です。", "laa-cto",
            write_note=write_note, send=sent.append, receipt_path=receipt_db,
        )
        ai_turn.assert_not_called()
        self.assertEqual(receipt["status"], "shown")
        self.assertEqual(receipt["destination"], "bot-chat:laa-cto")
        self.assertEqual(receipt["session_id"], "routines-root")
        self.assertEqual(len(sent), 1)
        self.assertEqual(len(self._rows("routines-root")), 1)


if __name__ == "__main__":
    unittest.main()
