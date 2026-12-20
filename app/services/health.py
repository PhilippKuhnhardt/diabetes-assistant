"""Apple Health workouts from the iPhone app: stored for evaluating the sport model, read through the read API."""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Annotated

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, ValidationError, model_validator

from app.i18n import tr
from app.store import health

# One request stays below the server's 64 KB body limit: the app sends at most this many workouts at once.
MAX_WORKOUTS = 20
MAX_DELETED = 500
# Heart rate per minute of the workout: a whole ski day fits.
MAX_HEART_RATE_MINUTES = 24 * 60

Rate = Annotated[float, Field(ge=0, le=300)]


class Workout(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: uuid.UUID
    type: int = Field(ge=0, le=10_000)
    start: AwareDatetime
    end: AwareDatetime
    source: str = Field(max_length=100)
    app: str | None = Field(default=None, max_length=200)
    device: str | None = Field(default=None, max_length=100)
    active_seconds: float = Field(ge=0, le=86_400)
    energy_kcal: float | None = Field(default=None, ge=0, le=20_000)
    average_heart_rate: Rate | None = None
    max_heart_rate: Rate | None = None
    distance_meters: float | None = Field(default=None, ge=0, le=1_000_000)
    # [minute since the start, average beats per minute in that minute]; minutes without a reading are left out.
    heart_rate: list[tuple[int, Rate]] = Field(default_factory=list, max_length=MAX_HEART_RATE_MINUTES)

    @model_validator(mode="after")
    def _order(self) -> Workout:
        if not self.start <= self.end or (self.end - self.start).total_seconds() > 86_400:
            raise ValueError(tr("Ungültiges Training"))
        return self


class WorkoutBatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    workouts: list[Workout] = Field(default_factory=list, max_length=MAX_WORKOUTS)
    deleted: list[uuid.UUID] = Field(default_factory=list, max_length=MAX_DELETED)


def save_workouts(payload: dict) -> dict:
    """POST /api/health/workouts: stores the workouts (again, by id) and drops the deleted ones."""
    try:
        batch = WorkoutBatch.model_validate(payload)
    except ValidationError:
        raise ValueError(tr("Ungültiges Training")) from None
    health.save_workouts(
        [{**item.model_dump(), "id": str(item.id)} for item in batch.workouts], [str(item) for item in batch.deleted]
    )
    return {"saved": len(batch.workouts), "deleted": len(batch.deleted), "stored": health.workout_count()}


def read_rows(start: datetime, end: datetime, local) -> list[dict]:
    """Rows of the read API's workouts table for workouts starting in [start, end); `local` formats an instant."""
    rows = []
    for item in health.workouts_between(start, end):
        rows.append(
            {
                **item,
                "start": local(item["start"]),
                "end": local(item["end"]),
                "minutes": round((item["end"] - item["start"]).total_seconds() / 60),
                "active_minutes": round(item["active_seconds"] / 60),
            }
        )
    return rows
