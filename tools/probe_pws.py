"""One-off probe: which free station networks have stations near Milton, ON (and other family places)."""
import json, math, time, urllib.request, urllib.parse, sys

PLACES = {"Milton centre": (43.51, -79.88), "Milton south (phone 6 Dec)": (43.48, -79.86)}

def get(url, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-probe", **(headers or {})})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())

def km(a, b, c, d):
    p = math.pi / 180
    x = (d - b) * p * math.cos((a + c) / 2 * p); y = (c - a) * p
    return 6371 * math.hypot(x, y)

def section(name, fn):
    print(f"\n=== {name} ===")
    for place, (lat, lon) in PLACES.items():
        try:
            rows = fn(lat, lon)
            rows.sort(key=lambda r: r[0])
            n5 = sum(1 for r in rows if r[0] <= 5); n10 = sum(1 for r in rows if r[0] <= 10)
            print(f"{place}: {len(rows)} total, {n5} within 5 km, {n10} within 10 km")
            for r in rows[:8]:
                print("   ", " | ".join(str(x) for x in r))
        except Exception as e:
            print(f"{place}: ERROR {e!r}")

def ambient(lat, lon):
    dl, dn = 0.15, 0.2
    q = {"$publicBox[0][0]": lon - dn, "$publicBox[0][1]": lat - dl, "$publicBox[1][0]": lon + dn,
         "$publicBox[1][1]": lat + dl, "$limit": 100}
    d = get("https://lightning.ambientweather.net/devices?" + urllib.parse.urlencode(q))
    out = []
    for s in d.get("data", []):
        info = s.get("info", {}); c = info.get("coords", {}); c = c.get("coords", c)
        ld = s.get("lastData", {})
        if "lat" not in c: continue
        age = round((time.time() * 1000 - ld.get("dateutc", 0)) / 60000)
        t = ld.get("tempf"); tc = round((t - 32) / 1.8, 1) if t is not None else None
        if age > 120: continue
        out.append((round(km(lat, lon, c["lat"], c["lon"]), 1), f'{c["lat"]:.4f},{c["lon"]:.4f}', info.get("name"), f"{tc}C", f"{ld.get('humidity')}%", f"{age} min"))
    return out

def sensor_community(lat, lon):
    d = get(f"https://data.sensor.community/airrohr/v1/filter/area={lat},{lon},15")
    out = {}
    for s in d:
        vals = {v["value_type"]: v["value"] for v in s.get("sensordatavalues", [])}
        if "temperature" not in vals: continue
        L = s["location"]
        out[s["sensor"]["id"]] = (round(km(lat, lon, float(L["latitude"]), float(L["longitude"])), 1),
                                  s["sensor"]["sensor_type"]["name"], vals.get("temperature"), s.get("timestamp"), "indoor" if L.get("indoor") else "outdoor")
    return list(out.values())

def weatherxm(lat, lon):
    out = []
    global CELLS
    for path in ["https://api.weatherxm.com/api/v1/cells"]:
        if "CELLS" not in globals(): CELLS = get(path)
        cells = CELLS
        near = [c for c in cells if km(lat, lon, c["center"]["lat"], c["center"]["lon"]) <= 15]
        for c in near:
            time.sleep(3)
            devs = get(f"https://api.weatherxm.com/api/v1/cells/{c['index']}/devices")
            for dv in devs:
                cw = dv.get("current_weather") or {}
                loc = dv.get("location") or c["center"]
                if not dv.get("isActive"): continue
                out.append((round(km(lat, lon, loc["lat"], loc["lon"]), 1), f'{loc["lat"]:.4f},{loc["lon"]:.4f}', dv.get("name"), cw.get("temperature"), cw.get("humidity"), cw.get("timestamp"), dv.get("bundle", {}).get("name"), json.dumps({k: dv.get(k) for k in ("metrics", "location_validated", "qod", "pol") if k in dv})[:200]))
    return out

section("Ambient Weather Network (open endpoint, no key)", ambient)
section("WeatherXM public explorer API (no key)", weatherxm)
