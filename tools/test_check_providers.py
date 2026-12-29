#!/usr/bin/env python3
"""Unit tests for tools/check_providers.py using mocked HTTP responses."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_providers as cp  # noqa: E402


class CheckProvidersTests(unittest.TestCase):
    def test_all_providers_pass_with_valid_payloads(self):
        def fake_fetch(url, timeout=12):
            if "air-quality" in url:
                return 200, {"current": {"us_aqi": 25}}
            if "open-meteo" in url:
                return 200, {"current": {"temperature_2m": 4.2}}
            if "weather.gc.ca" in url:
                return 200, {"features": [{"id": "1"}]}
            if "rainviewer" in url:
                return 200, {"radar": {"past": [{"time": 123}]}}
            if "mesonet" in url:
                return 200, {"data": []}
            return 404, {}

        results = cp.check_all(fetcher=fake_fetch)
        self.assertEqual(len(results), len(cp.PROVIDERS))
        self.assertTrue(all(r["ok"] for r in results), results)

    def test_broken_provider_is_flagged(self):
        def fake_fetch(url, timeout=12):
            if "rainviewer" in url:
                raise TimeoutError("timed out")
            if "open-meteo" in url and "air-quality" not in url:
                return 200, {"unexpected": True}
            return 200, {"current": {"us_aqi": 10}, "features": [], "radar": {"past": [1]}, "data": []}

        results = cp.check_all(fetcher=fake_fetch)
        by_id = {r["id"]: r for r in results}
        self.assertFalse(by_id["rainviewer"]["ok"])
        self.assertIn("timed out", by_id["rainviewer"]["error"])
        self.assertFalse(by_id["open_meteo_forecast"]["ok"])
        self.assertEqual(by_id["open_meteo_forecast"]["error"], "unexpected_schema")


if __name__ == "__main__":
    unittest.main(verbosity=2)
