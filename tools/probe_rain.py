#!/usr/bin/env python3
"""Quick rain probe near Milton for the last few hours: relay nowcast/bundle/reports, Open-Meteo
15-minute + hourly rain (default model and HRDPS/HRRR), ECCC radar at the spot, METARs."""
import json, sys, time, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

LAT, LON = 43.5183, -79.8774
TZ = timezone(timedelta(hours=-5))
R = "https://weather-relay.khanofmilton.ca"


def raw(url, timeout=25):
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-probe"})
        return urllib.request.urlopen(req, timeout=timeout).read().decode()
    except Exception as e:  # noqa: BLE001
        return f"FAILED {e}"


def js(url, timeout=25):
    b = raw(url, timeout)
    try:
        return json.loads(b)
    except Exception:  # noqa: BLE001
        print("  bad", url[:100], b[:200], flush=True)
        return None


def loc(ts):
    return datetime.fromtimestamp(ts, TZ).strftime("%H:%M")


print("== relay ==", flush=True)
for p in ("v1/nowcast", "v1/reports"):
    print(p, raw(f"{R}/{p}?lat={LAT}&lon={LON}")[:3000], flush=True)
b = js(f"{R}/v1/bundle?lat={LAT}&lon={LON}")
if b:
    print("bundle keys", list(b.keys()), flush=True)
    for k in ("nowcast", "reports", "radar"):
        if k in b:
            print("bundle", k, json.dumps(b[k])[:2500], flush=True)
    gh = (b.get("googleHourly") or b.get("google_hourly") or {})
    for h in (gh.get("hours") or [])[:6]:
        print("google", loc(h["epoch"]), h.get("pop"), h.get("precip_mm"), flush=True)

print("\n== Open-Meteo ==", flush=True)
for model in ("best_match", "gem_hrdps_continental", "gfs_hrrr", "gem_seamless", "ecmwf_ifs025"):
    q = {"latitude": round(LAT, 2), "longitude": round(LON, 2), "minutely_15": "precipitation,rain",
         "hourly": "precipitation,precipitation_probability,relative_humidity_2m,weather_code,cloud_cover",
         "current": "precipitation,rain,weather_code,relative_humidity_2m",
         "models": model, "past_minutely_15": 16, "forecast_minutely_15": 12, "past_hours": 4, "forecast_hours": 5,
         "timezone": "America/Toronto"}
    d = js("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
    if not d:
        continue
    m = d.get("minutely_15", {})
    print(model, "current", d.get("current"), flush=True)
    print(model, "15min", " ".join(f"{t[11:16]}:{p}" for t, p in zip(m.get("time", []), m.get("precipitation", []))), flush=True)
    h = d.get("hourly", {})
    print(model, "hourly", " ".join(f"{t[11:13]}:{p}/{pp}%/rh{rh}/wc{wc}/cc{cc}" for t, p, pp, rh, wc, cc in zip(
        h["time"], h["precipitation"], h["precipitation_probability"], h["relative_humidity_2m"], h["weather_code"], h["cloud_cover"])), flush=True)

print("\n== ECCC radar at spot (RRAI dBZ, 4 points) ==", flush=True)
now = datetime.now(timezone.utc).replace(second=0, microsecond=0)
now -= timedelta(minutes=now.minute % 6)
start = datetime(2026, 12, 4, 17, 30, tzinfo=timezone.utc)
t = start
while t <= now:
    q = {"service": "WMS", "version": "1.3.0", "request": "GetFeatureInfo", "layers": "RADAR_1KM_RRAI",
         "query_layers": "RADAR_1KM_RRAI", "crs": "EPSG:4326", "bbox": f"{LAT-0.2},{LON-0.2},{LAT+0.2},{LON+0.2}",
         "width": 41, "height": 41, "i": 20, "j": 20, "info_format": "application/json", "feature_count": 5,
         "time": t.strftime("%Y-%m-%dT%H:%M:00Z")}
    d = js("https://geo.weather.gc.ca/geomet?" + urllib.parse.urlencode(q), timeout=15)
    vals = [f.get("properties") for f in (d or {}).get("features", [])]
    print(t.strftime("%H:%MZ"), loc(t.timestamp()), json.dumps(vals)[:300], flush=True)
    t += timedelta(minutes=12)

print("\n== METAR ==", flush=True)
print(raw("https://aviationweather.gov/api/data/metar?ids=CYYZ,CYHM,CYKZ,CZBA,CYTZ&hours=4&format=raw")[:4000], flush=True)
