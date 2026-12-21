"""Dishes cooked ahead: the pot's estimate, its portions or weight and what was eaten from it. Local only."""

from __future__ import annotations

import json
import sqlite3
from datetime import UTC, datetime

from app.store.db import connect


def _now() -> str:
    return datetime.now(UTC).isoformat()


def _row(row: sqlite3.Row) -> dict:
    return {**dict(row), "estimate": json.loads(row["estimate"]), "eaten": json.loads(row["eaten"])}


def create(
    prepared_id: str, name: str, session_id: str, estimate: dict, portions: float, weight_g: float | None
) -> None:
    now = _now()
    with connect() as db:
        db.execute(
            "INSERT INTO prepared_dishes(id,created_at,updated_at,name,session_id,estimate,portions,weight_g) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (prepared_id, now, now, name, session_id, json.dumps(estimate, ensure_ascii=False), portions, weight_g),
        )


def get(prepared_id: str) -> dict | None:
    with connect() as db:
        row = db.execute("SELECT * FROM prepared_dishes WHERE id=?", (prepared_id,)).fetchone()
    return _row(row) if row is not None else None


def open_since(start: datetime) -> list[dict]:
    """Dishes not marked as finished, cooked at or after `start`, newest first."""
    with connect() as db:
        rows = db.execute(
            "SELECT * FROM prepared_dishes WHERE done_at IS NULL AND created_at>=? ORDER BY created_at DESC",
            (start.astimezone(UTC).isoformat(),),
        ).fetchall()
    return [_row(row) for row in rows]


def set_eaten(prepared_id: str, eaten: list[dict], done: bool) -> None:
    now = _now()
    with connect() as db:
        db.execute(
            "UPDATE prepared_dishes SET eaten=?,updated_at=?,done_at=CASE WHEN ? THEN COALESCE(done_at,?) "
            "ELSE done_at END WHERE id=?",
            (json.dumps(eaten), now, done, now, prepared_id),
        )


def finish(prepared_id: str) -> None:
    now = _now()
    with connect() as db:
        db.execute(
            "UPDATE prepared_dishes SET done_at=COALESCE(done_at,?),updated_at=? WHERE id=?",
            (now, now, prepared_id),
        )
