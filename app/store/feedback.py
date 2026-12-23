"""Marks the user sets in the iPhone app: a moment worth a look (a bug, a dose situation), with an optional note,
a screenshot and the context the app and the server saw. Local only, never in Nightscout or on GitHub."""

from __future__ import annotations

import json
from datetime import UTC, datetime
from pathlib import Path

from app.store import db as database
from app.store.db import connect


def screenshot_dir() -> Path:
    return database.DB_PATH.parent / "marks"


def screenshot_path(mark_id: str) -> Path:
    return screenshot_dir() / f"{mark_id}.jpg"


def save_mark(mark: dict, screenshot: bytes | None) -> bool:
    """Stores a new mark; False when its id is stored already (the app sent it again after a lost answer)."""
    if screenshot:
        screenshot_dir().mkdir(parents=True, exist_ok=True)
        screenshot_path(mark["id"]).write_bytes(screenshot)
    with connect() as db:
        cursor = db.execute(
            "INSERT INTO feedback_marks(id,at,received_at,payload,screenshot) VALUES(?,?,?,?,?) "
            "ON CONFLICT(id) DO NOTHING",
            (
                mark["id"],
                mark["at"].astimezone(UTC).isoformat(),
                datetime.now(UTC).isoformat(),
                json.dumps({key: value for key, value in mark.items() if key not in ("id", "at")}),
                int(bool(screenshot)),
            ),
        )
    return cursor.rowcount == 1


def set_context(mark_id: str, context: dict) -> None:
    with connect() as db:
        db.execute("UPDATE feedback_marks SET server_context=? WHERE id=?", (json.dumps(context), mark_id))


def set_trigger(mark_id: str, result: dict) -> None:
    with connect() as db:
        db.execute("UPDATE feedback_marks SET trigger=? WHERE id=?", (json.dumps(result), mark_id))


def _row(row) -> dict:
    return {
        "id": row["id"],
        "at": datetime.fromisoformat(row["at"]),
        "received_at": row["received_at"],
        "screenshot": bool(row["screenshot"]),
        **json.loads(row["payload"]),
        "server_context": json.loads(row["server_context"]) if row["server_context"] else None,
        "trigger": json.loads(row["trigger"]) if row["trigger"] else None,
    }


def mark(mark_id: str) -> dict | None:
    with connect() as db:
        row = db.execute("SELECT * FROM feedback_marks WHERE id=?", (mark_id,)).fetchone()
    return _row(row) if row else None


def marks_between(start: datetime, end: datetime) -> list[dict]:
    """Marks set in [start, end), newest first."""
    with connect() as db:
        rows = db.execute(
            "SELECT * FROM feedback_marks WHERE at>=? AND at<? ORDER BY at DESC",
            (start.astimezone(UTC).isoformat(), end.astimezone(UTC).isoformat()),
        ).fetchall()
    return [_row(row) for row in rows]
