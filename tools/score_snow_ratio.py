#!/usr/bin/env python3
"""How many centimetres of snow does a millimetre of water make? Scores snow amounts against snow reports.

The app has two ways to turn a forecast into snow centimetres, and they disagree by about 2x:

  om   Open-Meteo's own snowfall (7 cm per 10 mm of water, a 7:1 ratio). Used when a model calls
       the hour snow.
  r14  water / 0.7 (14:1). Used when the app turns an hour's water into snow itself
       (setPrecipitationType, mixed hours, the Android twin).

This also tries a plain 10:1 (r10) and a temperature-based ratio (rT), and prints the single
ratio that would have matched the reports best.

- Reports: daily snowfall (inches, midnight to midnight local standard time) at first-order
  airports around the Great Lakes and the US northeast, from ACIS (data.rcc-acis.org). Canadian
  climate stations mostly stopped measuring snowfall, so these airports stand in for Ontario.
- Forecast: Open-Meteo's Historical Forecast archive (the first hours of each run strung
  together), hourly precipitation, snowfall and temperature for the airport.

A day counts when the report is not missing and either the report is at least 1 cm or the
forecast put at least 1 mm of water into snow hours.

  python3 score_snow_ratio.py
"""
import json, statistics, sys, time, urllib.parse, urllib.request
from collections import defaultdict

STATIONS = {  # ACIS sid: (name, lat, lon, tz)
    "BUF": ("Buffalo", 42.94, -78.74, "America/New_York"),
    "ROC": ("Rochester", 43.12, -77.68, "America/New_York"),
    "SYR": ("Syracuse", 43.11, -76.10, "America/New_York"),
    "ERI": ("Erie", 42.08, -80.18, "America/New_York"),
    "CLE": ("Cleveland", 41.41, -81.85, "America/New_York"),
    "DTW": ("Detroit", 42.23, -83.33, "America/Detroit"),
    "GRR": ("Grand Rapids", 42.88, -85.52, "America/Detroit"),
    "MKE": ("Milwaukee", 42.95, -87.90, "America/Chicago"),
    "ORD": ("Chicago", 41.98, -87.90, "America/Chicago"),
    "MSP": ("Minneapolis", 44.88, -93.23, "America/Chicago"),
    "ALB": ("Albany", 42.74, -73.80, "America/New_York"),
    "BTV": ("Burlington", 44.47, -73.15, "America/New_York"),
    "PIT": ("Pittsburgh", 40.49, -80.23, "America/New_York"),
    "BOS": ("Boston", 42.36, -71.01, "America/New_York"),
}
WINTERS = [("2023-11-15", "2024-03-31"), ("2024-11-15", "2025-03-31"),
           ("2025-11-15", "2026-03-31"), ("2026-11-15", "2026-12-13")]


def get(url, data=None, tries=4):
    for k in range(tries):
        try:
            req = urllib.request.Request(url, data=data, headers={"User-Agent": "khan-weather-score",
                                                                  "Content-Type": "application/json"})
            return json.loads(urllib.request.urlopen(req, timeout=60).read().decode())
        except Exception as e:  # noqa: BLE001
            print("  retry", url[:80], e, flush=True)
            time.sleep(10 * (k + 1))
    return None


def num(v, scale):
    v = v.strip().upper()
    if v in ("M", "S", ""):
        return None
    return 0.0 if v == "T" else float(v.rstrip("A")) * scale


def reports(sid, start, end):
    """Day -> (snow cm, melted water mm, mean temperature °C) as the airport reported them."""
    body = json.dumps({"sid": sid, "sdate": start, "edate": end, "elems": "snow,pcpn,avgt"}).encode()
    d = get("https://data.rcc-acis.org/StnData", body) or {}
    out = {}
    for day, snow, pcpn, avgt in d.get("data", []):
        cm = num(snow, 2.54)
        if cm is None:
            continue
        mm = num(pcpn, 25.4)
        t = num(avgt, 1)
        out[day] = (cm, mm, (t - 32) * 5 / 9 if t is not None else None)
    return out


