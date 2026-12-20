"""Push reminders over Pushover: a forgotten basal, insulin still open after a meal (core open_insulin.rs, since
2026-12-20 in place of the due second split part and "BZ prüfen") and, since 2026-10-11, early warnings of a low
or high within the next hour (core glucose_alerts.rs).

The background job checks them after each sync round; each reminder is sent once (its key is stored)
and only after a successful Nightscout sync, so a dose already given but not yet mirrored cannot
trigger a false reminder. A low or high warning repeats at most once an hour, open insulin as the core says.
Each kind has its own Pushover priority.

Which reminders are due and what they say is decided in the Rust core (notifications.due,
core/diabetes-core/src/notifications.rs); this module is the adapter around it: it gathers the dose help's
snapshot, today's basal and the stored switches, pauses and send times, and sends over Pushover.
"""

from __future__ import annotations

from datetime import UTC, datetime, time, timedelta

from app import core
from app.common import local_zone
from app.i18n import tr
from app.ingestion import pushover
from app.services import dose_help
from app.store import basal_doses, config
from app.store import notifications as store

KINDS = {"basal": True, "open": True, "low": True, "high": True}
LABELS = {
    "basal": tr("Basal vergessen"),
    "open": tr("Insulin offen"),
    "low": tr("Tief droht"),
    "high": tr("Hoch droht"),
}
# Warnings that may repeat (after their own pause, notifications.rs repeat_minutes) rather than once per key.
REPEATING = ("low", "high")
# How far back the core needs the open-insulin reminders already sent (a meal counts for 7.5 h).
OPEN_SENT_HOURS = 8
# Pushover priorities (https://pushover.net/api#priority); default 1 skips the quiet hours as before.
PRIORITY_LABELS = {
    -2: tr("Ganz leise (nur in der Pushover-App)"),
    -1: tr("Leise (ohne Ton)"),
    0: tr("Normal"),
    1: tr("Hoch (auch in Ruhezeiten)"),
    2: tr("Notfall (wiederholt bis bestätigt)"),
}
PRIORITIES = dict.fromkeys(KINDS, pushover.PRIORITY)
# Minutes without a warning: low after a carb entry, high after rapid insulin.
PAUSES = dict(core.defaults()["warning_pause_minutes"])
MAX_PAUSE_MINUTES = 180


def _reminders(rows: list[dict]) -> list[dict]:
    return [{"key": row["key"], "kind": row["kind"], "title": row["title"], "message": row["message"]} for row in rows]


def warning_reminders(now: datetime, settings: dict, warnings: list[dict], enabled: dict[str, bool]) -> list[dict]:
    """The push texts of low and high warnings (glucose_alerts.warnings), switched-on kinds only."""
    return _reminders(
        core.call("notifications.warning_reminders", now=now, settings=settings, warnings=warnings, enabled=enabled)
    )


def _inputs(now: datetime, enabled: dict[str, bool]) -> dict:
    """What notifications.due reads: the dose help's snapshot of now plus today's basal, pauses and repeats."""
    _, settings = config.get_settings()
    zone = local_zone(settings["timezone"])
    start = datetime.combine(now.astimezone(zone).date(), time.min, tzinfo=zone)
    return {
        "snapshot": dose_help.snapshot({"carbs": "0"}, now),
        "enabled": enabled,
        "basal_today": bool(basal_doses.basal_doses_between(start, start + timedelta(days=1))),
        "pauses": store.pauses(PAUSES),
        "last_sent": {kind: store.last_sent(kind) for kind in REPEATING},
        "open_sent": store.sent_since("open", now - timedelta(hours=OPEN_SENT_HOURS)),
    }


def check(now: datetime | None = None) -> list[dict]:
    """Send every due reminder once. Returns what was sent; a failed send is retried next round."""
    if not pushover.is_configured():
        return []
    now = now or datetime.now(UTC)
    enabled = store.enabled_kinds(KINDS)
    if not any(enabled.values()):
        return []
    priorities = store.priorities(PRIORITIES)
    sent = []
    for reminder in _reminders(core.call("notifications.due", **_inputs(now, enabled))):
        if store.was_sent(reminder["key"]):
            continue
        pushover.send(reminder["title"], reminder["message"], priorities[reminder["kind"]])
        store.mark_sent(reminder["key"], reminder["kind"], reminder["title"], reminder["message"], now)
        sent.append(reminder)
    return sent


def view() -> dict:
    """Settings panel: whether Pushover is set up, which reminders are on, and the last ones sent."""
    _, settings = config.get_settings()
    minute = int(settings["breakfast_end_minute"])
    return {
        "configured": pushover.is_configured(),
        "enabled": store.enabled_kinds(KINDS),
        "priorities": store.priorities(PRIORITIES),
        "pauses": store.pauses(PAUSES),
        "priority_options": [{"value": value, "label": label} for value, label in PRIORITY_LABELS.items()],
        "basal_after": f"{minute // 60:02d}:{minute % 60:02d}",
        "recent": [{**row, "label": LABELS.get(row["kind"], row["title"])} for row in store.recent()],
    }


def set_enabled(payload: dict) -> dict:
    """Switch a kind on or off ({kind, enabled}), set its Pushover priority ({kind, priority}) or, for low and
    high, its pause after carbs or insulin ({kind, pause_minutes})."""
    kind = payload.get("kind")
    if kind not in KINDS:
        raise ValueError(tr("Ungültige Benachrichtigung"))
    if "pause_minutes" in payload:
        minutes = payload["pause_minutes"]
        if (
            kind not in PAUSES
            or isinstance(minutes, bool)
            or not isinstance(minutes, int)
            or not 0 <= minutes <= MAX_PAUSE_MINUTES
        ):
            raise ValueError(tr("Pause muss zwischen 0 und {minutes} Minuten liegen", minutes=MAX_PAUSE_MINUTES))
        store.set_pause(kind, minutes, KINDS[kind])
        return view()
    if "priority" in payload:
        priority = payload["priority"]
        if isinstance(priority, bool) or priority not in PRIORITY_LABELS:
            raise ValueError(tr("Ungültige Stufe"))
        store.set_priority(kind, priority, KINDS[kind])
        return view()
    enabled = payload.get("enabled")
    if not isinstance(enabled, bool):
        raise ValueError(tr("Ungültige Benachrichtigung"))
    store.set_enabled(kind, enabled)
    return view()


def send_test(payload: dict) -> dict:
    try:
        pushover.send(tr("Testmeldung"), tr("Benachrichtigungen vom Diabetes-Assistenten kommen an."))
    except pushover.PushoverError as error:
        raise ValueError(str(error)) from None
    return {"message": tr("Testmeldung gesendet")}
