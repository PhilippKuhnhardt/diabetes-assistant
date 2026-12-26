"""Dose records: what the dose help recommended when an entry was saved, readable through the read API."""

import uuid
from datetime import UTC, datetime, timedelta
from decimal import Decimal
from typing import Any
from zoneinfo import ZoneInfo

from tests.test_integration import FakeNightscout, ServerTestCase, automatik


class DoseRecordTests(ServerTestCase):
    def setUp(self):
        super().setUp()
        self.now = datetime.now(UTC).replace(microsecond=0)
        FakeNightscout.entries = [
            {
                "_id": f"g{index}",
                "date": int((self.now - timedelta(minutes=5 * index + 1)).timestamp() * 1000),
                "type": "sgv",
                "sgv": 150,
            }
            for index in range(100)
        ]
        history = automatik(Decimal("1.2"), 10)
        history.start()
        self.addCleanup(history.stop)
        self.today = self.now.astimezone(ZoneInfo("Europe/Berlin")).date().isoformat()

    def form(self, **values: Any) -> dict[str, Any]:
        return {"day": self.today, "at": self.now.isoformat(), "mode": "meal", "event_id": str(uuid.uuid4()), **values}

    def records(self) -> list[dict]:
        return self.request(f"/api/v1/dose-records?from={self.today}&to={self.today}")["rows"]

    def test_saving_records_the_recommendation_beside_the_injected_dose(self):
        entry = self.form(carbs="40", insulin="1")
        preview = self.request("/api/entry/preview", method="POST", body=entry)
        normal = next(option for option in preview["dose"]["options"] if option["variant"] == "normal")
        self.request("/api/entry", method="POST", body=entry)
        [row] = self.records()
        self.assertEqual(row["event_id"], entry["event_id"])
        self.assertEqual(row["kind"], "meal")
        self.assertEqual(Decimal(str(row["insulin"])), Decimal("1"))
        self.assertEqual(Decimal(str(row["recommended_units"])), Decimal(normal["units"]))
        self.assertEqual(Decimal(str(row["glucose_mgdl"])), Decimal("150"))
        self.assertFalse(row["tapped"])
        self.assertIn("dose_records", self.request(f"/api/v1/data?from={self.today}&to={self.today}")["tables"])

    def test_a_resent_entry_keeps_its_first_record(self):
        entry = self.form(insulin="2")
        self.request("/api/entry", method="POST", body=entry)
        first = self.records()
        self.request("/api/entry", method="POST", body=entry)
        self.assertEqual(self.records(), first)

    def test_an_undone_entry_takes_its_record_along(self):
        kept, undone = (
            self.form(insulin="3.5"),
            self.form(insulin="3.5", with_basal=True, basal_event_id=str(uuid.uuid4())),
        )
        self.request("/api/entry", method="POST", body=kept)
        saved = self.request("/api/entry", method="POST", body=undone)
        self.assertEqual(len(self.records()), 2)
        self.request("/api/treatment/delete", method="POST", body={"event_id": undone["event_id"], "day": saved["day"]})
        self.assertEqual([row["event_id"] for row in self.records()], [kept["event_id"]])

    def test_an_entry_of_another_day_records_nothing(self):
        yesterday = (self.now - timedelta(days=1)).astimezone(ZoneInfo("Europe/Berlin"))
        entry = {**self.form(insulin="2"), "day": yesterday.date().isoformat(), "at": yesterday.isoformat()}
        self.request("/api/entry", method="POST", body=entry)
        self.assertEqual(
            self.request(f"/api/v1/dose-records?from={yesterday.date().isoformat()}&to={self.today}")["rows"], []
        )
