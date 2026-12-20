"""Nightly backup of everything the app and Nightscout hold (user request 2026-12-20, docs/features.md "Backup").

Each night after BACKUP_HOUR (default 3, local time) and on request:

1. A consistent copy of the live database with VACUUM INTO (no downtime, WAL included), checked with
   PRAGMA integrity_check. The stored analysis results (day_results, summary_results) are dropped from
   the copy: the app recalculates them.
2. A gzip of that copy stays under <data>/backups/ (the newest KEEP_LOCAL), for a quick rollback on the server.
3. With BACKUP_S3_* and BACKUP_AGE_RECIPIENT set: one archive (database, the open Nightscout months,
   Nightscout profiles and food, manifest.json) encrypted with `age` for the public key and uploaded with a
   key that may only write. Closed Nightscout months (ended more than CLOSE_DAYS ago) and every meal-agent
   photo are uploaded once each as their own encrypted file, so the nightly archive stays small (photos
   made it 100 MB, user decision 2026-12-20). Nothing leaves the server unencrypted.

A failed scheduled run is retried every hour up to MAX_ATTEMPTS a day and sends one Pushover message a day.
Restore on a computer that holds the private key: `uv run python -m app.services.backup restore <file> -i <key>`.
"""

from __future__ import annotations

import argparse
import contextlib
import gzip
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess
import tarfile
import tempfile
import threading
import time
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

from app.common import local_zone
from app.i18n import tr
from app.ingestion import nightscout, pushover, s3
from app.store import backups, config
from app.store import db as database

KEEP_LOCAL = 7
KEEP_PRE_MIGRATION = 3
CLOSE_DAYS = 7  # a Nightscout month is final this long after it ended (late corrections)
MAX_ATTEMPTS = 3  # scheduled runs a day
RETRY_MINUTES = 60
CHECK_SECONDS = 600
EMPTY_MONTHS_TO_STOP = 6  # how many empty months end the search for Nightscout's first month
RECALCULATED = ("day_results", "summary_results")
# X25519 (age1 + 58) or hybrid post-quantum (age1pq1…, about 2000 characters, age 1.3+) public keys.
RECIPIENT = re.compile(r"^age1(pq1)?[02-9ac-hj-np-z]{50,}$")

_lock = threading.Lock()


class BackupError(Exception):
    pass


# ---- Configuration ----


def backup_dir() -> Path:
    return database.DB_PATH.parent / "backups"


def recipient() -> str:
    return os.environ.get("BACKUP_AGE_RECIPIENT", "").strip()


def upload_configured() -> bool:
    return s3.is_configured() and bool(recipient())


def schedule_hour() -> int:
    value = os.environ.get("BACKUP_HOUR", "").strip() or "3"
    try:
        hour = int(value)
    except ValueError:
        raise SystemExit(tr("BACKUP_HOUR muss eine ganze Stunde sein")) from None
    if not -1 <= hour <= 23:
        raise SystemExit(tr("BACKUP_HOUR muss zwischen 0 und 23 liegen (-1 schaltet es aus)"))
    return hour


def _local_now() -> datetime:
    _, settings = config.get_settings()
    return datetime.now(local_zone(settings["timezone"]))


# ---- Pieces ----


def snapshot(target: Path) -> dict[str, int]:
    """A consistent copy of the live database at `target`, checked, without recalculable results.
    Returns the row count of every table."""
    target.parent.mkdir(parents=True, exist_ok=True)
    target.unlink(missing_ok=True)
    with database.connect() as db:
        db.execute("VACUUM INTO ?", (str(target),))
    copy = sqlite3.connect(target)
    try:
        tables = [row[0] for row in copy.execute("SELECT name FROM sqlite_master WHERE type='table'")]
        for table in RECALCULATED:
            if table in tables:
                copy.execute(f"DELETE FROM {table}")
        copy.commit()
        copy.execute("VACUUM")
        result = copy.execute("PRAGMA integrity_check").fetchone()[0]
        if result != "ok":
            raise BackupError(tr("Datenbank-Kopie fehlerhaft: {result}", result=str(result)[:200]))
        return {
            table: copy.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
            for table in sorted(tables)
            if not table.startswith("sqlite_")
        }
    finally:
        copy.close()


def _gzip_file(source: Path, target: Path) -> None:
    with source.open("rb") as raw, gzip.open(target, "wb", compresslevel=6) as packed:
        shutil.copyfileobj(raw, packed)


def _prune(pattern: str, keep: int) -> None:
    files = sorted(backup_dir().glob(pattern))
    for old in files[:-keep] if keep else files:
        old.unlink(missing_ok=True)


