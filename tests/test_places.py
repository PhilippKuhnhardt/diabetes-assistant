import unittest

from app import places


class PlaceRuleTests(unittest.TestCase):
    # The suggestion itself is tested in core/diabetes-core/tests/rules/places.rs.
    def test_spot_and_name_validation(self):
        self.assertEqual(places.validate_name("  Kantine   Nord "), "Kantine Nord")
        with self.assertRaises(ValueError):
            places.validate_name(" ")
        self.assertEqual(places.validate_spot({"lat": 49, "lon": 8.4}), {"lat": 49, "lon": 8.4})
        self.assertEqual(places.validate_spot({"coordinates": " 49.0069, 8.4037 "}), {"lat": 49.0069, "lon": 8.4037})
        for bad in ({"lat": None, "lon": 8.4}, {"coordinates": "49.0069"}, {"coordinates": "Kantine, Nord"}):
            with self.assertRaises(ValueError):
                places.validate_spot(bad)


if __name__ == "__main__":
    unittest.main()
