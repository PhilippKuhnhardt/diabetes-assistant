"""GET /api/device and the phone's own calculation from it (core device.rs): whatever the phone shows before the
server answered must be what the server shows afterwards."""

import json
import uuid
from datetime import UTC, datetime, timedelta
from decimal import Decimal
from typing import Any
from unittest.mock import patch
from zoneinfo import ZoneInfo

from app import core
from tests.test_integration import FakeNightscout, ServerTestCase, automatik


class Clock(datetime):
    """A datetime whose now() stands still."""

    moment = datetime.now(UTC)

    @classmethod
    def now(cls, tz=None):
        return cls.moment


def normal(value: Any, event_id: str) -> Any:
    """The answer without what only Nightscout decides: the record ids and when the day was mirrored."""
    text = json.dumps(value, sort_keys=True)
    for item in FakeNightscout.treatments:
        if item.get("eventType") != "BG Check" and event_id in str(item.get("notes")):
            text = text.replace(json.dumps(item["_id"]), json.dumps("pending:" + event_id))
        if item.get("eventType") == "BG Check":
            text = text.replace(json.dumps(item["_id"]), json.dumps(f"pending:{event_id}:finger"))
            text = text.replace(item["identifier"], event_id)
    result = json.loads(text)
    day = result.get("day")
    if isinstance(day, dict):
        day.pop("synced_at")
        # The note a basal dose leaves in Nightscout; no calculation reads it.
        day["treatments"] = [row for row in day["treatments"] if "[DA2:basal]" not in row["notes"]]
        for row in [*day["basal"], *day["timeline"]]:
            row.pop("nightscout_synced", None)
    return result


