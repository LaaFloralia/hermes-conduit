"""Report-only Bot Chat writes across Hermes persistence and legacy SessionDB.

Use Hermes' transaction, turn-lease fence and message serializer. Never
invoke a gateway turn or spawn a chat process.
"""
from __future__ import annotations

import inspect
from pathlib import Path
from typing import Any


def _persistence_supported() -> bool:
    try:
        import persistence_assembly as assembly
        from persistence.conversation.lineage import LineageRepository
        from persistence.conversation.messages import MessageRepository
        from persistence.conversation.sessions import SessionRepository
    except (ImportError, AttributeError):
        return False
    return (
        all(callable(getattr(assembly, name, None))
            for name in ("open_persistence", "open_persistence_reader", "profile_scope", "store_exists"))
        and callable(getattr(MessageRepository, "append_completion_note", None))
        and callable(getattr(LineageRepository, "tip", None))
        and callable(getattr(SessionRepository, "get_by_title", None))
    )


def _legacy_supported() -> bool:
    try:
        from hermes_state import SessionDB
        methods = ("_execute_write", "_compression_tip_on", "_check_transcript_write_guards",
                   "_insert_message_rows", "_bump_session_counters", "_decode_content",
                   "get_session_by_title", "get_compression_tip")
        return (all(callable(getattr(SessionDB, name, None)) for name in methods)
                and "reject_active_turn_lease" in inspect.signature(
                    SessionDB._check_transcript_write_guards).parameters)
    except (ImportError, AttributeError, TypeError, ValueError):
        return False


def supported() -> bool:
    return _persistence_supported() or _legacy_supported()


def bot_chat_tip(home: Path) -> str | None:
    home = Path(home)
    if _persistence_supported():
        from persistence_assembly import open_persistence_reader, profile_scope, store_exists
        if not store_exists(profile_scope(home=home)):
            return None
        with open_persistence_reader(home) as store:
            row = store.sessions.get_by_title("Bot Chat")
            return str(store.lineage.tip(row.session_id)) if row else None
    from hermes_state import SessionDB
    if not (home / "state.db").is_file():
        return None
    db = SessionDB(db_path=home / "state.db", read_only=True)
    try:
        row = db.get_session_by_title("Bot Chat")
        return db.get_compression_tip(row["id"]) if row else None
    finally:
        db.close()


def _find_legacy_staff_note_id(store: Any, session_id: Any, key: str) -> int:
    """Resolve the row id of a pre-upgrade staff note matched by platform_message_id."""
    try:
        from persistence.conversation.messages import TranscriptRead, TranscriptView
        rows = store.messages.read_transcript(session_id, TranscriptRead(view=TranscriptView.ALL))
    except Exception:  # noqa: BLE001
        return 0
    for row in rows:
        wire = row.as_wire_row() if hasattr(row, "as_wire_row") else {}
        pmid = getattr(row, "platform_message_id", None) or getattr(row, "message_id", None) or wire.get("platform_message_id")
        if pmid == key:
            row_id = getattr(row, "row_id", None) or wire.get("id")
            if row_id is not None:
                return int(row_id)
    return 0


def _write_persistence_note(store: Any, session_id: str, key: str, text: str, metadata: dict,
                            *, routine: bool = False) -> tuple[int, str]:
    """Append once via Hermes' persistence interface, following compression rotation."""
    if not key:
        raise ValueError("A stable cron execution key is required")
    from persistence.core.errors import CompressionClosed, NotFound

    target = str(session_id)
    note_meta = {**metadata, "conduit_cron_delivery_id": key}
    for _ in range(4):
        tip = str(store.lineage.tip(target))
        if store.sessions.get(tip) is None:
            raise ValueError("Bot Chat no longer exists")
        if routine:
            has_pmid = getattr(store.messages, "has_platform_message_id", None)
            if callable(has_pmid):
                lineage_ids = store.lineage.lineage(tip) or (tip,)
                for sid in lineage_ids:
                    if has_pmid(sid, key):
                        return _find_legacy_staff_note_id(store, sid, key), tip
        try:
            msg_id = int(store.messages.append_completion_note(
                tip, key, text, "internal_notification", note_meta
            ))
            return msg_id, tip
        except CompressionClosed as exc:
            next_tip = str(getattr(exc, "tip", "") or "")
            if not next_tip or next_tip == tip:
                raise
            target = next_tip
        except NotFound as exc:
            raise ValueError("Bot Chat no longer exists") from exc
    raise RuntimeError(f"Compression rotated repeatedly while writing cron note to {session_id!r}")


