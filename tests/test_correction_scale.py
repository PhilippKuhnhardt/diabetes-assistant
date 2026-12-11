import unittest
from datetime import UTC, datetime, timedelta
from decimal import Decimal

from tests.rules import correction_scale

MEAL_AT = datetime(2026, 11, 14, 11, 0, tzinfo=UTC)
MEAL = {"at": MEAL_AT, "role": "meal", "carbs": "80", "insulin": "6", "eventType": "Meal Bolus"}


# Where glucose ended about 4 h later relative to the expected value (core correction_scale.rs corridor).
CORRIDOR = {
    "recent": (-105, -70, -30, 15, 60),
    "recent_unsure": (-100, -75, -35, 65, 130),
    "later": (-105, -75, -35, -10, 25),
    "meal": (-89, -44, -8, 33, 79),
}


class CorridorTests(unittest.TestCase):
    """User decision 2026-11-29: the correction corridor follows the time since the last rapid dose and
    unsure carbs (analysen/korrektur-sicherheit-2026-11-29), not the meal's rise."""

    def corridor(self, situation, correction=True):
        result = correction_scale.dose_range(Decimal(4), correction, situation)
        return tuple(int(value) for value in result["corridor_mgdl"])

    def test_upper_side_narrows_two_hours_after_the_last_rapid_dose(self):
        recent = correction_scale.situation([MEAL], MEAL_AT + timedelta(minutes=119))
        later = correction_scale.situation([MEAL], MEAL_AT + timedelta(minutes=120))
        self.assertEqual(recent, {"minutes_since_insulin": 119, "unsure": False})
        self.assertEqual(self.corridor(recent), CORRIDOR["recent"])
        self.assertEqual(self.corridor(later), CORRIDOR["later"])
        self.assertEqual(self.corridor(None), CORRIDOR["later"])

    def test_the_recommendation_is_always_the_normal_dose(self):
        # User decision 2026-12-11: a correction always aims at the target, never at a slider end.
        result = correction_scale.dose_range(Decimal("4.5"), True, {"minutes_since_insulin": 30, "unsure": False})
        self.assertEqual(Decimal(result["recommended_units"]), Decimal("4.5"))
        self.assertEqual((Decimal(result["min_units"]), Decimal(result["max_units"])), (Decimal("2.5"), Decimal("6.5")))

    def test_unsure_carbs_of_the_latest_meal_widen_the_upper_side_before_two_hours(self):
        unsure = [{**MEAL, "carbs_certainty": "unsure"}]
        situation = correction_scale.situation(unsure, MEAL_AT + timedelta(minutes=60))
        self.assertTrue(situation["unsure"])
        self.assertEqual(self.corridor(situation), CORRIDOR["recent_unsure"])
        self.assertEqual(self.corridor({**situation, "minutes_since_insulin": 150}), CORRIDOR["later"])
        self.assertFalse(correction_scale.situation(unsure, MEAL_AT + timedelta(minutes=451))["unsure"])

    def test_a_meal_keeps_its_own_corridor(self):
        self.assertEqual(
            self.corridor({"minutes_since_insulin": 30, "unsure": True}, correction=False), CORRIDOR["meal"]
        )


if __name__ == "__main__":
    unittest.main()
