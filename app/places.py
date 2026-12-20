"""Eating places: checking the names and spots the user types. Which place a position suggests is decided in
core places.rs, for the server and the iPhone app alike."""

from __future__ import annotations

import math

from app.i18n import tr

NAME_MAX = 40


def validate_name(value) -> str:
    name = " ".join(str(value or "").split())[:NAME_MAX]
    if not name:
        raise ValueError(tr("Bitte einen Namen für den Ort eingeben"))
    return name


def validate_spot(value: dict) -> dict:
    """Coordinates of one spot of a place: lat and lon, or typed text "49.0069, 8.4037" as a map
    app copies them."""
    lat, lon = value.get("lat"), value.get("lon")
    if value.get("coordinates") not in (None, ""):
        parts = str(value["coordinates"]).replace(";", ",").split(",")
        lat, lon = (parts[0].strip(), parts[1].strip()) if len(parts) == 2 else (None, None)
    try:
        lat, lon = float(lat), float(lon)  # ty: ignore[invalid-argument-type]
    except TypeError, ValueError:
        raise ValueError(tr("Ungültige Koordinaten")) from None
    if not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180):
        raise ValueError(tr("Ungültige Koordinaten"))
    return {"lat": round(lat, 6), "lon": round(lon, 6)}
