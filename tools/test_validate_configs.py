#!/usr/bin/env python3
"""Unit tests for tools/validate_configs.py."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import validate_configs as vc  # noqa: E402


class ValidateConfigsTests(unittest.TestCase):
    def test_repo_configs_are_valid(self):
        errors = vc.validate_all()
        self.assertEqual(errors, [], f"Repo config errors: {errors}")

    def test_blend_regions_catches_bad_weights_and_unknown_model(self):
        bad = {
            "regions": [{
                "id": "test",
                "name": "Test",
                "boxes": [[10, 20, -50, -40]],
                "models": ["unknown_model"],
                "byDay": [{"canada": 0.5}],
            }],
            "global": {"byDay": [{"europe": 1.0}]},
        }
        errs = vc.validate_blend_regions(bad)
        self.assertTrue(any("unknown models" in e for e in errs))
        self.assertTrue(any("weights sum" in e for e in errs))

    def test_mos_stations_catches_duplicate_and_out_of_bounds(self):
        bad = {"stations": [["KORD", 41.98, -87.9], ["KORD", 95.0, -87.9]]}
        errs = vc.validate_mos_stations(bad)
        self.assertTrue(any("duplicate ICAO" in e for e in errs))
        self.assertTrue(any("invalid coords" in e for e in errs))

    def test_parity_cases_catches_missing_section(self):
        errs = vc.validate_parity_cases({"wmoCode": [{"code": 0, "condition": "clear"}]})
        self.assertTrue(any("howWeDid" in e for e in errs))


if __name__ == "__main__":
    unittest.main(verbosity=2)