def encrypt(data: bytes) -> bytes:
    """`data` encrypted with age for BACKUP_AGE_RECIPIENT (only the public key is on the server)."""
    key = recipient()
    if not RECIPIENT.match(key):
        raise BackupError(tr("BACKUP_AGE_RECIPIENT ist kein öffentlicher age-Schlüssel (age1…)"))
    if not shutil.which("age"):
        raise BackupError(tr("Das Programm age fehlt"))
    done = subprocess.run(["age", "--encrypt", "-r", key], input=data, capture_output=True, timeout=600)
    if done.returncode:
        raise BackupError(tr("Verschlüsseln fehlgeschlagen: {error}", error=done.stderr.decode()[:200]))
    return done.stdout


def _upload(key: str, data: bytes) -> int:
    sealed = encrypt(data)
    s3.put(key, sealed)
    backups.mark_uploaded(key, len(sealed))
    return len(sealed)


def _month_start(day: date) -> datetime:
    return datetime(day.year, day.month, 1, tzinfo=UTC)


def _next_month(start: datetime) -> datetime:
    return (start + timedelta(days=32)).replace(day=1)


def _previous_month(start: datetime) -> datetime:
    return (start - timedelta(days=1)).replace(day=1)


def _month_json(start: datetime) -> bytes:
    end = _next_month(start)
    payload = {
        "month": start.strftime("%Y-%m"),
        "entries": nightscout.export_entries(start, end),
        "treatments": nightscout.export_treatments(start, end),
    }
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()


def first_month(now: datetime) -> datetime:
    """Nightscout's earliest month with data, found once by walking back and then remembered."""
    stored = backups.state("nightscout_first_month")
    if stored:
        return datetime.strptime(stored, "%Y-%m").replace(tzinfo=UTC)
    current = _month_start(now.date())
    earliest, cursor, empty = current, current, 0
    while empty < EMPTY_MONTHS_TO_STOP and cursor.year >= 2010:
        if nightscout.has_data(cursor, _next_month(cursor)):
            earliest, empty = cursor, 0
        else:
            empty += 1
        cursor = _previous_month(cursor)
    backups.set_state("nightscout_first_month", earliest.strftime("%Y-%m"))
    return earliest


def months(now: datetime) -> tuple[list[datetime], list[datetime]]:
    """(closed months, open months) from Nightscout's first month to the current one, in UTC."""
    closed, open_ = [], []
    cursor = first_month(now)
    while cursor <= now:
        end = _next_month(cursor)
        (closed if end + timedelta(days=CLOSE_DAYS) <= now else open_).append(cursor)
        cursor = end
    return closed, open_


def upload_closed_months(closed: list[datetime]) -> int:
    """Each closed Nightscout month not yet stored off the server, as its own encrypted file."""
    done = backups.uploaded_keys("nightscout/")
    count = 0
    for start in closed:
        key = f"nightscout/{start:%Y-%m}.json.gz.age"
        if key in done:
            continue
        _upload(key, gzip.compress(_month_json(start), compresslevel=6))
        count += 1
    return count


def upload_photos() -> int:
    """Each meal-agent photo not yet stored off the server, once, as photos/<session>/<n>.jpg.age.
    A photo is never rewritten under its name (app/store/agent.py), so its key is enough."""
    folder = database.DB_PATH.parent / "photos"
    if not folder.is_dir():
        return 0
    done = backups.uploaded_keys("photos/")
    count = 0
    for path in sorted(folder.rglob("*")):
        if not path.is_file():
            continue
        key = f"photos/{path.relative_to(folder).as_posix()}.age"
        if key in done:
            continue
        _upload(key, path.read_bytes())
        count += 1
    return count


def _add(archive: tarfile.TarFile, name: str, data: bytes) -> None:
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mtime = int(time.time())
    archive.addfile(info, io.BytesIO(data))


# ---- A run ----


def run(trigger: str = "manual") -> dict:
    """One backup. Raises BackupError when one is already running."""
    if not _lock.acquire(blocking=False):
        raise BackupError(tr("Ein Backup läuft bereits"))
    run_id = backups.start_run(trigger)
    try:
        result = _run(trigger)
    except Exception as error:  # every failure is recorded and shown; the next round retries
        message = str(error) if isinstance(error, BackupError | s3.S3Error | nightscout.NightscoutError) else ""
        message = message or tr("Unerwarteter Fehler: {error}", error=type(error).__name__)
        backups.finish_run(run_id, ok=False, error=message[:500])
        raise BackupError(message) from None
    finally:
        _lock.release()
    backups.finish_run(
        run_id,
        ok=not result["errors"],
        local_file=result["local_file"],
        uploaded=result.get("uploaded"),
        size=result.get("bytes"),
        error="; ".join(result["errors"])[:500] or None,
    )
    return result


