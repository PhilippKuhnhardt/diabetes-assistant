"""Workouts from Apple Health that the iPhone app sends. Kept only here, never in Nightscout; no calculation reads them."""

from __future__ import annotations

import json
from datetime import UTC, datetime

from app.store.db import connect


def save_workouts(workouts: list[dict], deleted: list[str]) -> None:
    """Stores or replaces workouts by their Apple Health id and drops the ones deleted in Apple Health."""
    now = datetime.now(UTC).isoformat()
    with connect() as db:
        db.executemany(
            "INSERT INTO health_workouts(id,start_at,end_at,payload,received_at) VALUES(?,?,?,?,?) "
            "ON CONFLICT(id) DO UPDATE SET start_at=excluded.start_at,end_at=excluded.end_at,"
            "payload=excluded.payload,received_at=excluded.received_at",
            [
                (
                    item["id"],
                    item["start"].astimezone(UTC).isoformat(),
                    item["end"].astimezone(UTC).isoformat(),
                    json.dumps({key: value for key, value in item.items() if key not in ("id", "start", "end")}),
                    now,
                )
                for item in workouts
            ],
        )
        db.executemany("DELETE FROM health_workouts WHERE id=?", [(item,) for item in deleted])


def workouts_between(start: datetime, end: datetime) -> list[dict]:
    """Workouts starting in [start, end), oldest first."""
    with connect() as db:
        rows = db.execute(
            "SELECT id,start_at,end_at,payload,received_at FROM health_workouts WHERE start_at>=? AND start_at<? "
            "ORDER BY start_at",
            (start.astimezone(UTC).isoformat(), end.astimezone(UTC).isoformat()),
        ).fetchall()
    return [
        {
            "id": row["id"],
            "start": datetime.fromisoformat(row["start_at"]),
            "end": datetime.fromisoformat(row["end_at"]),
            "received_at": row["received_at"],
            **json.loads(row["payload"]),
        }
        for row in rows
    ]


def workout_count() -> int:
    with connect() as db:
        return db.execute("SELECT COUNT(*) FROM health_workouts").fetchone()[0]
