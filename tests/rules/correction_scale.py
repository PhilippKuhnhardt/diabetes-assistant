"""correction_scale.rs: the dose slider and the situation that sets a correction's corridor."""

from __future__ import annotations

from datetime import datetime

from app import core


def situation(treatments: list[dict], now: datetime) -> dict:
    return core.call("correction_scale.situation", treatments=treatments, now=now)


def dose_range(normal_units, correction: bool, situation: dict | None = None) -> dict:
    return core.call(
        "correction_scale.dose_range",
        normal_units=normal_units,
        correction=correction,
        situation=situation,
    )