def _run(trigger: str) -> dict:
    now_local = _local_now()
    now = now_local.astimezone(UTC)
    stamp = now_local.strftime("%Y-%m-%d") if trigger == "schedule" else now_local.strftime("%Y-%m-%dT%H%M%S")
    folder = backup_dir()
    folder.mkdir(parents=True, exist_ok=True)
    errors: list[str] = []
    result: dict = {"errors": errors}
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        copy = Path(temp) / "app.sqlite3"
        counts = snapshot(copy)
        local = folder / f"app-{stamp}.sqlite3.gz"
        _gzip_file(copy, local)
        _prune("app-*.sqlite3.gz", KEEP_LOCAL)
        result["local_file"] = local.name
        if not upload_configured():
            return result
        manifest: dict = {
            "created_at": now.isoformat(timespec="seconds"),
            "timezone": str(now_local.tzinfo),
            "commit": os.environ.get("SOURCE_COMMIT", ""),
            "tables": counts,
            "nightscout": {},
        }
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w:gz", compresslevel=6) as archive:
            archive.add(copy, "app.sqlite3")
            try:
                manifest["photos_uploaded_now"] = upload_photos()
            except (s3.S3Error, BackupError, OSError) as error:
                errors.append(tr("Fotos: {error}", error=str(error)))
            if nightscout.is_configured():
                try:
                    closed, open_ = months(now)
                    for start in open_:
                        _add(archive, f"nightscout/{start:%Y-%m}.json", _month_json(start))
                    _add(
                        archive,
                        "nightscout/profile.json",
                        json.dumps(nightscout.export_collection("/api/v1/profile.json")).encode(),
                    )
                    _add(
                        archive,
                        "nightscout/food.json",
                        json.dumps(nightscout.export_collection("/api/v1/food.json")).encode(),
                    )
                    manifest["nightscout"] = {
                        "open_months": [f"{start:%Y-%m}" for start in open_],
                        "closed_months_uploaded_now": upload_closed_months(closed),
                        "closed_months": len(closed),
                    }
                except (nightscout.NightscoutError, s3.S3Error, BackupError) as error:
                    errors.append(tr("Nightscout: {error}", error=str(error)))
                    manifest["nightscout"] = {"error": str(error)}
            _add(archive, "manifest.json", json.dumps(manifest, indent=1).encode())
        data = buffer.getvalue()
        key = f"daily/{stamp}.tar.gz.age" if trigger == "schedule" else f"manual/{stamp}.tar.gz.age"
        result["bytes"] = _upload(key, data)
        result["uploaded"] = key
        if trigger == "schedule" and now_local.day == 1:
            _upload(f"monthly/{now_local:%Y-%m}.tar.gz.age", data)
    return result


def before_migration(version: int) -> None:
    """A local copy before the schema changes. A failure is logged and does not stop the start."""
    try:
        folder = backup_dir()
        stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%S")
        with tempfile.TemporaryDirectory(dir=_ensure(folder)) as temp:
            copy = Path(temp) / "app.sqlite3"
            snapshot(copy)
            _gzip_file(copy, folder / f"pre-migration-v{version:03d}-{stamp}.sqlite3.gz")
        _prune("pre-migration-*.sqlite3.gz", KEEP_PRE_MIGRATION)
    except Exception as error:
        print(tr("Kopie vor der Migration fehlgeschlagen: {error}", error=type(error).__name__), flush=True)


def _ensure(folder: Path) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    return folder


# ---- Schedule ----


def due(now_local: datetime) -> bool:
    """Whether the scheduled backup should run now: past BACKUP_HOUR, none succeeded today, fewer than
    MAX_ATTEMPTS today and the last failure at least RETRY_MINUTES ago."""
    hour = schedule_hour()
    if hour < 0 or now_local.hour < hour:
        return False
    today = now_local.date()
    zone = now_local.tzinfo
    attempts = 0
    for item in backups.runs(limit=MAX_ATTEMPTS + 5):
        started = datetime.fromisoformat(item["started_at"]).astimezone(zone)
        if started.date() != today or item["trigger"] != "schedule":
            continue
        if item["ok"]:
            return False
        attempts += 1
        if now_local - started < timedelta(minutes=RETRY_MINUTES):
            return False
    return attempts < MAX_ATTEMPTS


def _alert(error: str, today: date) -> None:
    if backups.state("alert_day") == today.isoformat() or not pushover.is_configured():
        return
    try:
        pushover.send(tr("Backup fehlgeschlagen"), error, priority=0)
        backups.set_state("alert_day", today.isoformat())
    except pushover.PushoverError as failure:
        print(tr("Benachrichtigung fehlgeschlagen: {error}", error=str(failure)), flush=True)


def check() -> dict | None:
    """One look at the schedule; runs the backup when due. Returns the result of a run, if any."""
    now_local = _local_now()
    if not due(now_local):
        return None
    try:
        result = run("schedule")
    except BackupError as error:
        _alert(str(error), now_local.date())
        return {"error": str(error)}
    if result["errors"]:
        _alert("; ".join(result["errors"]), now_local.date())
    return result


