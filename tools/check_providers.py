#!/usr/bin/env python3
"""Health check for upstream weather providers used by Khan Weather.

Probes Open-Meteo, Environment Canada (climate-daily & GeoMet), RainViewer, and
IEM METARs, verifying HTTP 200 and expected JSON keys. Run with `--live` in CI or
manually; unit tests mock `fetch_json`.
"""
import argparse
import json
import sys
import time
import urllib.error
import urllib.request

UA = "KhanWeather-healthcheck/1 (github.com/skhan85/Khan-Weather)"

PROVIDERS = [
    {
        "id": "open_meteo_forecast",
        "name": "Open-Meteo Forecast",
        "url": "https://api.open-meteo.com/v1/forecast?latitude=43.5183&longitude=-79.8774&current=temperature_2m&forecast_days=1",
        "check": lambda d: isinstance(d, dict) and "current" in d and "temperature_2m" in d["current"],
    },
    {
        "id": "open_meteo_aq",
        "name": "Open-Meteo Air Quality",
        "url": "https://air-quality-api.open-meteo.com/v1/air-quality?latitude=43.5183&longitude=-79.8774&current=us_aqi&forecast_days=1",
        "check": lambda d: isinstance(d, dict) and "current" in d,
    },
    {
        "id": "eccc_climate_daily",
        "name": "Environment Canada Climate Daily",
        "url": "https://api.weather.gc.ca/collections/climate-daily/items?f=json&bbox=-80.5,43.2,-79.3,43.9&limit=1",
        "check": lambda d: isinstance(d, dict) and isinstance(d.get("features"), list),
    },
    {
        "id": "rainviewer",
        "name": "RainViewer Radar Index",
        "url": "https://api.rainviewer.com/public/weather-maps.json",
        "check": lambda d: isinstance(d, dict) and isinstance(d.get("radar"), dict) and bool(d["radar"].get("past")),
    },
    {
        "id": "iem_metar",
        "name": "IEM METAR (CYYZ)",
        "url": "https://mesonet.agron.iastate.edu/api/1/obhistory.json?station=CYYZ&network=CA_ON_ASOS",
        "check": lambda d: isinstance(d, dict) and "data" in d,
    },
]


def fetch_json(url, timeout=12):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        status = getattr(resp, "status", 200)
        body = resp.read().decode("utf-8", errors="replace")
    return status, json.loads(body)


def check_all(fetcher=fetch_json, timeout=12):
    results = []
    for p in PROVIDERS:
        t0 = time.monotonic()
        try:
            status, data = fetcher(p["url"], timeout=timeout)
            ms = int((time.monotonic() - t0) * 1000)
            ok = (200 <= status < 300) and bool(p["check"](data))
            results.append({
                "id": p["id"],
                "name": p["name"],
                "ok": ok,
                "status": status,
                "latency_ms": ms,
                "error": None if ok else "unexpected_schema",
            })
        except Exception as exc:
            ms = int((time.monotonic() - t0) * 1000)
            results.append({
                "id": p["id"],
                "name": p["name"],
                "ok": False,
                "status": None,
                "latency_ms": ms,
                "error": str(exc),
            })
    return results


def format_markdown(results):
    lines = ["| Provider | Status | Latency | Detail |", "|---|---|---|---|"]
    for r in results:
        badge = "OK" if r["ok"] else "BROKEN"
        detail = str(r["status"]) if r["ok"] else (r["error"] or "failed")
        lines.append(f"| {r['name']} | {badge} | {r['latency_ms']} ms | {detail} |")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description="Check Khan Weather upstream providers")
    parser.add_argument("--live", action="store_true", help="Actually query live endpoints")
    parser.add_argument("--json", action="store_true", help="Emit JSON summary")
    parser.add_argument("--timeout", type=int, default=12)
    args = parser.parse_args()

    if not args.live:
        print(f"Configured {len(PROVIDERS)} provider checks. Pass --live to query endpoints.")
        return 0

    results = check_all(timeout=args.timeout)
    if args.json:
        print(json.dumps(results, indent=2))
    else:
        print(format_markdown(results))
    broken = [r for r in results if not r["ok"]]
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
