import os
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path
from unittest.mock import patch

from app import meal_agent
from app.ingestion import llm
from app.services import agent, prepared
from app.store import agent as agent_store
from app.store import db

# A synthetic estimate of a whole pot of chili (four portions).
POT = {
    "items": [
        {"name": "Reis", "amount": "300 g roh", "carbs_g": 234, "fat_g": 2, "protein_g": 21},
        {"name": "Kidneybohnen", "amount": "2 Dosen", "carbs_g": 46, "fat_g": 2, "protein_g": 35},
    ],
    "carbs_g": 280,
    "carbs_low_g": 250,
    "carbs_high_g": 320,
    "history_adjustment_g": 0,
    "fat_g": 60,
    "protein_g": 120,
    "certainty": "known",
    "fat_protein": False,
    "fast": False,
    "late": False,
    "dish": {"id": None, "name": "Chili", "new": True, "category": "", "hint": None},
    "description": "Chili con Carne mit Reis",
}


class PreparedDishTests(unittest.TestCase):
    def setUp(self):
        self.old_db = db.DB_PATH
        self.temp = tempfile.TemporaryDirectory()
        db.DB_PATH = Path(self.temp.name) / "app.sqlite3"
        db.init()
        self.session = "22222222-2222-2222-2222-222222222222"
        messages = [{"role": "user", "text": "ganzer Topf", "photos": 1}, {"role": "assistant", "text": "{}"}]
        agent_store.save_session(self.session, datetime.now(UTC), "anthropic", "m", messages, POT, 1, {})
        agent_store.save_photos(self.session, [b"\xff\xd8photo"])

    def tearDown(self):
        db.DB_PATH = self.old_db
        self.temp.cleanup()

    def test_a_pot_is_kept_and_each_portion_becomes_its_own_estimate(self):
        created = prepared.create(
            {"session_id": self.session, "portion": 1, "portions": 4, "weight_g": 2000, "certainty": "weighed"}
        )
        (dish,) = created["dishes"]
        self.assertEqual(dish["id"], created["id"])
        self.assertEqual((dish["name"], dish["carbs_g"], dish["carbs_per_portion_g"]), ("Chili", 280, 70))
        self.assertEqual((dish["carbs_per_100g"], dish["left_portions"], dish["certainty"]), (14.0, 4.0, "weighed"))
        self.assertTrue(dish["photo"])
        # One portion: a quarter of the pot, fat and protein included, linked to a copy of the session.
        taken = prepared.take({"id": dish["id"], "portions": 1})
        self.assertNotEqual(taken["session"], self.session)
        self.assertEqual((taken["carbs"], taken["fat_g"], taken["protein_g"]), (70, 15, 30))
        self.assertEqual((taken["portion"], taken["certainty"], taken["prepared"]["share"]), (1, "weighed", 0.25))
        self.assertEqual(taken["estimate"]["items"][0]["carbs_g"], 58.5)
        copy = agent_store.session(taken["session"])
        assert copy is not None
        self.assertEqual((copy["photos"], copy["estimate"]["carbs_g"]), (1, 70))
        self.assertTrue((agent.photo(taken["session"], "0") or b"").startswith(b"\xff\xd8"))
        # A saved entry eats it; saving the same entry again replaces its share.
        prepared.eaten(dish["id"], taken["prepared"]["share"], "e1")
        prepared.eaten(dish["id"], 0.3, "e1")
        self.assertEqual(prepared.view()["dishes"][0]["left_portions"], 2.8)
        # By weight: 600 g of the 2000 g pot.
        by_weight = prepared.take({"id": dish["id"], "grams": 600})
        self.assertEqual(by_weight["carbs"], 84)
        prepared.eaten(dish["id"], by_weight["prepared"]["share"], "e2")
        self.assertEqual(prepared.view()["dishes"][0]["left_g"], 800)
        # The rest finishes it.
        prepared.eaten(dish["id"], 0.4, "e3")
        self.assertEqual(prepared.view()["dishes"], [])
        with self.assertRaises(ValueError):
            prepared.take({"id": dish["id"], "portions": 1})

    def test_inputs_are_checked(self):
        with self.assertRaises(ValueError):
            prepared.create({"session_id": self.session, "portions": 0})
        with self.assertRaises(ValueError):
            prepared.create({"session_id": "nope", "portions": 2})
        dish_id = prepared.create({"session_id": self.session, "portions": 2, "portion": 0.5, "name": " Topf "})["id"]
        dish = prepared.view()["dishes"][0]
        self.assertEqual((dish["name"], dish["carbs_g"], dish["weight_g"], dish["left_g"]), ("Topf", 140, None, None))
        with self.assertRaises(ValueError):
            prepared.take({"id": dish_id, "grams": 100})  # no weight of the pot
        with self.assertRaises(ValueError):
            prepared.take({"id": dish_id, "portions": 3})  # more than the pot
        self.assertEqual(prepared.finish({"id": dish_id}), {"dishes": []})

    def test_cooking_ahead_tells_the_agent_to_estimate_the_whole_pot(self):
        answer = {"data": {**POT, "dish_name": "Chili", "reasoning": "", "question": ""}, "sources": [], "usage": {}}
        with (
            patch.dict(os.environ, {"ANTHROPIC_API_KEY": "a-key"}),
            patch.object(llm, "run", return_value=answer) as complete,
        ):
            agent.estimate({"text": "Chili", "prepare": True})
            self.assertIn(meal_agent.PREPARE_NOTE, complete.call_args.args[3][0]["text"])
            agent.estimate({"text": "Chili"})
            self.assertNotIn(meal_agent.PREPARE_NOTE, complete.call_args.args[3][0]["text"])


if __name__ == "__main__":
    unittest.main()