def _loop() -> None:
    while True:
        try:
            result = check()
            if result and result.get("error"):
                print(tr("Backup fehlgeschlagen: {error}", error=result["error"]), flush=True)
        except Exception as error:  # keep the job alive
            print(tr("Backup fehlgeschlagen: {error}", error=type(error).__name__), flush=True)
        time.sleep(CHECK_SECONDS)


def start() -> threading.Thread | None:
    if schedule_hour() < 0:
        return None
    thread = threading.Thread(target=_loop, name="backup", daemon=True)
    thread.start()
    return thread


# ---- API ----


def _run_view(item: dict | None) -> dict | None:
    if not item:
        return None
    return {
        "started_at": item["started_at"],
        "finished_at": item["finished_at"],
        "ok": bool(item["ok"]),
        "trigger": item["trigger"],
        "uploaded": item["uploaded"],
        "bytes": item["bytes"],
        "error": item["error"],
    }


def view(params: dict | None = None) -> dict:
    """GET /api/backup: setup, the last successful and the last run, local copies."""
    folder = backup_dir()
    local = sorted(folder.glob("app-*.sqlite3.gz"), reverse=True) if folder.is_dir() else []
    return {
        "upload": upload_configured(),
        "storage_missing": not s3.is_configured(),
        "key_missing": not recipient(),
        "hour": schedule_hour(),
        "running": _lock.locked(),
        "last_ok": _run_view(backups.last_run(ok_only=True)),
        "last": _run_view(backups.last_run()),
        "local": [{"name": path.name, "bytes": path.stat().st_size} for path in local],
        "nightscout_months": len(backups.uploaded_keys("nightscout/")),
    }


def run_request(payload: dict) -> dict:
    """POST /api/backup: one backup in the background; the page reloads the view."""
    if _lock.locked():
        raise ValueError(tr("Ein Backup läuft bereits"))

    def work() -> None:
        with contextlib.suppress(BackupError):  # recorded in backup_runs, shown by the view
            run("manual")

    threading.Thread(target=work, name="backup-manual", daemon=True).start()
    time.sleep(0.2)
    return view()


# ---- Restore (on a computer with the private key) ----


def restore(archive: Path, identity: Path, target: Path) -> dict:
    """Decrypt `archive` with the age identity into `target` and check what it holds."""
    if not shutil.which("age"):
        raise BackupError(tr("Das Programm age fehlt"))
    target.mkdir(parents=True, exist_ok=True)
    if archive.is_dir():
        # A downloaded photos/ folder: every file decrypted to the same place under target.
        files = sorted(path for path in archive.rglob("*.age") if path.is_file())
        for path in files:
            out = target / path.relative_to(archive).with_suffix("")
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(_decrypt(path, identity))
        return {"folder": str(target), "files": len(files)}
    if archive.name.endswith(".jpg.age"):
        out = target / archive.name.removesuffix(".age")
        out.write_bytes(_decrypt(archive, identity))
        return {"file": str(out)}
    data = _decrypt(archive, identity)
    name = archive.name.removesuffix(".age")
    if name.endswith(".json.gz"):
        out = target / name.removesuffix(".gz")
        out.write_bytes(gzip.decompress(data))
        payload = json.loads(out.read_bytes())
        return {"file": str(out), "entries": len(payload["entries"]), "treatments": len(payload["treatments"])}
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        tar.extractall(target, filter="data")
    copy = sqlite3.connect(target / "app.sqlite3")
    try:
        check = copy.execute("PRAGMA integrity_check").fetchone()[0]
    finally:
        copy.close()
    if check != "ok":
        raise BackupError(tr("Datenbank-Kopie fehlerhaft: {result}", result=str(check)[:200]))
    manifest = json.loads((target / "manifest.json").read_text())
    return {"folder": str(target), "integrity": check, "manifest": manifest}


def _decrypt(path: Path, identity: Path) -> bytes:
    done = subprocess.run(["age", "--decrypt", "-i", str(identity), str(path)], capture_output=True)
    if done.returncode:
        raise BackupError(tr("Entschlüsseln fehlgeschlagen: {error}", error=done.stderr.decode()[:200]))
    return done.stdout


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(prog="python -m app.services.backup")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("run", help="one backup now (on the server)")
    restore_cmd = commands.add_parser("restore", help="decrypt and check a backup file")
    restore_cmd.add_argument("archive", type=Path)
    restore_cmd.add_argument("-i", "--identity", type=Path, required=True, help="age private key file")
    restore_cmd.add_argument("--to", type=Path, default=Path("restored"))
    args = parser.parse_args(argv)
    if args.command == "run":
        database.init()
        print(json.dumps(run("cli"), indent=1))
    else:
        print(json.dumps(restore(args.archive, args.identity, args.to), indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main()