class DeviceTests(ServerTestCase):
    maxDiff = 6000

    def setUp(self):
        super().setUp()
        # Noon of a fixed local day would be simpler, but the server reads the real clock: entries lie minutes back.
        self.now = datetime.now(UTC).replace(microsecond=0)
        FakeNightscout.entries = [
            {
                "_id": f"g{index}",
                "date": int((self.now - timedelta(minutes=5 * index + 1)).timestamp() * 1000),
                "type": "sgv",
                "sgv": 150 + index % 7,
            }
            for index in range(400)
        ]
        self.request("/api/settings", method="POST", body={"split_min_units": 2, "basal_default_units": 12})
        history = automatik(Decimal("1.2"), 10)
        history.start()
        self.addCleanup(history.stop)

    def at(self, minutes: int = 0) -> str:
        """Minutes back, but still today in Berlin."""
        return (self.now - timedelta(minutes=minutes)).isoformat()

    def device(self) -> dict:
        self.request(f"/api/day?date={self.today()}&refresh=1")
        return self.request("/api/device")

    def today(self) -> str:
        return self.now.astimezone(ZoneInfo("Europe/Berlin")).date().isoformat()

    def form(self, **values: Any) -> dict[str, Any]:
        return {
            "day": self.today(),
            "at": self.at(),
            "mode": "meal",
            "carbs": "",
            "insulin": "",
            "event_id": str(uuid.uuid4()),
            "basal_event_id": str(uuid.uuid4()),
            **values,
        }

    def check(self, payload: dict, path: str = "/api/entry") -> dict:
        """Save on the phone and on the server; both days and forecasts must agree. Returns the phone's answer."""
        before = self.device()
        saved = core.call("device.save", device=before, now=self.now, path=path, payload=payload)
        pending = [{"path": path, "payload": payload}]
        self.request(path, method="POST", body=payload)
        after = self.device()
        on_phone = core.call("device.view", device=before, now=self.now, pending=pending)
        on_server = core.call("device.view", device=after, now=self.now)
        for view in (on_phone, on_server):
            view.pop("counted")
        event = payload["event_id"]
        self.assertEqual(normal(on_phone, event), normal(on_server, event))
        # The same entry still pending beside fresh inputs counts once.
        twice = core.call("device.view", device=after, now=self.now, pending=pending)
        twice.pop("counted")
        self.assertEqual(twice, on_server)
        day = self.request(f"/api/day?date={self.today()}")
        self.assertEqual(normal({"day": on_server["day"]}, event), normal({"day": day}, event))
        return saved

    def test_the_phones_preview_is_the_servers(self):
        self.request("/api/entry", method="POST", body=self.form(carbs="30", insulin="2"))
        device = self.device()
        Clock.moment = self.now
        for values in (
            {},
            {"carbs": "60"},
            {"carbs": "90", "split": True},
            {"carbs": "60", "late": True},
            {"carbs": "50", "position": {"lat": 49.0, "lon": 8.4, "accuracy_m": 20}},
            {"insulin": "2"},
            {"finger_mgdl": 90},
        ):
            payload = self.form(**values)
            with patch("app.services.entry.datetime", Clock):
                server = self.request("/api/entry/preview", method="POST", body=payload)
            phone = core.call("device.preview", device=device, now=self.now, payload=payload)
            for answer in (server, phone):
                answer["dose"].pop("check", None)
            self.assertEqual(phone, server, values)

    def test_a_saved_entry_shows_on_the_phone_as_the_server_stores_it(self):
        meal = self.check(self.form(carbs="60", insulin="5", with_basal=True, carbs_certainty="weighed", fast=True))
        self.assertEqual((meal["saved"]["kind"], meal["saved"]["insulin"]), ("meal", "5"))
        self.assertEqual(meal["counted"], [meal["saved"]["event_id"]])
        self.assertGreater(float(meal["on_board"]["insulin_units"]), 4)
        # "Spätanstieg" raises glucose later; the mark must reach the stored entry from both sides.
        late = self.check(self.form(carbs="40", insulin="3", late=True))
        self.assertIn(True, [row["late"] for row in late["day"]["timeline"]])
        snack = self.check(self.form(carbs="12"))
        self.assertEqual(snack["saved"]["kind"], "snack")
        # Insulin right after a food entry without any completes it.
        self.assertEqual(self.check(self.form(insulin="1.5"))["saved"]["merged"]["carbs"], "12")
        self.check(self.form(mode="exercise", sport_kind="gym", duration_minutes="45", sport_effect_mgdl="-33"))
        self.assertEqual(self.check(self.form(finger_mgdl=95))["saved"]["kind"], "finger")

    def test_a_split_and_a_basal_dose(self):
        split = self.check(self.form(carbs="90", insulin="4", split=True, dose_total_units=7))
        self.assertEqual(split["saved"]["split_units"], "3")
        self.check({"at": self.at(), "units": "12", "event_id": str(uuid.uuid4()), "notes": ""}, "/api/basal")

    def test_a_deleted_entry_is_gone_at_once(self):
        saved = self.request("/api/entry", method="POST", body=self.form(carbs="30", insulin="3"))
        gone = [{"path": "/api/treatment/delete", "payload": {"id": saved["id"], "day": self.today()}}]
        view = core.call("device.view", device=self.device(), now=self.now, pending=gone)
        self.assertEqual((view["day"]["timeline"], view["on_board"]["insulin_units"]), ([], "0"))

    def test_an_outdated_tapped_dose_is_not_saved(self):
        device = self.device()
        form = self.form(carbs="60", with_basal=False)
        option = core.call("device.preview", device=device, now=self.now, payload=form)["dose"]
        self.assertEqual(option["check"], "device")
        chosen = next(item for item in option["options"] if item["variant"] == "normal")
        tapped = {
            **form,
            "insulin": chosen["units"],
            "dose_check": "device",
            "dose_variant": "normal",
            "dose_shown": {"units": chosen["units"], "later_units": chosen.get("later_units")},
        }
        self.assertIn("saved", core.call("device.save", device=device, now=self.now, path="/api/entry", payload=tapped))
        # The server knows no check "device" and compares the doses.
        self.assertEqual(self.request("/api/entry", method="POST", body=tapped)["insulin"], chosen["units"])
        tapped["dose_shown"]["units"] = tapped["insulin"] = "0.5"
        answer = core.call("device.save", device=device, now=self.now, path="/api/entry", payload=tapped)
        self.assertIn("neu berechnet", answer["changed"])
        self.assertNotIn("saved", answer)

    def test_inputs_of_another_day_are_refused(self):
        with self.assertRaises(ValueError):
            core.call("device.view", device=self.device(), now=self.now + timedelta(days=1))

    def test_a_reading_after_a_gap_reaches_the_inputs_before_the_next_round(self):
        # The sensor lost its connection for 20 minutes; the copy was mirrored just before its readings came back.
        FakeNightscout.entries = FakeNightscout.entries[4:]
        self.request(f"/api/day?date={self.today()}&refresh=1")
        FakeNightscout.entries = [
            {
                "_id": "back",
                "date": int((self.now - timedelta(minutes=1)).timestamp() * 1000),
                "type": "sgv",
                "sgv": 204,
            },
            *FakeNightscout.entries,
        ]
        view = core.call("device.view", device=self.request("/api/device"), now=self.now)
        self.assertEqual((view["on_board"]["glucose_mgdl"], view["on_board"]["glucose_fresh"]), ("204", True))
