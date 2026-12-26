"""Event ids of entries the app deleted: an undo, a deletion in the diary or by the MCP tools.

A deletion can reach the app before Nightscout serves the entry it deletes, or Nightscout can fail while it is
deleted. Without a record the next read of Nightscout brings such an entry back (a basal dose is even adopted
again as a local dose), so the undo looked done and was not (2026-12-25, 01:41). The sync drops and deletes every
Nightscout copy of an id kept here (app/ingestion/sync.py). Kept for good: the table stays small, and a copy
that turns up late is still caught.
"""

from __future__ import annotations

from datetime import UTC, datetime

from app.store.db import connect


def remember(event_id: str) -> None:
    with connect() as db:
        db.execute(
            "INSERT OR IGNORE INTO undone_events(event_id,deleted_at) VALUES(?,?)",
            (event_id, datetime.now(UTC).isoformat()),
        )


def event_ids() -> set[str]:
    with connect() as db:
        return {row["event_id"] for row in db.execute("SELECT event_id FROM undone_events")}
