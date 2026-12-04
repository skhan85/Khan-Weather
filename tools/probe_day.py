#!/usr/bin/env python3
"""One-off probe: observed vs forecast temperatures around Milton for one local day (default today).
Prints ECCC SWOB hourly readings + maxima, Open-Meteo per-model hours (past_days), and the relay's
forward-log snapshots (Netatmo, Google, models) for that day.  python3 probe_day.py [YYYY-MM-DD]"""
import json, sys, time, urllib.parse, urllib.request
from collections import defaultdict
from datetime import datetime, timedelta, timezone

LAT, LON = 43.5183, -79.8774
TZ = timezone(timedelta(hours=-5))
DAY = sys.argv[1] if len(sys.argv) > 1 else datetime.now(TZ).date().isoformat()
d0 = datetime.fromisoformat(DAY).replace(tzinfo=TZ)
d1 = d0 + timedelta(days=1)
import os
WIN = os.environ.get("WIN", "20")


def get(url, tries=4):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-probe"})
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.loads(r.read())
        except Exception as e:  # noqa: BLE001
            print("  retry", i, url[:90], e, file=sys.stderr)
            time.sleep(3 * (i + 1))
    return None


def loc(ts):
    return datetime.fromtimestamp(ts, TZ).strftime("%H:%M")


print(f"== ECCC SWOB {DAY} (local EST) ==")
rng = f"{d0.astimezone(timezone.utc):%Y-%m-%dT%H:%M:%SZ}/{min(d1, datetime.now(timezone.utc)).astimezone(timezone.utc):%Y-%m-%dT%H:%M:%SZ}"
by = defaultdict(list)
for off in range(0, 10000, 2000):
    q = {"bbox": f"{LON-0.45},{LAT-0.35},{LON+0.55},{LAT+0.25}", "datetime": rng, "f": "json",
         "limit": 2000, "offset": off}
    d = get("https://api.weather.gc.ca/collections/swob-realtime/items?" + urllib.parse.urlencode(q))
    feats = (d or {}).get("features", [])
    for f in feats:
        p = f["properties"]
        name = p.get("stn_nam-value") or p.get("stn_nam")
        t = p.get("air_temp")
        t = float(t) if isinstance(t, (int, float)) or (isinstance(t, str) and t.replace(".", "", 1).lstrip("-").isdigit()) else None
        tm = p.get("date_tm-value")
        if name and tm:
            mx = [float(p[k]) for k in p if k.startswith("max_air_temp") and not k.endswith(("-uom", "-qa")) and str(p[k]).replace(".", "", 1).lstrip("-").isdigit()]
            by[name].append((tm, t, [m for m in mx if m is not None], f["geometry"]["coordinates"][:2]))
    if len(feats) < 2000:
        break
for name, rows in sorted(by.items()):
    rows.sort(key=lambda r: r[0])
    temps = [r[1] for r in rows if isinstance(r[1], (int, float))]
    mxs = [m for r in rows for m in r[2] if isinstance(m, (int, float))]
    c = rows[0][3]
    print(f"{name:32s} ({c[1]:.3f},{c[0]:.3f}) n={len(rows)} maxT={max(temps) if temps else None} "
          f"maxReported={max(mxs) if mxs else None} last={rows[-1][0][11:16]}Z {rows[-1][1]}")
    hourly = [f"{r[0][11:13]}Z:{r[1]}" for r in rows if r[0][14:16] == "00"]
    print("   ", " ".join(hourly))

print(f"\n== Open-Meteo models (past_days=1), {DAY} local ==")
models = "best_match,gem_seamless,gem_hrdps_continental,gfs_seamless,gfs_hrrr,ncep_nbm_conus,ecmwf_ifs025,ecmwf_ifs,ecmwf_aifs025_single,icon_seamless,ukmo_seamless,meteofrance_seamless"
q = {"latitude": LAT, "longitude": LON, "hourly": "temperature_2m", "models": models, "past_days": 2,
     "forecast_days": 2, "timezone": "America/Toronto", "daily": "temperature_2m_max"}
