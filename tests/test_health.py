"""Apple Health workouts sent by the iPhone app: stored by id, deletable, readable through the read API."""

import urllib.error
import uuid

from tests.test_integration import ServerTestCase


def workout(workout_id: str, start: str = "2026-09-23T16:00:00+02:00", **extra) -> dict:
    return {
        "id": workout_id,
        "type": 50,
        "start": start,
        "end": "2026-09-23T17:00:00+02:00",
        "source": "Strong",
        "app": "io.strongapp.strong",
        "device": "Apple Watch",
        "active_seconds": 3300,
        "energy_kcal": 310.5,
        "average_heart_rate": 118,
        "max_heart_rate": 161,
        "distance_meters": None,
        "heart_rate": [[0, 95], [1, 104.5]],
        **extra,
    }


class HealthWorkoutTests(ServerTestCase):
    def test_workouts_are_stored_once_replaced_by_id_and_deleted(self):
        first, second = str(uuid.uuid4()), str(uuid.uuid4())
        answer = self.request(
            "/api/health/workouts", method="POST", body={"workouts": [workout(first), workout(second)]}
        )
        self.assertEqual(answer, {"saved": 2, "deleted": 0, "stored": 2})
        self.request("/api/health/workouts", method="POST", body={"workouts": [workout(first, energy_kcal=400)]})
        rows = self.request("/api/v1/workouts?from=2026-09-23&to=2026-09-23")["rows"]
        self.assertEqual(len(rows), 2)
        row = next(row for row in rows if row["id"] == first)
        self.assertEqual(row["energy_kcal"], 400)
        self.assertEqual(row["minutes"], 60)
        self.assertEqual(row["active_minutes"], 55)
        self.assertEqual(row["heart_rate"], [[0, 95], [1, 104.5]])
        self.assertTrue(row["start"].startswith("2026-09-23T16:00:00"))
        self.assertEqual(self.request("/api/v1/workouts?from=2026-09-24&to=2026-09-24")["rows"], [])
        self.assertIn("workouts", self.request("/api/v1/data?from=2026-09-23&to=2026-09-23")["tables"])
        self.request("/api/health/workouts", method="POST", body={"deleted": [second]})
        self.assertEqual(
            [row["id"] for row in self.request("/api/v1/workouts?from=2026-09-23&to=2026-09-23")["rows"]], [first]
        )

    def test_invalid_workouts_are_refused(self):
        for bad in (
            {"workouts": [workout("not-a-uuid")]},
            {"workouts": [workout(str(uuid.uuid4()), start="2026-09-23T18:00:00+02:00")]},
            {"workouts": [workout(str(uuid.uuid4()), average_heart_rate=900)]},
            {"workouts": [workout(str(uuid.uuid4()), unknown=1)]},
            {"workouts": [workout(str(uuid.uuid4())) for _ in range(21)]},
        ):
            with self.assertRaises(urllib.error.HTTPError) as error:
                self.request("/api/health/workouts", method="POST", body=bad)
            self.assertEqual(error.exception.code, 400)
