"""The backup's own records: runs, Nightscout months stored off the server, small state."""

from __future__ import annotations

from datetime import UTC, datetime

from app.store.db import connect, inserted_id


def now_iso() -> str:
    return datetime.now(UTC).isoformat(timespec="seconds")


def start_run(trigger: str) -> int:
    with connect() as db:
        return inserted_id(db.execute("INSERT INTO backup_runs(started_at,trigger) VALUES(?,?)", (now_iso(), trigger)))


def finish_run(
    run_id: int,
    *,
    ok: bool,
    local_file: str | None = None,
    uploaded: str | None = None,
    size: int | None = None,
    error: str | None = None,
) -> None:
    with connect() as db:
        db.execute(
            "UPDATE backup_runs SET finished_at=?,ok=?,local_file=?,uploaded=?,bytes=?,error=? WHERE id=?",
            (now_iso(), int(ok), local_file, uploaded, size, error, run_id),
        )


def last_run(ok_only: bool = False) -> dict | None:
    where = "WHERE ok=1" if ok_only else "WHERE finished_at IS NOT NULL"
    with connect() as db:
        row = db.execute(f"SELECT * FROM backup_runs {where} ORDER BY id DESC LIMIT 1").fetchone()
    return dict(row) if row else None


def runs(limit: int = 10) -> list[dict]:
    with connect() as db:
        return [dict(row) for row in db.execute("SELECT * FROM backup_runs ORDER BY id DESC LIMIT ?", (limit,))]


def uploaded_keys(prefix: str) -> set[str]:
    with connect() as db:
        return {row["key"] for row in db.execute("SELECT key FROM backup_uploads WHERE key LIKE ?", (prefix + "%",))}


def mark_uploaded(key: str, size: int) -> None:
    with connect() as db:
        db.execute(
            "INSERT INTO backup_uploads(key,uploaded_at,bytes) VALUES(?,?,?) "
            "ON CONFLICT(key) DO UPDATE SET uploaded_at=excluded.uploaded_at,bytes=excluded.bytes",
            (key, now_iso(), size),
        )


def state(key: str) -> str | None:
    with connect() as db:
        row = db.execute("SELECT value FROM backup_state WHERE key=?", (key,)).fetchone()
    return row["value"] if row else None


def set_state(key: str, value: str) -> None:
    with connect() as db:
        db.execute(
            "INSERT INTO backup_state(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            (key, value),
        )