d = get("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
if d:
    h = d["hourly"]
    times = h["time"]
    for k, v in h.items():
        if k == "time":
            continue
        pts = [(t, x) for t, x in zip(times, v) if t.startswith(DAY) and x is not None]
        if pts:
            mx = max(pts, key=lambda p: p[1])
            print(f"{k:45s} max {mx[1]:5.1f} at {mx[0][11:16]}  " + " ".join(f"{t[11:13]}:{x:.1f}" for t, x in pts[6:22]))
    dd = d.get("daily", {})
    for k, v in dd.items():
        if k != "time" and DAY in dd["time"]:
            print("daily", k, v[dd["time"].index(DAY)])

print(f"\n== Relay forward log {DAY} ==")
try:
    req = urllib.request.Request(f"https://weather-relay.khanofmilton.ca/v1/forecast-log?since={int(d0.timestamp()) - 3 * 3600}",
                                 headers={"User-Agent": "khan-weather-probe"})
    body = urllib.request.urlopen(req, timeout=60).read().decode()
    snaps = [json.loads(l) for l in body.splitlines() if l.strip().startswith("{")]
except Exception as e:  # noqa: BLE001
    print("relay log failed", e)
    snaps = []
for s in snaps:
    if isinstance(s, str):
        s = json.loads(s)
    f = s["fetched"]
    parts = []
    for k, v in sorted(s.get("sources", {}).items()):
        if k == "netatmo":
            parts.append("NETATMO=" + ",".join(f"{r[1]}@{r[0]}km" for r in v))
            continue
        t = [r[1] for r in v if d0.timestamp() <= r[0] < d1.timestamp() and r[1] is not None]
        nowv = [r[1] for r in v if abs(r[0] - f) < 1800 and r[1] is not None]
        if t:
            parts.append(f"{k.split(':')[-1][:9]}={max(t):.1f}" + (f"/{nowv[0]:.1f}" if nowv else ""))
    print(datetime.fromtimestamp(f, TZ).strftime("%d %H:%M"), " ".join(parts))

print("\n== Relay netatmo now ==")
print(json.dumps(get(f"https://weather-relay.khanofmilton.ca/v1/netatmo?lat={LAT}&lon={LON}"))[:3000])

print("\n== Rain check: Open-Meteo 15-min + hourly precipitation, evening ==")
for model in ["best_match", "gfs_hrrr", "gem_hrdps_continental", "ncep_nbm_conus"]:
    q = {"latitude": LAT, "longitude": LON, "minutely_15": "precipitation", "hourly": "precipitation,precipitation_probability",
         "models": model, "past_days": 1, "forecast_days": 1, "timezone": "America/Toronto", "past_minutely_15": 24,
         "forecast_minutely_15": 16}
    d = get("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
    if not d:
        continue
    m = d.get("minutely_15", {})
    print(model, "15min:", " ".join(f"{t[11:16]}:{p}" for t, p in zip(m.get("time", []), m.get("precipitation", []))
                                    if p is not None and t >= f"{DAY}T{WIN}:00"))
    h = d.get("hourly", {})
    print(model, "hourly:", " ".join(f"{t[11:13]}:{p}/{pp}" for t, p, pp in zip(h["time"], h["precipitation"], h.get("precipitation_probability", [None] * 99))
                                     if t >= f"{DAY}T{int(WIN)-1:02d}:00" and t <= (d1 + timedelta(hours=3)).strftime("%Y-%m-%dT%H:%M")))
models2 = "gem_seamless,gem_hrdps_continental,gfs_seamless,gfs_hrrr,ncep_nbm_conus,ecmwf_ifs,ecmwf_aifs025_single,icon_seamless,ukmo_seamless"
q = {"latitude": LAT, "longitude": LON, "hourly": "precipitation", "models": models2, "past_days": 1, "forecast_days": 2,
     "timezone": "America/Toronto"}
d = get("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
if d:
    h = d["hourly"]
    for k, v in h.items():
        if k != "time":
            print(f"{k:40s}", " ".join(f"{t[8:13]}:{x}" for t, x in zip(h["time"], v) if f"{DAY}T{WIN}" <= t <= (d1 + timedelta(hours=4)).strftime("%Y-%m-%dT%H")))

print("\n== SWOB precip/present weather since 01Z ==")
end = datetime.now(timezone.utc)
q = {"bbox": f"{LON-0.45},{LAT-0.35},{LON+0.55},{LAT+0.25}", "f": "json", "limit": 3000,
     "datetime": f"{(end - timedelta(hours=int(os.environ.get("SWOB_H", "3")))):%Y-%m-%dT%H:%M:%SZ}/{end:%Y-%m-%dT%H:%M:%SZ}"}
d = get("https://api.weather.gc.ca/collections/swob-realtime/items?" + urllib.parse.urlencode(q))
rows = defaultdict(list)
for f in (d or {}).get("features", []):
    p = f["properties"]
    keys = {k: v for k, v in p.items() if any(s in k for s in ("pcpn", "rnfl", "prsnt_wx", "precip")) and not k.endswith(("-uom", "-qa"))}
    rows[p.get("stn_nam-value")].append((p.get("date_tm-value", "")[11:16], p.get("air_temp"), keys))
for n, r in sorted(rows.items(), key=lambda x: str(x[0])):
    r.sort(key=lambda x: x[0])
    print(n)
    for x in r:
        if x[0].endswith("0") and (x[0][3:] in ("00", "15", "30", "45")):
            print("   ", x[0], x[1], {k: v for k, v in x[2].items() if v not in (None, "", "MSNG")})

print("\n== Relay nowcast + netatmo gauges now ==")
for path in ("v1/nowcast", "v1/netatmo"):
    try:
        req = urllib.request.Request(f"https://weather-relay.khanofmilton.ca/{path}?lat={LAT}&lon={LON}",
                                     headers={"User-Agent": "khan-weather-probe"})
        print(path, urllib.request.urlopen(req, timeout=60).read().decode()[:2500])
    except Exception as e:  # noqa: BLE001
        print(path, "failed", e)

print("\n== ECCC radar RRAI at Milton (GetFeatureInfo), recent frames ==")
now = datetime.now(timezone.utc).replace(second=0, microsecond=0)
now -= timedelta(minutes=now.minute % 6)
for layer in ("RADAR_1KM_RRAI", "Radar_1km_RainPrecipRate"):
    out = []
    for k in range(0, 40):
        t = now - timedelta(minutes=6 * k)
        q = {"service": "WMS", "version": "1.3.0", "request": "GetFeatureInfo", "layers": layer, "query_layers": layer,
             "crs": "EPSG:4326", "bbox": f"{LAT-0.1},{LON-0.1},{LAT+0.1},{LON+0.1}", "width": 21, "height": 21,
             "i": 10, "j": 10, "info_format": "application/json", "time": t.strftime("%Y-%m-%dT%H:%M:00Z")}
        d = get("https://geo.weather.gc.ca/geomet?" + urllib.parse.urlencode(q), tries=1)
        vals = [f["properties"].get("value") for f in (d or {}).get("features", [])]
        out.append(f"{loc(t.timestamp())}:{vals}")
    print(layer, " ".join(reversed(out)))

print("\n== Relay endpoints raw ==")
for path in ("v1/nowcast", "v1/reports", "v1/bundle"):
    try:
        req = urllib.request.Request(f"https://weather-relay.khanofmilton.ca/{path}?lat={LAT}&lon={LON}",
                                     headers={"User-Agent": "khan-weather-probe"})
        print(path, urllib.request.urlopen(req, timeout=60).read().decode()[:4000])
    except Exception as e:  # noqa: BLE001
        print(path, "failed", e)
