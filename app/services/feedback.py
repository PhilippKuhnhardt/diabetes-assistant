"""Marks from the iPhone app (user request 2026-12-23: "wenn ich etwas merke, klicke ich einfach"): the app sends
the moment, the screen, an optional note, a screenshot and what it showed; the server adds its own context and wakes
a Claude Code scheduled task through its API trigger, once per mark, so nothing polls (docs/features.md "Marks")."""

from __future__ import annotations

import base64
import binascii
import json
import os
import threading
import urllib.error
import urllib.request
import uuid
from datetime import UTC, datetime
from typing import Any

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, ValidationError

from app.common import local_zone
from app.i18n import tr
from app.store import config
from app.store import feedback as store

# A screenshot as the app sends it: a scaled-down JPEG, base64-encoded.
MAX_SCREENSHOT_BYTES = 3 * 1024 * 1024
# What the app showed (glucose, "Wirkt noch"), as JSON text.
MAX_SHOWN_CHARS = 32 * 1024
# The trigger of a Claude Code scheduled task (code.claude.com/docs/en/routines, "Add an API trigger"): only this
# host, so a wrong variable never sends a mark elsewhere.
TRIGGER_PREFIX = "https://api.anthropic.com/v1/claude_code/routines/"
TRIGGER_BETA = "experimental-cc-routine-2026-04-01"
TRIGGER_TIMEOUT = 30


class Mark(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: uuid.UUID
    at: AwareDatetime
    note: str | None = Field(default=None, max_length=4000)
    screen: str = Field(max_length=200)
    app_version: str = Field(max_length=50)
    device: str | None = Field(default=None, max_length=100)
    shown: dict[str, Any] = Field(default_factory=dict)
    screenshot: str | None = None


def trigger_config() -> tuple[str, str] | None:
    """URL and token of the scheduled task's API trigger, from the deployment environment, or None while unset."""
    url = os.environ.get("MARK_TRIGGER_URL", "").strip()
    token = os.environ.get("MARK_TRIGGER_TOKEN", "").strip()
    if not url.startswith(TRIGGER_PREFIX) or not url.endswith("/fire") or not token:
        return None
    return url, token


def save(payload: dict) -> dict:
    """POST /api/marks: stores the mark with the server's context and wakes Claude in the background. The same id
    sent again changes nothing and wakes no one a second time."""
    try:
        mark = Mark.model_validate(payload)
    except ValidationError:
        raise ValueError(tr("Ungültige Markierung")) from None
    if len(json.dumps(mark.shown)) > MAX_SHOWN_CHARS:
        raise ValueError(tr("Ungültige Markierung"))
    screenshot = None
    if mark.screenshot:
        try:
            screenshot = base64.b64decode(mark.screenshot, validate=True)
        except binascii.Error, ValueError:
            raise ValueError(tr("Ungültige Markierung")) from None
        if len(screenshot) > MAX_SCREENSHOT_BYTES or not screenshot.startswith(b"\xff\xd8"):
            raise ValueError(tr("Ungültige Markierung"))
    mark_id = str(mark.id)
    new = store.save_mark({**mark.model_dump(exclude={"screenshot"}), "id": mark_id}, screenshot)
    if new:
        store.set_context(mark_id, server_context())
        if trigger_config():
            threading.Thread(target=fire, args=(mark_id,), name="mark-trigger", daemon=True).start()
    return {"id": mark_id, "new": new, "trigger": trigger_config() is not None}


def server_context() -> dict:
    """What the server knew at the mark: the current glucose, what still acts as the server counts it and the last
    push messages. A part that fails names its error instead, so the mark is always kept."""
    from app.services import entry, sync
    from app.store import notifications

    now = datetime.now(UTC).replace(microsecond=0)
    _, settings = config.get_settings()
    context: dict[str, Any] = {"at": now.astimezone(local_zone(settings["timezone"])).isoformat()}
    parts = {
        "glucose": sync.current_glucose,
        "on_board": lambda: entry.preview(
            {
                "day": now.astimezone(local_zone(settings["timezone"])).date().isoformat(),
                "mode": "meal",
                "at": now.isoformat(),
                "carbs": "0",
            }
        )["on_board"],
        "notifications": lambda: notifications.recent(3),
    }
    for name, read in parts.items():
        try:
            context[name] = json.loads(json.dumps(read(), default=str))
        except Exception as error:
            context[name] = {"error": str(error) or type(error).__name__}
    return context


def fire_text(mark: dict) -> str:
    """The run-specific text the scheduled task receives. Its saved prompt says how to read the mark; this only
    names it and what the user wrote."""
    _, settings = config.get_settings()
    base = os.environ.get("APP_PUBLIC_URL", "").strip().rstrip("/")
    local = mark["at"].astimezone(local_zone(settings["timezone"])).isoformat(timespec="seconds")
    lines = [
        f"Mark {mark['id']} set in the iPhone app at {local}.",
        f"Screen: {mark['screen']}",
        f"Note: {mark['note'] or '(none)'}",
        f"Screenshot: {'yes' if mark['screenshot'] else 'no'}",
        f"Full mark: GET {base}/api/v1/marks?id={mark['id']}",
    ]
    if mark["screenshot"]:
        lines.append(f"Screenshot: GET {base}/api/v1/marks/screenshot?id={mark['id']}")
    return "\n".join(lines)


def fire(mark_id: str) -> dict:
    """Wakes the scheduled task once for this mark and stores its answer (session URL or error)."""
    target = trigger_config()
    mark = store.mark(mark_id)
    if target is None or mark is None:
        return {}
    url, token = target
    request = urllib.request.Request(
        url,
        data=json.dumps({"text": fire_text(mark)}).encode(),
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "anthropic-beta": TRIGGER_BETA,
            "anthropic-version": "2023-06-01",
            "Content-Type": "application/json",
        },
    )
    result: dict[str, Any] = {"fired_at": datetime.now(UTC).isoformat()}
    try:
        with urllib.request.urlopen(request, timeout=TRIGGER_TIMEOUT) as response:
            answer = json.loads(response.read() or b"{}")
        result["session_url"] = answer.get("claude_code_session_url")
    except urllib.error.HTTPError as error:
        result["error"] = f"HTTP {error.code}"
    except (OSError, ValueError) as error:
        result["error"] = str(error) or type(error).__name__
    store.set_trigger(mark_id, result)
    return result


def screenshot(mark_id: str) -> bytes | None:
    try:
        path = store.screenshot_path(str(uuid.UUID(mark_id)))
    except ValueError:
        return None
    return path.read_bytes() if path.is_file() else None


def read(params: dict, rows_between) -> dict:
    """GET /api/v1/marks: one mark by `id`, or every mark of the read API's day range, newest first."""
    _, settings = config.get_settings()
    zone = local_zone(settings["timezone"])

    def shown(item: dict) -> dict:
        return {**item, "at": item["at"].astimezone(zone).isoformat(timespec="seconds")}

    if "id" in params:
        try:
            item = store.mark(str(uuid.UUID(params["id"][0])))
        except ValueError:
            item = None
        if item is None:
            raise LookupError(params["id"][0])
        return shown(item)
    start, end = rows_between
    return {"rows": [shown(item) for item in store.marks_between(start, end)]}