def forecast(lat, lon, tz, start, end):
    q = {"latitude": lat, "longitude": lon, "start_date": start, "end_date": end, "timezone": tz,
         "hourly": "precipitation,snowfall,temperature_2m"}
    d = get("https://historical-forecast-api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q))
    if not d:
        return {}
    h = d["hourly"]
    days = defaultdict(lambda: {"om": 0.0, "water": 0.0, "rT": 0.0, "temps": []})
    for t, p, s, temp in zip(h["time"], h["precipitation"], h["snowfall"], h["temperature_2m"]):
        if p is None or s is None or temp is None or s <= 0:
            continue
        sw = min(p, s / 0.7) if p > 0 else s / 0.7   # snow water, mm
        dd = days[t[:10]]
        dd["om"] += s
        dd["water"] += sw
        dd["rT"] += sw * ratio_for(temp) / 10
        dd["temps"].append(temp)
    return days


def ratio_for(temp):
    """Snow-to-water ratio by air temperature: wet snow near 0 °C, fluffier when colder."""
    if temp > 0: return 8
    if temp > -3: return 10
    if temp > -7: return 13
    if temp > -12: return 16
    return 18


def main():
    rows = []
    for sid, (name, lat, lon, tz) in STATIONS.items():
        for start, end in WINTERS:
            obs = reports(sid, start, end)
            fc = forecast(lat, lon, tz, start, end)
            for day, (cm, mm, avgt) in obs.items():
                f = fc.get(day)
                water = f["water"] if f else 0.0
                if cm < 1 and water < 1:
                    continue
                rows.append({"sid": sid, "day": day, "obs": cm, "water": water,
                             "om": f["om"] if f else 0.0, "rT": f["rT"] if f else 0.0,
                             "temp": statistics.mean(f["temps"]) if f and f["temps"] else None,
                             "obs_water": mm, "obs_temp": avgt})
            print(f"{name} {start[:4]}: {len(obs)} reports, {len(fc)} forecast snow days", flush=True)
    if not rows:
        print("no data"); sys.exit(1)

    methods = {"om (7:1, Open-Meteo)": lambda r: r["om"], "r10 (10:1)": lambda r: r["water"],
               "r14 (14:1, app's own)": lambda r: r["water"] / 0.7, "rT (by temperature)": lambda r: r["rT"]}

    def table(title, rs):
        print(f"\n{title}: {len(rs)} days, reports average {statistics.mean(r['obs'] for r in rs):.1f} cm")
        print(f"  {'method':24} {'bias cm':>8} {'MAE cm':>7} {'within 2 cm':>12} {'total vs reports':>17}")
        tot = sum(r["obs"] for r in rs)
        for m, f in methods.items():
            err = [f(r) - r["obs"] for r in rs]
            within = sum(abs(e) <= 2 for e in err) / len(err)
            print(f"  {m:24} {statistics.mean(err):8.2f} {statistics.mean(abs(e) for e in err):7.2f}"
                  f" {within:12.0%} {sum(f(r) for r in rs) / tot:16.0%}")

    table("All snow days", rows)
    table("Days reporting 5 cm or more", [r for r in rows if r["obs"] >= 5])
    table("Days reporting 1-5 cm", [r for r in rows if 1 <= r["obs"] < 5])

    both = [r for r in rows if r["obs"] >= 1 and r["water"] >= 1]
    print(f"\nBest single ratio (sum of reports / sum of snow water, {len(both)} days with both): "
          f"{10 * sum(r['obs'] for r in both) / sum(r['water'] for r in both):.1f}:1")
    print(f"Median day ratio: {statistics.median(10 * r['obs'] / r['water'] for r in both):.1f}:1")
    print("\nBy average temperature in the snow hours:")
    for lo, hi in ((-99, -12), (-12, -7), (-7, -3), (-3, 0), (0, 99)):
        b = [r for r in both if r["temp"] is not None and lo < r["temp"] <= hi]
        if len(b) >= 5:
            print(f"  {lo:>4} to {hi:>3} °C: {len(b):4} days, ratio "
                  f"{10 * sum(r['obs'] for r in b) / sum(r['water'] for r in b):.1f}:1")
    # The ratio above also carries the models' own water errors (lake-effect snow they miss).
    # The airports measure the melted water too, so their own ratio is the snow itself.
    pure = [r for r in rows if r["obs"] >= 2.5 and (r["obs_water"] or 0) >= 2 and r["obs_temp"] is not None
            and r["obs_temp"] <= 0]
    if pure:
        print(f"\nReported ratio (reported snow / reported melted water, {len(pure)} snow days at or below 0 °C): "
              f"{10 * sum(r['obs'] for r in pure) / sum(r['obs_water'] for r in pure):.1f}:1, median "
              f"{statistics.median(10 * r['obs'] / r['obs_water'] for r in pure):.1f}:1")
        for lo, hi in ((-99, -10), (-10, -6), (-6, -3), (-3, 0)):
            b = [r for r in pure if lo < r["obs_temp"] <= hi]
            if len(b) >= 5:
                print(f"  day average {lo:>4} to {hi:>3} °C: {len(b):4} days, ratio "
                      f"{10 * sum(r['obs'] for r in b) / sum(r['obs_water'] for r in b):.1f}:1")
        both_w = [r for r in pure if r["water"] >= 1]
        if both_w:
            print(f"Forecast snow water vs reported melted water on those days ({len(both_w)}): "
                  f"{sum(r['water'] for r in both_w) / sum(r['obs_water'] for r in both_w):.0%}")
    with open("snow-ratio-report.json", "w") as fh:
        json.dump(rows, fh)


if __name__ == "__main__":
    main()