def write_note(db: Any, session_id: str, key: str, text: str, metadata: dict) -> int:
    """Use Hermes' native writer when present, otherwise its guarded state adapter."""
    append = getattr(db, "append_completion_note", None)
    if callable(append):
        return append(session_id, key, text, "internal_notification", metadata)
    messages = getattr(db, "messages", None)
    if callable(getattr(messages, "append_completion_note", None)):
        msg_id, _ = _write_persistence_note(db, session_id, key, text, metadata, routine=False)
        return msg_id
    return _write_legacy(db, session_id, key, text, metadata)


def write_staff_note(home: Path, session_id: str, key: str, text: str, metadata: dict) -> str:
    """Preserve existing staff-note IDs and content on retry, even after compression."""
    if _persistence_supported():
        from persistence_assembly import open_persistence, profile_scope

        with open_persistence(profile_scope(home=Path(home))) as store:
            _, tip = _write_persistence_note(store, session_id, key, text, metadata, routine=True)
            return tip
    if not _legacy_supported():
        raise ValueError("Report-only storage unavailable; no AI turn")
    from hermes_state import SessionDB

    db = SessionDB(db_path=Path(home) / "state.db")
    try:
        _write_legacy(db, session_id, key, text, metadata, routine=True)
        return db.get_compression_tip(session_id)
    finally:
        db.close()


def _write_legacy(db: Any, session_id: str, key: str, text: str, metadata: dict, *, routine: bool = False) -> int:
    if not _legacy_supported():
        raise ValueError("Report-only storage unavailable; no AI turn")
    return append_note(db, session_id, key, text, metadata, routine=routine)


def append_note(db: Any, session_id: str, key: str, text: str, metadata: dict, *, routine: bool = False) -> int:
    """Idempotent across compression and concurrent processes in one transaction."""
    if not key:
        raise ValueError("A stable cron execution key is required")
    messages = getattr(db, "messages", None)
    if callable(getattr(messages, "append_completion_note", None)):
        msg_id, _ = _write_persistence_note(db, session_id, key, text, metadata, routine=routine)
        return msg_id

    def write(conn):
        # Resolve again under the writer lock: rotation cannot race the insert.
        tip = db._compression_tip_on(conn, session_id)
        if conn.execute("SELECT 1 FROM sessions WHERE id = ?", (tip,)).fetchone() is None:
            raise ValueError("Bot Chat no longer exists")
        # Include inactive rows and compression ancestors: a compacted note
        # must not be presented again. Like append_delegation_delivery.
        row = conn.execute(
            """WITH RECURSIVE lineage(id) AS (
                SELECT ? UNION
                SELECT s.parent_session_id FROM sessions s JOIN lineage l ON s.id = l.id
                JOIN sessions p ON p.id = s.parent_session_id WHERE p.end_reason = 'compression'
            ) SELECT m.id, m.content FROM messages m JOIN lineage l ON m.session_id = l.id
            WHERE m.display_kind = 'internal_notification' AND (
                json_extract(m.display_metadata, '$.conduit_cron_delivery_id') = ?
                OR (? AND m.platform_message_id = ?)
            ) LIMIT 1""", (tip, key, routine, key)).fetchone()
        if row is not None:
            # A staff repeat/recovery notice has composed text on its first
            # delivery. A retry must keep that note, not replace it with raw output.
            if not routine and db._decode_content(row[1]) != text:
                raise ValueError("Cron delivery id already belongs to a different payload")
            return int(row[0])
        db._check_transcript_write_guards(conn, tip, None, reject_active_turn_lease=True)
        message = {"role": "user", "content": text, "display_kind": "internal_notification",
                   "display_metadata": {**metadata, "conduit_cron_delivery_id": key}}
        if routine:
            message["platform_message_id"] = key
        inserted, calls = db._insert_message_rows(conn, tip, [message])
        db._bump_session_counters(conn, tip, inserted, calls, unit=True)
        return int(message["_row_id"])

    # The caller owns the overall wait budget; no AI fallback on contention.
    return db._execute_write(write, patience_s=1.0)
