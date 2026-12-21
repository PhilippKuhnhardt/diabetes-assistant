"""Dishes cooked ahead (prototype, user request 2026-12-21): while cooking, the meal agent estimates the whole
pot and it is kept with how many portions (or grams) it holds; later each meal takes a share of it into the
entry form, where the dose help calculates as always.

Taking a share copies the pot's agent session into a new one whose estimate is scaled to that share, so the
diary entry links its own estimate (carbs, fat and protein for the calculated surcharge, photos, the read API)
exactly like an estimate taken over from the chat. Nothing here changes a dose rule: the share only scales
the estimate, as the chat's portion slider does."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta

from app import meal_agent as rules
from app.i18n import tr
from app.services import agent
from app.store import agent as agent_store
from app.store import prepared as store

# A dish cooked ahead is offered for a week, then it is taken as eaten or thrown away.
OPEN_DAYS = 7
PORTIONS_MIN, PORTIONS_MAX = 1.0, 20.0
WEIGHT_MIN, WEIGHT_MAX = 50.0, 20000.0
NAME_MAX = 80
# Shares add up to the whole pot; a little rounding still counts as all eaten.
ALL_EATEN = 0.99


def _uuid(raw) -> str:
    try:
        return str(uuid.UUID(str(raw)))
    except ValueError:
        raise ValueError(tr("Vorgekochtes Gericht nicht gefunden")) from None


def _number(raw, low: float, high: float, message: str) -> float:
    try:
        value = float(raw)
    except TypeError, ValueError:
        raise ValueError(message) from None
    if not low <= value <= high:
        raise ValueError(message)
    return value


def _scale(estimate: dict, factor: float) -> dict:
    """The estimate for `factor` times what it describes (carbs, range, fat, protein, items), with portion 1."""

    def grams(value, digits: int = 0):
        if value in (None, ""):
            return None
        scaled = round(float(value) * factor, digits)
        return int(scaled) if digits == 0 else scaled

    return {
        **estimate,
        "carbs_g": grams(estimate.get("carbs_g")),
        "carbs_low_g": grams(estimate.get("carbs_low_g")),
        "carbs_high_g": grams(estimate.get("carbs_high_g")),
        "history_adjustment_g": grams(estimate.get("history_adjustment_g")),
        "fat_g": grams(estimate.get("fat_g")),
        "protein_g": grams(estimate.get("protein_g")),
        "items": [
            {
                **item,
                "carbs_g": grams(item.get("carbs_g"), 1),
                "fat_g": grams(item.get("fat_g"), 1),
                "protein_g": grams(item.get("protein_g"), 1),
            }
            for item in estimate.get("items") or []
        ],
        "portion": 1.0,
    }


def create(payload: dict) -> dict:
    """POST /api/prepared: keep the chat's estimate of the whole pot, with the portion, certainty and marks
    picked there, and how many portions or grams the pot holds."""
    session_id = _uuid(payload.get("session_id"))
    session = agent_store.session(session_id)
    if session is None or not session["estimate"]:
        raise ValueError(tr("Einschätzung nicht gefunden"))
    portion = agent.portion_value(payload.get("portion")) or 1.0
    portions = _number(
        payload.get("portions"),
        PORTIONS_MIN,
        PORTIONS_MAX,
        tr("Portionen zwischen {low} und {high}", low=int(PORTIONS_MIN), high=int(PORTIONS_MAX)),
    )
    weight = payload.get("weight_g")
    weight_g = (
        None
        if weight in (None, "")
        else _number(
            weight,
            WEIGHT_MIN,
            WEIGHT_MAX,
            tr("Gewicht zwischen {low} und {high} g", low=int(WEIGHT_MIN), high=int(WEIGHT_MAX)),
        )
    )
    estimate = session["estimate"]
    pot = _scale(estimate, portion)
    if payload.get("certainty") in rules.CERTAINTIES:
        pot["certainty"] = payload["certainty"]
    for mark in ("fast", "late"):
        if isinstance(payload.get(mark), bool):
            pot[mark] = payload[mark]
    if not (pot["carbs_g"] or 0) > 0:
        raise ValueError(tr("Keine Kohlenhydrate eingeschätzt, nichts gespeichert"))
    name = " ".join(str(payload.get("name") or "").split())[:NAME_MAX]
    name = name or (estimate.get("dish") or {}).get("name") or estimate.get("description", "")[:NAME_MAX]
    prepared_id = str(uuid.uuid4())
    store.create(prepared_id, name or tr("Vorgekocht"), session_id, pot, portions, weight_g)
    return {"id": prepared_id, **view()}


def _eaten_share(dish: dict) -> float:
    return sum(float(row["share"]) for row in dish["eaten"])


def _dish_view(dish: dict) -> dict:
    pot = dish["estimate"]
    carbs = float(pot["carbs_g"])
    left = max(0.0, 1 - _eaten_share(dish))
    session = agent_store.session(dish["session_id"])
    return {
        "id": dish["id"],
        "name": dish["name"],
        "created_at": dish["created_at"],
        "description": pot.get("description") or "",
        "carbs_g": round(carbs),
        "portions": dish["portions"],
        "weight_g": dish["weight_g"],
        "carbs_per_portion_g": round(carbs / dish["portions"]),
        "carbs_per_100g": round(carbs * 100 / dish["weight_g"], 1) if dish["weight_g"] else None,
        "left_portions": round(dish["portions"] * left, 1),
        "left_g": round(dish["weight_g"] * left) if dish["weight_g"] else None,
        "certainty": pot.get("certainty"),
        "fast": bool(pot.get("fast")),
        "late": bool(pot.get("late")),
        "photo": f"/api/agent/photo?session={dish['session_id']}&n=0" if session and session["photos"] else None,
    }


def view(params: dict | None = None) -> dict:
    """GET /api/prepared: the dishes cooked in the last week that are not finished yet."""
    since = datetime.now(UTC) - timedelta(days=OPEN_DAYS)
    return {"dishes": [_dish_view(dish) for dish in store.open_since(since)]}


def take(payload: dict) -> dict:
    """POST /api/prepared/take: a share of the pot (portions or grams eaten) as a new estimate the entry form
    takes over like the chat's "übernehmen" (web/ui/agent-chat.tsx ChatResult)."""
    dish = store.get(_uuid(payload.get("id")))
    if dish is None or dish["done_at"]:
        raise ValueError(tr("Vorgekochtes Gericht nicht gefunden"))
    if payload.get("grams") not in (None, ""):
        if not dish["weight_g"]:
            raise ValueError(tr("Für Gramm fehlt das Gewicht des ganzen Gerichts"))
        grams = _number(payload["grams"], 1, WEIGHT_MAX, tr("Ungültige Menge"))
        share, amount = grams / dish["weight_g"], {"grams": round(grams)}
    else:
        eaten = _number(payload.get("portions"), 0.1, PORTIONS_MAX, tr("Ungültige Menge"))
        share, amount = eaten / dish["portions"], {"portions": eaten}
    if share > 1:
        raise ValueError(tr("Mehr als das ganze Gericht"))
    source = agent_store.session(dish["session_id"])
    if source is None:
        raise ValueError(tr("Einschätzung nicht gefunden"))
    pot = dish["estimate"]
    estimate = {
        **_scale(pot, share),
        "prepared": {
            "id": dish["id"],
            "name": dish["name"],
            "share": round(share, 4),
            "carbs_g": pot["carbs_g"],
            "portions": dish["portions"],
            "weight_g": dish["weight_g"],
            **amount,
        },
    }
    session_id = str(uuid.uuid4())
    agent_store.copy_session(source, session_id, datetime.now(UTC), estimate)
    return {
        "session": session_id,
        "estimate": estimate,
        "carbs": estimate["carbs_g"],
        "portion": 1,
        "fat_g": estimate.get("fat_g"),
        "protein_g": estimate.get("protein_g"),
        "certainty": estimate.get("certainty"),
        "fat_protein": bool(estimate.get("fat_protein")),
        "fast": bool(estimate.get("fast")),
        "late": bool(estimate.get("late")),
        "prepared": {"id": dish["id"], "share": round(share, 4)},
    }


def eaten(prepared_id, share, event_id: str) -> None:
    """A saved diary entry ate `share` of the dish (a later save of the same entry replaces its share); the
    dish is finished once everything is eaten."""
    try:
        dish = store.get(str(uuid.UUID(str(prepared_id))))
        value = float(share)
    except TypeError, ValueError:
        return
    if dish is None or not 0 < value <= 1:
        return
    rows = [row for row in dish["eaten"] if row["event_id"] != event_id]
    rows.append({"event_id": event_id, "share": round(value, 4), "at": datetime.now(UTC).isoformat()})
    store.set_eaten(dish["id"], rows, sum(row["share"] for row in rows) >= ALL_EATEN)


def finish(payload: dict) -> dict:
    """POST /api/prepared/done: the dish is gone (eaten up, given away or thrown out)."""
    store.finish(_uuid(payload.get("id")))
    return view()
