"""A throwaway local copy of the running app with its real data, for trying a change and for analyses.

    uv run python -m scripts.real_copy check [days]    # copy, recalculate, compare every meal with the live app
    uv run python tests/e2e/server.py --real [days]    # the whole app on the copy, http://127.0.0.1:8765

In an analysis script (run from the repository with `PYTHONPATH=. uv run python …`):

    from scripts import real_copy
    data = real_copy.load(60)                          # from here on every service and store reads the copy
    from app.services import day_view
    day_view.day_payload("2026-12-20")                 # calculated by the app's own code, not by a rebuilt model

It only reads the live app's read API (APP_URL, DIABETES_API_KEY), so nothing done to the copy reaches Nightscout or the
live app. The rows are kept for the day in a temporary folder: personal data, never in the repository.
Not in the read API, so not in the copy: agent sessions and photos, the spots of the places.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
import urllib.request
from datetime import UTC, date, datetime, timedelta
from decimal import Decimal
from itertools import pairwise
from pathlib import Path
from typing import Any
from unittest.mock import patch
from zoneinfo import ZoneInfo

from app import episodes
from app.common import local_day_range
from app.ingestion import nightscout
from app.store import basal_doses, config, db, dishes, marks, mirror, places, timezones

APP_URL = "https://aps.philippkuhnhardt.de"
# What get_settings lays over the stored settings; the copy gets it from the profile.
PROFILE_KEYS = ("timezone", "isf_schedule", "ic_schedule", "target_schedule", "nightscout_profile")


def fetch(days: int, fresh: bool = False) -> dict[str, Any]:
    """All tables of the last `days` days and the settings, as the read API answers them."""
    folder = Path(tempfile.gettempdir()) / "diabetes-real-copy"
    folder.mkdir(mode=0o700, exist_ok=True)
    file = folder / f"{date.today().isoformat()}-{days}.json"
    if file.exists() and not fresh:
        return json.loads(file.read_text())
    base = os.environ.get("APP_URL", APP_URL).rstrip("/")
    key = os.environ.get("DIABETES_API_KEY")

    def get(path: str) -> dict[str, Any]:
        request = urllib.request.Request(base + path, headers={"Authorization": f"Bearer {key}"} if key else {})
        with urllib.request.urlopen(request, timeout=120) as response:
            return json.loads(response.read())

    data = {**get(f"/api/v1/data?days={days}")["tables"], "settings": get("/api/v1/profile")["settings"]}
    file.write_text(json.dumps(data))
    return data


def utc(text: str) -> datetime:
    return datetime.fromisoformat(text).astimezone(UTC)


def nightscout_rows(data: dict[str, Any]) -> tuple[list[dict], list[dict]]:
    """The readings and treatments as Nightscout holds them."""
    entries = [
        {
            "_id": f"g{int(utc(row['at']).timestamp())}",
            "date": int(utc(row["at"]).timestamp() * 1000),
            "type": "sgv",
            "sgv": row["sgv"],
        }
        for row in data["entries"]
    ]
    treatments = []
    for row in data["treatments"]:
        kept = {name: row[name] for name in ("carbs", "insulin", "duration") if row.get(name)}
        at = utc(row["at"]).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        if row.get("finger_mgdl"):
            kept |= {"glucose": float(row["finger_mgdl"]), "glucoseType": "Finger", "units": "mg/dl"}
        treatments.append(
            {"_id": row["id"], "created_at": at, "eventType": row["eventType"], "notes": row["notes"] or "", **kept}
        )
    return entries, treatments


def nightscout_profile(settings: dict[str, Any]) -> dict[str, Any]:
    """The current profile as Nightscout answers it."""

    def schedule(rows: list[dict], value: str) -> list[dict]:
        return [
            {
                "time": f"{row['start_minute'] // 60:02}:{row['start_minute'] % 60:02}",
                "timeAsSeconds": row["start_minute"] * 60,
                "value": float(row[value]),
            }
            for row in rows
        ]

    profile = settings["nightscout_profile"]
    return {
        "_id": profile["profile_id"],
        "startDate": profile["start_at"],
        "defaultProfile": profile["profile_name"],
        "store": {
            profile["profile_name"]: {
                "timezone": profile["timezone"],
                "units": "mg/dl",
                "sens": schedule(settings["isf_schedule"], "mgdl_per_unit"),
                "carbratio": schedule(settings["ic_schedule"], "grams_per_unit"),
                "target_low": schedule(settings["target_schedule"], "low_mgdl"),
                "target_high": schedule(settings["target_schedule"], "high_mgdl"),
            }
        },
    }


def _runs(days: list[str]) -> list[tuple[str, str]]:
    """Days as periods; a day without a meal inside one does not split it."""
    if not days:
        return []
    starts = [days[0]]
    ends = []
    for before, after in pairwise(days):
        if date.fromisoformat(after) - date.fromisoformat(before) > timedelta(days=2):
            ends.append(before)
            starts.append(after)
    return list(zip(starts, [*ends, days[-1]], strict=True))


def restore_local(data: dict[str, Any]) -> None:
    """What only the app stores: settings, time zones, vacations, marks, windows, basal, places and dishes."""
    settings = data["settings"]
    config.save_settings(
        {key: value for key, value in settings.items() if key not in PROFILE_KEYS}, datetime(1970, 1, 1, tzinfo=UTC)
    )
    # The read API gives each time with the offset the app counted in: where it is not the home zone's, a trip.
    home = ZoneInfo(settings["nightscout_profile"]["timezone"])
    zone = ""
    for row in sorted(data["entries"], key=lambda row: utc(row["at"])):
        at = datetime.fromisoformat(row["at"])
        offset = at.utcoffset() or timedelta()
        hours = int(offset.total_seconds() // 3600)
        here = "" if at.astimezone(home).utcoffset() == offset else f"Etc/GMT{-hours:+d}"
        if here != zone:
            timezones.add_switch(at, here)
            zone = here
    meals = data["meals"]
    for start, end in _runs(sorted({row["day"] for row in meals if row["vacation"]})):
        # Not in the read API: a vacation with ski days is a ski vacation (and carries the ski factor).
        names = settings.get("sport_custom") or {}
        ski = any(
            start <= row["at"][:10] <= end and "ski" in names.get(row["sport_type"], "").lower()
            for row in data["treatments"]
        )
        marks.set_vacation(True, start, "ski" if ski else "normal")
        if date.fromisoformat(end) < date.today() - timedelta(days=1):
            marks.set_vacation(False, (date.fromisoformat(end) + timedelta(days=1)).isoformat())
    overrides, periods = marks.analysis_day_types(), marks.vacation_periods()
    for row in meals:
        if row["day_type"] and marks.day_type_for(row["day"], overrides, periods)[0] != row["day_type"]:
            marks.set_analysis_day_type(row["day"], row["day_type"])
        if row["excluded"]:
            marks.set_analysis_exclusion(row["meal_id"], True)
        if row["manual_window"]:
            marks.set_analysis_window(row["meal_id"], utc(row["window_start"]), utc(row["window_end"]))
    for row in data["treatments"]:
        if row.get("sport_own_effect_mgdl") is not None:
            marks.set_sport_session_effect(row["id"], str(row["sport_own_effect_mgdl"]))
        if row.get("sport_own_minutes") is not None:
            marks.set_sport_session_minutes(row["id"], int(row["sport_own_minutes"]))
    for row in data["basal"]:
        basal_doses.save_basal_dose(row["id"], utc(row["at"]), str(row["units"]), row["notes"] or "", True)
    place_ids: dict[str, int] = {}
    dish_ids: dict[str, int] = {}
    for row in data["treatments"]:
        event = episodes.event_id(row)
        if not event:
            continue
        if row["place"]:
            if row["place"] not in place_ids:
                place_ids[row["place"]] = places.create_place(row["place"])
            places.set_entry_location(event, utc(row["at"]), place_ids[row["place"]])
        if row["dish"] or row["description"]:
            if row["dish"] and row["dish"] not in dish_ids:
                dish_ids[row["dish"]] = dishes.create_dish(row["dish"])
            dishes.set_record(
                event, utc(row["at"]), dish_ids.get(row["dish"] or ""), row["description"] or "", row["carbs"]
            )


def load(days: int = 30, fresh: bool = False) -> dict[str, Any]:
    """Point the app at a new database holding the last `days` days; returns the read API's rows."""
    data = fetch(days, fresh)
    db.DB_PATH = Path(tempfile.mkdtemp(prefix="real-copy-")) / "app.sqlite3"
    db.init()
    record = nightscout_profile(data["settings"])
    with patch.object(nightscout, "fetch_current_profile", return_value=record):
        config.mirror_nightscout_profiles(nightscout.fetch_profiles())
    restore_local(data)
    entries, treatments = nightscout_rows(data)
    entry_times = [(datetime.fromtimestamp(row["date"] / 1000, UTC), row) for row in entries]
    treatment_times = [(utc(row["created_at"]), row) for row in treatments]
    today = date.today()
    for back in range(days, -1, -1):
        day = (today - timedelta(days=back)).isoformat()
        start, end = local_day_range(day, data["settings"]["nightscout_profile"]["timezone"])
        mirror.mirror_day(
            day,
            [row for at, row in entry_times if start <= at < end],
            [row for at, row in treatment_times if start <= at < end],
            start,
            end,
        )
    return data


