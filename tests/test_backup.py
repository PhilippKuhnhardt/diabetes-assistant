"""The nightly backup (app/services/backup.py) and its S3 upload (app/ingestion/s3.py), synthetic data only."""

from __future__ import annotations

import base64
import gzip
import hashlib
import os
import shutil
import sqlite3
import subprocess
import tempfile
import threading
import unittest
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, ClassVar
from unittest import mock
from zoneinfo import ZoneInfo

from app.ingestion import nightscout, s3
from app.services import backup
from app.store import backups
from app.store import db as database

BERLIN = ZoneInfo("Europe/Berlin")


class FakeS3(BaseHTTPRequestHandler):
    stored: ClassVar[dict[str, bytes]] = {}
    refuse = False

    def do_PUT(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        md5 = base64.b64encode(hashlib.md5(body).digest()).decode()
        signed = (self.headers.get("Authorization") or "").startswith("AWS4-HMAC-SHA256 Credential=KEY/")
        if FakeS3.refuse or self.headers.get("Content-MD5") != md5 or not signed:
            self.send_response(403)
            self.end_headers()
            self.wfile.write(b"<Error><Code>AccessDenied</Code></Error>")
            return
        FakeS3.stored[self.path] = body
        self.send_response(200)
        self.end_headers()

    def log_message(self, format: str, *args: Any) -> None:
        pass


class SignatureTest(unittest.TestCase):
    def test_signature_matches_the_aws_get_vanilla_example(self):
        header = s3.signature(
            method="GET",
            path="/",
            query="",
            headers={"Host": "example.amazonaws.com", "X-Amz-Date": "20150830T123600Z"},
            payload_hash=hashlib.sha256(b"").hexdigest(),
            amz_date="20150830T123600Z",
            region_name="us-east-1",
            key_id="AKIDEXAMPLE",
            secret="wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            service="service",
        )
        self.assertTrue(header.endswith("Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"))

    def test_region_comes_from_the_b2_host(self):
        with mock.patch.dict(os.environ, {"BACKUP_S3_REGION": ""}):
            self.assertEqual(s3.region("s3.eu-central-003.backblazeb2.com"), "eu-central-003")
            self.assertEqual(s3.region("fsn1.your-objectstorage.com"), "fsn1")
            self.assertEqual(s3.region("storage.example"), "us-east-1")


class Base(unittest.TestCase):
    def setUp(self):
        self.old_db = database.DB_PATH
        self.temp = tempfile.TemporaryDirectory()
        database.DB_PATH = Path(self.temp.name) / "data" / "app.sqlite3"
        database.init()
        self.env = mock.patch.dict(
            os.environ,
            dict.fromkeys(("BACKUP_S3_ENDPOINT", "BACKUP_S3_BUCKET", "BACKUP_AGE_RECIPIENT", "BACKUP_HOUR"), ""),
        )
        self.env.start()

    def tearDown(self):
        self.env.stop()
        database.DB_PATH = self.old_db
        self.temp.cleanup()

    def add_result(self):
        with database.connect() as db:
            db.execute("INSERT INTO day_results(day,fingerprint,payload,computed_at) VALUES('2026-12-01','f','{}','x')")
            db.execute("INSERT INTO dishes(name,created_at) VALUES('Testgericht','x')")


class BackupTest(Base):
    def test_snapshot_is_checked_and_drops_recalculated_results(self):
        self.add_result()
        target = Path(self.temp.name) / "copy.sqlite3"
        counts = backup.snapshot(target)
        self.assertEqual(counts["day_results"], 0)
        self.assertEqual(counts["dishes"], 1)
        with database.connect() as db:  # the live database keeps its results
            self.assertEqual(db.execute("SELECT COUNT(*) FROM day_results").fetchone()[0], 1)

    def test_without_storage_only_a_local_copy_is_kept_and_old_ones_pruned(self):
        folder = backup.backup_dir()
        folder.mkdir(parents=True)
        for day in range(1, 10):
            (folder / f"app-2026-11-{day:02d}.sqlite3.gz").write_bytes(b"old")
        result = backup.run("manual")
        self.assertEqual(result["errors"], [])
        self.assertNotIn("uploaded", result)
        local = sorted(path.name for path in folder.glob("app-*.sqlite3.gz"))
        self.assertEqual(len(local), backup.KEEP_LOCAL)
        self.assertIn(result["local_file"], local)
        with gzip.open(folder / result["local_file"]) as packed:
            self.assertTrue(packed.read(16).startswith(b"SQLite format 3"))
        self.assertTrue(backup.view()["last_ok"]["ok"])

    def test_a_migration_keeps_a_copy_of_the_older_database(self):
        with database.connect() as db:
            db.execute(f"PRAGMA user_version={len(database.MIGRATIONS) - 1}")
        database.init()
        self.assertEqual(len(list(backup.backup_dir().glob("pre-migration-v*.sqlite3.gz"))), 1)

    def test_schedule_runs_once_a_day_after_the_hour_and_retries_failures(self):
        os.environ["BACKUP_HOUR"] = "3"
        night = datetime(2026, 12, 20, 2, 30, tzinfo=BERLIN)
        self.assertFalse(backup.due(night))
        morning = night.replace(hour=3, minute=10)
        self.assertTrue(backup.due(morning))
        with mock.patch.object(backups, "runs", return_value=[self.run_row(morning, ok=False)]):
            self.assertFalse(backup.due(morning + timedelta(minutes=30)))
            self.assertTrue(backup.due(morning + timedelta(minutes=70)))
        with mock.patch.object(backups, "runs", return_value=[self.run_row(morning, ok=True)]):
            self.assertFalse(backup.due(morning + timedelta(hours=5)))
        three = [self.run_row(morning + timedelta(hours=hour), ok=False) for hour in range(3)]
        with mock.patch.object(backups, "runs", return_value=three):
            self.assertFalse(backup.due(morning + timedelta(hours=6)))
        os.environ["BACKUP_HOUR"] = "-1"
        self.assertFalse(backup.due(morning))

    @staticmethod
    def run_row(at: datetime, ok: bool) -> dict[str, Any]:
        return {"started_at": at.astimezone(UTC).isoformat(), "trigger": "schedule", "ok": int(ok)}


@unittest.skipUnless(shutil.which("age") and shutil.which("age-keygen"), "the age program is not installed")
class UploadTest(Base):
    def setUp(self):
        super().setUp()
        key = Path(self.temp.name) / "key.txt"
        subprocess.run(["age-keygen", "-o", str(key)], check=True, capture_output=True)
        public = next(line for line in key.read_text().splitlines() if line.startswith("# public key: "))
        self.identity = key
        FakeS3.stored = {}
        FakeS3.refuse = False
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), FakeS3)
        threading.Thread(target=self.server.serve_forever, args=(0.01,), daemon=True).start()
        os.environ.update(
            {
                "BACKUP_S3_ENDPOINT": f"http://127.0.0.1:{self.server.server_address[1]}",
                "BACKUP_S3_BUCKET": "bucket",
                "BACKUP_S3_KEY_ID": "KEY",
                "BACKUP_S3_SECRET": "SECRET",
                "BACKUP_S3_PREFIX": "da/",
                "BACKUP_AGE_RECIPIENT": public.removeprefix("# public key: "),
            }
        )
        photos = database.DB_PATH.parent / "photos" / "session"
        photos.mkdir(parents=True)
        (photos / "0.jpg").write_bytes(b"jpeg")
        self.month = datetime.now(UTC).replace(day=1, hour=0, minute=0, second=0, microsecond=0)
        first = backup._previous_month(backup._previous_month(self.month))
        patches = [
            mock.patch.object(nightscout, "is_configured", return_value=True),
            mock.patch.object(nightscout, "has_data", side_effect=lambda start, end: start >= first),
            mock.patch.object(
                nightscout, "export_entries", side_effect=lambda start, end: [{"sgv": 100, "date": start.timestamp()}]
            ),
            mock.patch.object(nightscout, "export_treatments", return_value=[{"carbs": 30}]),
            mock.patch.object(nightscout, "export_collection", return_value=[{"defaultProfile": "Default"}]),
        ]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        super().tearDown()

    def test_everything_is_uploaded_encrypted_and_restores(self):
        self.add_result()
        result = backup.run("manual")
        self.assertEqual(result["errors"], [])
        keys = sorted(FakeS3.stored)
        archive_key = f"/bucket/da/{result['uploaded']}"
        self.assertIn(archive_key, keys)
        # The month before last is closed and stored once by itself; this month rides in the archive.
        closed = [key for key in keys if "/nightscout/" in key]
        self.assertGreaterEqual(len(closed), 1)
        for body in FakeS3.stored.values():
            self.assertTrue(body.startswith(b"age-encryption.org/v1"))
            self.assertNotIn(b"Testgericht", body)
        archive = Path(self.temp.name) / "backup.tar.gz.age"
        archive.write_bytes(FakeS3.stored[archive_key])
        restored = backup.restore(archive, self.identity, Path(self.temp.name) / "restored")
        self.assertEqual(restored["integrity"], "ok")
        manifest = restored["manifest"]
        self.assertEqual(manifest["tables"]["dishes"], 1)
        self.assertIn(f"{self.month:%Y-%m}", manifest["nightscout"]["open_months"])
        folder = Path(restored["folder"])
        self.assertFalse((folder / "photos").exists())  # photos go up one by one, not in the archive
        self.assertEqual(manifest["photos_uploaded_now"], 1)
        download = Path(self.temp.name) / "download" / "photos"
        for key, body in FakeS3.stored.items():
            if "/da/photos/" in key:
                local = download / key.split("/da/photos/", 1)[1]
                local.parent.mkdir(parents=True, exist_ok=True)
                local.write_bytes(body)
        photos = backup.restore(download, self.identity, Path(self.temp.name) / "photos")
        self.assertEqual(photos["files"], 1)
        self.assertEqual((Path(self.temp.name) / "photos" / "session" / "0.jpg").read_bytes(), b"jpeg")
        with sqlite3.connect(folder / "app.sqlite3") as copy:
            self.assertEqual(copy.execute("SELECT name FROM dishes").fetchone()[0], "Testgericht")
        month_file = Path(self.temp.name) / Path(closed[0]).name
        month_file.write_bytes(FakeS3.stored[closed[0]])
        self.assertEqual(backup.restore(month_file, self.identity, Path(self.temp.name) / "m")["treatments"], 1)
        # A second run uploads neither the closed months nor the photo again.
        before = len(closed)
        self.assertEqual(backup.run("manual")["errors"], [])
        self.assertEqual(len([key for key in FakeS3.stored if "/nightscout/" in key]), before)
        self.assertEqual(len([key for key in FakeS3.stored if "/photos/" in key]), 1)

    def test_a_refused_upload_fails_the_run_and_alerts_once_a_day(self):
        FakeS3.refuse = True
        os.environ["BACKUP_HOUR"] = "0"
        with (
            mock.patch.object(backup.pushover, "is_configured", return_value=True),
            mock.patch.object(backup.pushover, "send") as send,
        ):
            first = backup.check()
            assert first is not None
            self.assertIn("403", first["error"])
            with mock.patch.object(backup, "due", return_value=True):
                backup.check()
        self.assertEqual(send.call_count, 1)
        self.assertFalse(backup.view()["last"]["ok"])

    def test_a_nightscout_failure_still_uploads_the_app_data(self):
        with mock.patch.object(nightscout, "export_treatments", side_effect=nightscout.NightscoutError("down")):
            result = backup.run("manual")
        self.assertEqual(result["errors"], ["Nightscout: down"])
        self.assertIn(f"/bucket/da/{result['uploaded']}", FakeS3.stored)
        self.assertFalse(backup.view()["last"]["ok"])


if __name__ == "__main__":
    unittest.main()
