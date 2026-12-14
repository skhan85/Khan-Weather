#!/usr/bin/env python3
"""One-off: the exact Open-Meteo requests behind Compare models for Milton (status, time, error body),
and each model's hours for Monday morning (rain, snow, temperature)."""
import json, time, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

LAT, LON = 43.52, -79.88
TZ = timezone(timedelta(hours=-5))
FULL = ["best_match", "gem_seamless", "gem_hrdps_continental", "gfs_seamless", "gfs_hrrr", "ecmwf_ifs025",
        "ukmo_seamless", "icon_seamless", "ecmwf_aifs025_single", "ncep_nbm_conus", "ecmwf_ifs"]
CORE = ["best_match", "gem_seamless", "gfs_seamless", "ecmwf_ifs025", "icon_seamless"]
DAILY = "weather_code,temperature_2m_max,temperature_2m_min,rain_sum,showers_sum,snowfall_sum"


def get(url, timeout=60, ua="khan-weather-probe"):
    t0 = time.time()
    try:
        req = urllib.request.Request(url, headers={"User-Agent": ua})
        body = urllib.request.urlopen(req, timeout=timeout).read()
        return 200, time.time() - t0, body
    except urllib.error.HTTPError as e:
        return e.code, time.time() - t0, e.read()
    except Exception as e:  # noqa: BLE001
        return None, time.time() - t0, str(e).encode()


def compare_url(models, days=10):
    q = {"latitude": LAT, "longitude": LON, "daily": DAILY, "models": ",".join(models), "timezone": "auto",
         "timeformat": "unixtime", "forecast_days": days}
    return "https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q)


print("## Compare models requests", flush=True)
for label, models in [("full", FULL), ("core", CORE)]:
    for i in range(2):
        code, dt, body = get(compare_url(models))
        print(f"{label} try {i+1}: HTTP {code} in {dt:.1f}s, {len(body)} bytes", flush=True)
        if code != 200:
            print("   body:", body[:400].decode(errors="replace"), flush=True)
        else:
            d = json.loads(body)["daily"]
            empty = [m for m in models if all(v is None for v in d.get(f"temperature_2m_max_{m}", d.get("temperature_2m_max", [None])))]
            print("   models with no highs at all:", empty, flush=True)
APP_UA = "KhanWeather/0.1 (github.com/skhan85/Khan-Weather)"
for label, models in [("full, app UA", FULL), ("core, app UA", CORE)]:
    code, dt, body = get(compare_url(models), ua=APP_UA)
    print(f"{label}: HTTP {code} in {dt:.1f}s", "" if code == 200 else body[:400].decode(errors="replace"), flush=True)
for m in FULL:
    code, dt, body = get(compare_url([m]))
    print(f"single {m}: HTTP {code} in {dt:.1f}s" + ("" if code == 200 else " " + body[:200].decode(errors="replace")), flush=True)

import sys
if "--skip-hours" in sys.argv: FULL_H = []
print("\n## Monday morning hours (local), per model", flush=True)
HOURLY = "temperature_2m,rain,showers,snowfall,weather_code,freezing_level_height"
q = {"latitude": LAT, "longitude": LON, "hourly": HOURLY, "models": ",".join(FULL), "timezone": "America/Toronto",
     "start_hour": "2026-12-14T03:00", "end_hour": "2026-12-14T12:00"}
code, dt, body = get("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
print(f"hourly: HTTP {code} in {dt:.1f}s", flush=True)
if code == 200:
    h = json.loads(body)["hourly"]
    for m in FULL:
        print(f"\n{m}: time temp rain showers snow(cm) code frzlvl(m)")
        for i, t in enumerate(h["time"]):
            vals = [h.get(f"{f}_{m}", [None] * len(h["time"]))[i] for f in HOURLY.split(",")]
            print("  ", t[11:16], *vals)
else:
    print(body[:400].decode(errors="replace"))

print("\n## Relay forecast-log snapshots since 6 PM Toronto: errors per source", flush=True)
code, dt, body = get("https://weather-relay.khanofmilton.ca/v1/forecast-log?since=1797210000")
print(f"relay: HTTP {code} in {dt:.1f}s", flush=True)
if code == 200:
    for line in body.decode().splitlines():
        try:
            s = json.loads(line)
        except Exception:
            continue
        when = datetime.fromtimestamp(s["fetched"], TZ).strftime("%H:%M")
        print(" ", when, "sources:", sorted(s.get("sources", {})), "errors:", s.get("errors"), flush=True)
else:
    print(body[:300].decode(errors="replace"))