def check(days: int) -> int:
    """Recalculate every meal on the copy and compare its factor with the live app's. Returns how many differ."""
    data = load(days)
    from app.services import day_view

    # The first days miss the rows before the copy starts.
    first = (date.today() - timedelta(days=days - 4)).isoformat()
    live = {row["meal_id"]: row for row in data["meals"] if row["day"] >= first}
    different = 0
    seen = set()
    for day in sorted({row["day"] for row in live.values()}):
        for meal in day_view.day_payload(day)["meals"]:
            row = live.get(meal["id"])
            if row is None:
                continue
            seen.add(meal["id"])
            here = meal["calculation"].get("factor_units_per_ke")
            there = row["factor_ie_per_ke"]
            same = here is there is None or (
                here is not None
                and there is not None
                and abs(Decimal(str(here)) - Decimal(str(there))) < Decimal("0.005")
            )
            if not same:
                different += 1
                print(f"{day} {row['meal']}: copy {here}, live {there}")
    print(f"{len(seen)} of {len(live)} meals compared, {different} differ")
    return different + len(live) - len(seen)


if __name__ == "__main__":
    if len(sys.argv) in (2, 3) and sys.argv[1] == "check":
        sys.exit(1 if check(int(sys.argv[2]) if len(sys.argv) == 3 else 30) else 0)
    print(__doc__)
    sys.exit(2)
