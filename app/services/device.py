"""What the iPhone app calculates with (GET /api/device): today's inputs, so "Wirkt noch", the dose help and a
saved entry show at once and without a connection. The app hands the answer unchanged to the same Rust core
(core/diabetes-core/src/device.rs)."""

from __future__ import annotations

import json
from datetime import UTC, datetime

from app import core
from app.common import local_zone
from app.services import day_view, dose_help, places
from app.store import config, marks

# Parts of the dose help's snapshot the core fills itself, from the day and the entries made on the phone since.
OWN = {"now", "settings", "payload", "entries", "treatments", "basal_drift_rate"}
SYNC = ("synced_at", "connected", "sync_error", "profile_sync_error", "basal_sync_error")


def inputs(params: dict | None = None) -> dict:
    now = datetime.now(UTC)
    _, settings = config.get_settings()
    today = now.astimezone(local_zone(settings["timezone"])).date().isoformat()
    current = day_view.recent(now, refresh=not day_view.mirror_current(today))
    snapshot = dose_help.snapshot({}, now, current)
    return core.encode(
        {
            "context": json.loads(core.context()),
            "day": day_view.day_snapshot(today),
            "checks": marks.window_checks(),
            "sync": {key: current["today"].get(key) for key in SYNC},
            "earlier": current["earlier"],
            "place": places.chips({}, None),
            "dose": {key: value for key, value in snapshot.items() if key not in OWN},
        }
    )
