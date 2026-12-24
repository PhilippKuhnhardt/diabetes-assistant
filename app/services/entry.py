"""The diary entry form: what a new entry would mean (preview) and saving it in one call."""

from __future__ import annotations

import hashlib
import json
import logging
import uuid
from datetime import UTC, date, datetime

from app import calculation, core
from app.common import local_zone, parse_instant
from app.i18n import tr
from app.ingestion import nightscout
from app.services import basal, day_view, diary, dose_help, places, prepared
from app.store import config, dose_records, marks

# The rules of the form (assignment, closing a meal, basal chip, split chip, dose options, slider, what a
# save stores) are in the Rust core (core/diabetes-core/src/entry.rs). This module reads what they need,
# hashes the dose check, and writes the entry.
DOSE_VARIANTS = tuple(core.call("entry.dose_variants"))
LOG = logging.getLogger(__name__)
DOSE_CHANGED = tr("Empfehlung neu berechnet. Bitte den neuen Wert prüfen und neu antippen.")


class DoseChanged(ValueError):
    """The tapped suggestion's dose is no longer the current one; the page shows the new one."""


def _check(material) -> str | None:
    """The tapped-suggestion check: a hash of what the shown suggestion depends on (entry.rs DOSE_CHECK_KEYS)."""
    if material is None:
        return None
    return hashlib.sha256(json.dumps(material, default=str).encode()).hexdigest()


def _inputs(payload: dict) -> dict:
    """What entry.rs reads: the stored day, the settings, the place chips and, for today, the dose help's snapshot."""
    day = str(payload.get("day", ""))
    date.fromisoformat(day)
    _, settings = config.get_settings()
    zone = local_zone(settings["timezone"])
    now = datetime.now(UTC)
    today = now.astimezone(zone).date().isoformat()
    # Today follows the local copy while the background job keeps it current; same rule as the dose help.
    current = day_view.day_payload(day, refresh=day == today and not day_view.mirror_current(day))
    at = parse_instant(str(payload["at"])) if payload.get("at") else None
    place = place_id = None
    carbs = core.call("entry.carbs", payload=payload)
    if payload.get("mode", "meal") == "meal" and carbs and carbs > 0:
        place = places.chips(payload, at)
        chosen = payload.get("place_id")
        # The place the entry will be saved with: the chosen chip ("none" = no place), else the suggested one.
        place_id = places.place_id(chosen) if chosen is not None else place["place_id"]
    return {
        "payload": payload,
        "settings": settings,
        "at": at,
        "day": day,
        "today": today,
        "treatments": current["treatments"],
        "meals": [{key: meal.get(key) for key in ("id", "at", "source_id", "window")} for meal in current["meals"]],
        "basal_today": bool(current["basal"]),
        "day_type": current.get("day_type"),
        "day_type_source": current.get("day_type_source"),
        "place": place,
        "place_id": place_id,
        "snapshot": dose_help.snapshot({}, now) if day == today else None,
    }


def preview(payload: dict) -> dict:
    """Everything the entry form shows for the values typed so far."""
    result = core.call("entry.preview", **_inputs(payload))
    dose = result["dose"]
    if "check_material" in dose:
        dose["check"] = _check(dose.pop("check_material"))
    return result


# What a dose record keeps of the dose help's answer (app/store/dose_records.py).
OPTION_KEYS = ("variant", "units", "later_units", "full_units", "expected_mgdl")
SLIDER_KEYS = ("recommended_units", "min_units", "max_units", "later_units")
OPEN_KEYS = ("units", "state", "planned_units", "food_units", "total_units", "with_rest")
DOSE_KEYS = ("glucose_mgdl", "glucose_fresh", "glucose_source", "isf_mgdl_per_unit", "target_mgdl", "forecast_mgdl")


def _pick(value: dict | None, keys: tuple[str, ...]) -> dict | None:
    return {key: value.get(key) for key in keys} if value else None


def _recommended(inputs: dict) -> dict | None:
    """The dose help as the form shows it for this entry right now, or None where it shows none (another day,
    no options). Only recorded: a failure here must never keep an entry from being saved."""
    if inputs["snapshot"] is None or inputs["payload"].get("mode", "meal") != "meal":
        return None
    try:
        dose = core.call("entry.preview", **inputs).get("dose") or {}
    except Exception:
        LOG.exception("dose record: preview failed")
        return None
    if not dose.get("options"):
        return None
    return {
        "options": [_pick(option, OPTION_KEYS) for option in dose["options"]],
        "slider": _pick(dose.get("slider"), SLIDER_KEYS),
        "open_insulin": _pick(dose.get("open_insulin"), OPEN_KEYS),
        **{key: dose.get(key) for key in DOSE_KEYS},
    }


def _record(event_id: str, at: datetime, plan: dict, payload: dict, recommended: dict | None) -> None:
    if recommended is None:
        return
    record = {
        "kind": plan["kind"],
        "carbs": plan["carbs"],
        "insulin": plan["insulin"],
        "later_units": plan.get("split_units"),
        "tapped": bool(plan["tapped"]),
        "variant": payload.get("dose_variant"),
        "total_units": payload.get("dose_total_units"),
        "recommended": recommended,
    }
    try:
        dose_records.save(event_id, at, record)
    except Exception:
        # The entry is already in Nightscout; a lost record only leaves a gap in the comparison.
        LOG.exception("dose record: not stored")


