"""Read-only view of the local mirror for the read API."""

from __future__ import annotations

from datetime import UTC, date, datetime, time, timedelta
from urllib.parse import parse_qs

from app import tables as api_tables
from app.common import local_zone, parse_instant, zone_name_at
from app.i18n import tr
from app.services import day_view, health
from app.store import config, dose_records, marks, mirror


class ApiNotFound(Exception):
    pass


API_TABLES = {
    "meals": "meals",
    "window-events": "window_events",
    "entries": "entries",
    "treatments": "treatments",
    "basal": "basal",
    "meal-records": "meal_records",
    "workouts": "workouts",
    "dose-records": "dose_records",
}
API_MAX_DAYS = 3650


def api_day_range(params: dict, today: date) -> tuple[date, date]:
    """Local days for the read API: from/to (YYYY-MM-DD, inclusive) or the last `days` days (default 30)."""
    if "from" in params or "to" in params:
        try:
            last = date.fromisoformat(params["to"][0]) if "to" in params else today
            first = date.fromisoformat(params["from"][0]) if "from" in params else last - timedelta(days=29)
        except ValueError:
            raise ValueError(tr("Ungültiges Datum, erwartet JJJJ-MM-TT")) from None
    else:
        days = int(params.get("days", ["30"])[0])
        if not 1 <= days <= API_MAX_DAYS:
            raise ValueError(tr("Ungültiger Zeitraum"))
        first, last = today - timedelta(days=days - 1), today
    last = min(last, today)
    if first > last or (last - first).days >= API_MAX_DAYS:
        raise ValueError(tr("Ungültiger Zeitraum"))
    return first, last


def _dose_row(row: dict, zone) -> dict:
    """One dose record as a flat row: the normal option is the recommendation."""
    recommended = row.get("recommended") or {}
    options = {option["variant"]: option for option in recommended.get("options") or []}
    normal, carbs_only = options.get("normal") or {}, options.get("carbs") or {}
    slider, open_insulin = recommended.get("slider") or {}, recommended.get("open_insulin") or {}
    return {
        **row,
        "at": row["at"].astimezone(zone).isoformat(timespec="seconds"),
        "recorded_at": row["recorded_at"].astimezone(zone).isoformat(timespec="seconds"),
        "recommended_units": normal.get("units"),
        "recommended_later_units": normal.get("later_units"),
        "recommended_total_units": normal.get("full_units") or normal.get("units"),
        "recommended_expected_mgdl": normal.get("expected_mgdl"),
        "carbs_only_units": carbs_only.get("units"),
        "slider_min_units": slider.get("min_units"),
        "slider_max_units": slider.get("max_units"),
        "open_units": open_insulin.get("units"),
        **{
            key: recommended.get(key) for key in ("glucose_mgdl", "glucose_fresh", "isf_mgdl_per_unit", "forecast_mgdl")
        },
    }


def api_read(path: str, query: str) -> dict:
    """Read-only JSON view of the local SQLite mirror; never asks Nightscout."""
    _, settings = config.get_settings()
    zone = local_zone(settings["timezone"])
    today = datetime.now(zone).date()
    first_at = mirror.first_cached_at()
    first_cached = parse_instant(first_at).astimezone(zone).date() if first_at else None
    if path in ("/api/v1", "/api/v1/"):
        return {
            "version": 1,
            "timezone": settings["timezone"],
            "today": today.isoformat(),
            "timezone_now": zone_name_at(settings["timezone"], datetime.now(UTC)),
            "first_day": first_cached.isoformat() if first_cached else None,
            "query": "?days=N (Standard 30) oder ?from=JJJJ-MM-TT&to=JJJJ-MM-TT, lokale Tage inklusive",
            "endpoints": {
                "/api/v1/data": "alle Tabellen auf einmal",
                **{
                    f"/api/v1/{name}": f"Spalten: {', '.join(api_tables.TABLE_COLUMNS[table])}"
                    for name, table in API_TABLES.items()
                },
                "/api/v1/profile": "Einstellungen und aktuelles Nightscout-Profil",
                "/api/v1/marks": "Markierungen aus der iPhone-App (Zeitpunkt, Seite, Notiz, was die App zeigte, "
                "Kontext des Servers, Auslöser), neueste zuerst; ?id= eine Markierung, ?days=N",
                "/api/v1/marks/screenshot": "Screenshot einer Markierung als JPEG, ?id=",
                "/api/v1/dishes": "Gerichte-Katalog: je Gericht Einträge, übliche KH, Ergebnis (ratio = "
                "Mahlzeitfaktor ÷ üblicher Faktor der Mahlzeitenart in den 30 Tagen davor, "
                "effective_carbs = übliche KH × ratio) und die letzten Hauptmahlzeiten; ?days=N",
            },
            "notes": api_tables.README,
        }
    if path == "/api/v1/profile":
        return {"timezone": settings["timezone"], "settings": settings}
    if path == "/api/v1/dishes":
        from app.services import dishes

        return dishes.view(parse_qs(query))
    if path == "/api/v1/marks":
        from app.services import feedback

        params = parse_qs(query)
        first, last = api_day_range({key: value for key, value in params.items() if key != "id"}, today)
        between = (
            datetime.combine(first, time.min, tzinfo=zone),
            datetime.combine(last + timedelta(days=1), time.min, tzinfo=zone),
        )
        try:
            return feedback.read(params, between)
        except LookupError:
            raise ApiNotFound(path) from None
    name = path.removeprefix("/api/v1/")
    if name != "data" and name not in API_TABLES:
        raise ApiNotFound(path)
    first, last = api_day_range(parse_qs(query), today)
    loaded_first = max(first, first_cached) if first_cached else last + timedelta(days=1)
    tables = api_tables.collect(
        loaded_first, last, lambda day: day_view.day_payload(day, refresh=False), marks.analysis_exclusions(), settings
    )
    if tables["meal_records"]:
        from app.services import agent

        estimates = agent.records([row["event_id"] for row in tables["meal_records"] if row.get("event_id")])
        tables["meal_records"] = [{**row, **estimates.get(row.get("event_id"), {})} for row in tables["meal_records"]]
    tables["workouts"] = health.read_rows(
        datetime.combine(first, time.min, tzinfo=zone),
        datetime.combine(last + timedelta(days=1), time.min, tzinfo=zone),
        lambda moment: moment.astimezone(zone).isoformat(timespec="seconds"),
    )
    tables["dose_records"] = [
        _dose_row(row, zone)
        for row in dose_records.between(
            datetime.combine(first, time.min, tzinfo=zone),
            datetime.combine(last + timedelta(days=1), time.min, tzinfo=zone),
        )
    ]
    tables = {table: api_tables.rows_for(table, rows) for table, rows in tables.items()}
    result = {"from": first.isoformat(), "to": last.isoformat(), "timezone": settings["timezone"]}
    if name == "data":
        return {**result, "tables": tables}
    return {**result, "rows": tables[API_TABLES[name]]}
