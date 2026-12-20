# Backup

What the nightly backup does is in [features.md](features.md#backup) and app/services/backup.py. This page is the setup and the restore.

## What is where

| Off the server (bucket, under `BACKUP_S3_PREFIX`) | Holds |
| --- | --- |
| `daily/<YYYY-MM-DD>.tar.gz.age` | One night's archive: `app.sqlite3` (without the recalculated `day_results`/`summary_results`), `nightscout/<open month>.json`, `nightscout/profile.json`, `nightscout/food.json`, `manifest.json` |
| `monthly/<YYYY-MM>.tar.gz.age` | The archive of the 1st of each month |
| `manual/<timestamp>.tar.gz.age` | "Jetzt sichern" in settings and `python -m app.services.backup run` |
| `nightscout/<YYYY-MM>.json.gz.age` | One closed Nightscout month: `{"month", "entries", "treatments"}` as Nightscout's API returns them |
| `photos/<session>/<n>.jpg.age` | One meal-agent photo, uploaded once |

On the server, `/data/backups/` keeps the newest 7 `app-*.sqlite3.gz` and 3 `pre-migration-*.sqlite3.gz` (not encrypted, same trust as the live database).

Everything off the server is encrypted with [age](https://age-encryption.org) for the public key in `BACKUP_AGE_RECIPIENT`. Only the private key decrypts it; it never goes onto the server.

## Setup (Backblaze B2; any S3-compatible storage works)

1. Create a B2 account in region **EU Central**; the region is fixed per account. The first 10 GB are free.
2. Create a bucket: private, default encryption on, **Object Lock on** (only possible at creation), default retention 30 days.
3. Lifecycle rules (bucket settings, custom): prefix `diabetes-assistant/daily/` hide after 35 days, delete 1 day after hiding; `diabetes-assistant/manual/` the same; `diabetes-assistant/monthly/` hide after 400 days. `nightscout/` and `photos/` get no rule: each file is uploaded only once, so a rule would delete it from the backup for good. The Object Lock retention is the shortest time any copy is kept.
4. Application key for the server: this bucket only, **Write Only**. A second key, **Read Only**, for restoring; it stays in the password manager.
5. On your own computer, with age 1.3 or newer: `age-keygen -pq -o diabetes-backup.key` (hybrid post-quantum; plain `age-keygen` works too). The file holds the private key (`AGE-SECRET-KEY-PQ-1…`): keep it in the password manager and on paper, then delete the file. The printed `age1pq1…` (or `age1…`) is the public key. The image builds age 1.3.2, which takes both.
6. Environment variables of the app (Coolify): `BACKUP_S3_ENDPOINT` (the bucket's S3 endpoint, e.g. `s3.eu-central-003.backblazeb2.com`), `BACKUP_S3_BUCKET`, `BACKUP_S3_KEY_ID`, `BACKUP_S3_SECRET` (the write-only key), `BACKUP_AGE_RECIPIENT` (`age1…`). Redeploy, then press "Jetzt sichern" under Mehr → Backup and check that it reports the upload.
7. Also keep the deployment's environment variables (app and Nightscout) in the password manager: they are not in any backup.

## Restore

On a computer with the repository, `age` and the private key:

1. Download the file with the read-only key (B2 web UI or any S3 client).
2. `uv run python -m app.services.backup restore daily/2026-12-20.tar.gz.age -i diabetes-backup.key --to restored`
   decrypts it, unpacks it, runs `PRAGMA integrity_check` on `restored/app.sqlite3` and prints the manifest. A `nightscout/<month>.json.gz.age` becomes `restored/<month>.json`. For the photos, download the `photos/` folder and pass it instead of a file (`… restore photos -i … --to restored/photos`).
   Without the repository: `age -d -i <key> <file> | tar xz -C restored`.
3. App: stop the container, put `app.sqlite3` and the decrypted `photos/` into the data volume (`/data`, owned by the app user), delete any `app.sqlite3-wal`/`-shm` there, start the container. Calculated days are recalculated on first use.
   Locally: copy them to `./data/` and `docker compose up -d --build` to look at the backup without touching the server.
4. Nightscout: while its MongoDB lives, Coolify's own local backup of the `mongo` service is the quicker path (`mongorestore`). After losing the server, post the months' `entries` and `treatments` to a new Nightscout (`POST /api/v1/entries`, `POST /api/v1/treatments`, in batches) and restore the profile from `profile.json`.

Rehearse steps 1–3 once after setup and then every quarter: a backup that was never restored is not known to work.
