"""What the dose help recommended at the moment an entry was saved, beside what was saved (services/entry.py).
Kept only here, never in Nightscout; no calculation reads it. It lets an analysis compare the user's own
choices with what the model said then, instead of replaying today's model on old days."""

from __future__ import annotations

import json
from datetime import UTC, datetime

from app.store.db import connect


def save(event_id: str, at: datetime, record: dict) -> None:
    """Stores the record of a newly saved entry. A resent entry keeps the record of its first save: by then the
    entry itself already counts in the dose help, so a second recommendation would no longer be the one shown."""
    with connect() as db:
        db.execute(
            "INSERT OR IGNORE INTO dose_records(event_id,at,recorded_at,payload) VALUES(?,?,?,?)",
            (event_id, at.astimezone(UTC).isoformat(), datetime.now(UTC).isoformat(), json.dumps(record, default=str)),
        )


def delete(event_id: str) -> None:
    """An entry undone or deleted takes its record along: it was never injected (user report 2026-12-26)."""
    with connect() as db:
        db.execute("DELETE FROM dose_records WHERE event_id=?", (event_id,))


def between(start: datetime, end: datetime) -> list[dict]:
    """Records of entries timed in [start, end), oldest first."""
    with connect() as db:
        rows = db.execute(
            "SELECT event_id,at,recorded_at,payload FROM dose_records WHERE at>=? AND at<? ORDER BY at",
            (start.astimezone(UTC).isoformat(), end.astimezone(UTC).isoformat()),
        ).fetchall()
    return [
        {
            "event_id": row["event_id"],
            "at": datetime.fromisoformat(row["at"]),
            "recorded_at": datetime.fromisoformat(row["recorded_at"]),
            **json.loads(row["payload"]),
        }
        for row in rows
    ]