def save(payload: dict) -> dict:
    """Save a diary entry with the basal riding along in one call."""
    inputs = _inputs(payload)
    plan = core.call("entry.save_plan", **inputs)
    at = inputs["at"]
    finger = calculation.dec(plan["finger_mgdl"]) if plan["finger_mgdl"] is not None else None
    if finger is not None:
        # Saved first so later suggestions see the same start value.
        event_id = str(uuid.UUID(str(payload.get("event_id") or uuid.uuid4())))
        diary.save_glucose_check(at, finger, str(uuid.uuid5(uuid.UUID(event_id), "finger")))
        payload = {**payload, "event_id": event_id}
        if plan["kind"] == "finger":
            day = plan["day"]
            return {
                "day": day,
                "kind": "finger",
                "event_id": event_id,
                "id": None,
                "merged": None,
                "split_units": None,
                "carbs": "0",
                "insulin": "0",
                "finger_mgdl": str(finger),
                "basal": None,
                "basal_error": None,
                "day_view": day_view.with_checks(day_view.day_payload(day)),
            }
    if plan["tapped"] and _check(plan["check_material"]) != payload["dose_check"] and not plan["same_dose"]:
        # A tapped suggestion must still match the current one (new CGM value, new dose, profile change).
        # Newer data that leaves the tapped dose as it was (e.g. only a new CGM reading) still saves it.
        raise DoseChanged(DOSE_CHANGED)
    kind, carbs, insulin = plan["kind"], calculation.dec(plan["carbs"]), calculation.dec(plan["insulin"])
    split_units = plan["split_units"]
    # What the dose help shows for this entry now, before the entry itself counts in it.
    recommended = _recommended(inputs)
    merge = plan["merge"]
    if merge and nightscout.is_configured():
        # Insulin close to a food entry without insulin completes it (core entry.rs MERGE_MINUTES).
        event_id = str(uuid.UUID(str(payload.get("event_id") or uuid.uuid4())))
        day = at.astimezone(local_zone(inputs["settings"]["timezone"])).date().isoformat()
        if diary.merge_insulin(merge["id"], day, str(insulin), event_id):
            _record(event_id, at, plan, payload, recommended)
            return {
                "day": day,
                "kind": kind,
                "event_id": event_id,
                "id": None,
                "merged": {"id": merge["id"], "at": merge["at"], "carbs": merge["carbs"]},
                "split_units": None,
                "carbs": "0",
                "insulin": str(insulin),
                "finger_mgdl": str(finger) if finger is not None else None,
                "basal": None,
                "basal_error": None,
                "day_view": day_view.with_checks(day_view.day_payload(day)),
            }
    agent_keys = ("dish_id", "dish_name", "description", "agent_session", "portion") if carbs > 0 else ()
    saved = diary.save_diary_treatment({**plan["diary"], **{key: payload[key] for key in agent_keys if key in payload}})
    day = saved["day"]
    _record(saved["event_id"], at, plan, payload, recommended)
    if plan["close"]:
        # The preceding meal ends at this snack, exactly like "Zeitraum anpassen" in "Verlauf".
        marks.set_analysis_window(
            plan["close"]["meal_id"], parse_instant(plan["close"]["start"]), parse_instant(plan["close"]["end"])
        )
    if carbs > 0:
        places.record(saved["event_id"], at, payload)
    if carbs > 0 and payload.get("prepared_id"):
        # A share of a dish cooked ahead (services/prepared.py).
        prepared.eaten(payload["prepared_id"], payload.get("prepared_share"), saved["event_id"])
    basal_units = calculation.dec(plan["basal_units"])
    basal_result = basal_error = None
    if basal_units > 0:
        try:
            basal_result = basal.save_basal(
                {"at": at.isoformat(), "units": str(basal_units), "event_id": payload.get("basal_event_id")}
            )
        except (ValueError, nightscout.NightscoutError) as error:
            basal_error = str(error)
    current = day_view.day_payload(day)
    marker = f"[DAE:{saved['event_id']}]"
    treatment = next((item for item in current["treatments"] if marker in str(item.get("notes") or "")), None)
    if treatment and plan["sport_drop"] is not None:
        marks.set_sport_session_effect(treatment["id"], plan["sport_drop"])
        current = day_view.day_payload(day, refresh=False)
    if treatment and plan["sport_minutes"] is not None:
        marks.set_sport_session_minutes(treatment["id"], plan["sport_minutes"])
        current = day_view.day_payload(day, refresh=False)
    return {
        "day": day,
        "kind": kind,
        "event_id": saved["event_id"],
        "id": treatment and treatment["id"],
        "merged": None,
        "split_units": split_units,
        "carbs": str(carbs),
        "insulin": str(insulin),
        "finger_mgdl": str(finger) if finger is not None else None,
        "basal": basal_result and {**basal_result, "units": str(basal_units)},
        "basal_error": basal_error,
        "day_view": day_view.with_checks(current),
    }
