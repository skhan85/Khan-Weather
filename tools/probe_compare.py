#!/usr/bin/env python3
"""One-off: how long each request behind Compare models takes (Open-Meteo models, relay consensus)."""
import time, urllib.error, urllib.parse, urllib.request

LAT, LON = 43.5183, -79.8774
UA = "KhanWeather/0.1 (github.com/skhan85/Khan-Weather)"
FULL = ["best_match", "gem_seamless", "gem_hrdps_continental", "gfs_seamless", "gfs_hrrr", "ecmwf_ifs025",
        "ukmo_seamless", "icon_seamless", "ecmwf_aifs025_single", "ncep_nbm_conus", "ecmwf_ifs"]
DAILY = "weather_code,temperature_2m_max,temperature_2m_min,rain_sum,showers_sum,snowfall_sum"


def get(url, timeout=40):
    t0 = time.time()
    try:
        r = urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=timeout)
        body = r.read()
        return 200, time.time() - t0, body
    except urllib.error.HTTPError as e:
        return e.code, time.time() - t0, e.read()
    except Exception as e:  # noqa: BLE001
        return None, time.time() - t0, str(e).encode()


om = "https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(
    {"latitude": LAT, "longitude": LON, "daily": DAILY, "models": ",".join(FULL), "timezone": "auto",
     "timeformat": "unixtime", "forecast_days": 10})
cons = f"https://weather-relay.khanofmilton.ca/v1/consensus?lat={LAT:.4f}&lon={LON:.4f}"
for i in range(4):
    for name, url in [("open-meteo models", om), ("relay consensus", cons)]:
        code, dt, body = get(url)
        print(f"try {i+1} {name}: HTTP {code} in {dt:.2f}s, {len(body)} bytes", flush=True)
    time.sleep(20)
code, dt, body = get(cons)
print("consensus body:", body[:1500].decode(errors="replace"))
