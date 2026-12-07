#!/usr/bin/env python3
"""Snow-shower probe near Milton: 5-point ECCC radar (as the app samples it) for the last hour, and the
models' rain/snow and humidity for the hours around now."""
import json, math, time, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

LAT, LON = 43.5183, -79.8774
TZ = timezone(timedelta(hours=-5))


def js(url, timeout=20):
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-probe"})
        return json.loads(urllib.request.urlopen(req, timeout=timeout).read().decode())
    except Exception as e:  # noqa: BLE001
        print("  failed", url[:90], e, flush=True)
        return None


def sample(layer, lat, lon, t):
    d = 0.01
    q = {"service": "WMS", "version": "1.3.0", "request": "GetFeatureInfo", "layers": layer, "query_layers": layer,
         "crs": "EPSG:4326", "bbox": f"{lat-d:.4f},{lon-d:.4f},{lat+d:.4f},{lon+d:.4f}", "width": 3, "height": 3,
         "i": 1, "j": 1, "info_format": "application/json", "time": t.strftime("%Y-%m-%dT%H:%M:00Z")}
    r = js("https://geo.weather.gc.ca/geomet?" + urllib.parse.urlencode(q), 15)
    f = (r or {}).get("features") or []
    return round(f[0]["properties"].get("value") or 0, 3) if f else None


dLat = 2 / 111.0
dLon = 2 / (111.0 * math.cos(LAT * math.pi / 180))
pts = [(LAT, LON), (LAT + dLat, LON), (LAT - dLat, LON), (LAT, LON + dLon), (LAT, LON - dLon)]
now = datetime.now(timezone.utc).replace(second=0, microsecond=0)
now -= timedelta(minutes=now.minute % 6)
for k in range(14, -1, -1):
    t = now - timedelta(minutes=6 * k)
    row = []
    for layer in ("RADAR_1KM_RRAI", "RADAR_1KM_RSNO"):
        row.append(layer[-4:] + " " + " ".join(str(sample(layer, a, b, t)) for a, b in pts))
    print(t.strftime("%H:%MZ"), datetime.fromtimestamp(t.timestamp(), TZ).strftime("%H:%M"), " | ".join(row), flush=True)

for attempt in range(4):
    q = {"latitude": 43.52, "longitude": -79.88,
         "hourly": "temperature_2m,relative_humidity_2m,dew_point_2m,rain,showers,snowfall,precipitation,weather_code,freezing_level_height",
         "models": "gem_seamless,gem_hrdps_continental,ecmwf_ifs025,gfs_seamless,icon_seamless,ukmo_seamless",
         "past_hours": 4, "forecast_hours": 4, "timezone": "America/Toronto"}
    d = js("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
    if d:
        h = d["hourly"]
        for i, t in enumerate(h["time"]):
            print(t[11:16], " ".join(f"{k.replace('_2m','')}={h[k][i]}" for k in sorted(h) if k != "time" and h[k][i] not in (None, 0, 0.0)), flush=True)
        break
    time.sleep(20)
