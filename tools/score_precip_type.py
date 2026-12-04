#!/usr/bin/env python3
"""Score four blend changes from Nov 29 - Dec 3 2026 at airports around the world, before keeping them.

1. Rain or snow from the wet-bulb temperature instead of the air temperature
   (ModelBlend.precipitationType / precipitationSnowShare, thresholds +3 / -2 °C).
2. Hourly rain amount nudged 30% toward the two wettest models (ModelBlend.blendedPrecipitation).
3. Three coarse global models in the rain blend outside North America and Europe
   (NOAA AIGFS, CMA GRAPES, JMA GSM; ModelBlend.precipitationWeight).
4. Lapse-rate correction from Open-Meteo's elevation to the spot's elevation
   (ModelBlend.elevationAdjustment), tried with each airport's true elevation (the best case).

- Observations: hourly METARs from the Iowa Environmental Mesonet archive (global, no key):
  temperature, present weather (rain/drizzle vs snow; freezing rain and ice pellets left out as
  in tools/score_ptype.py) and, at US ASOS airports, the hour's rain gauge (p01m).
- Forecasts: Open-Meteo's Previous Runs archive, day 0 and day 1, for the models the app
  blends in each region, Dec 2025 - Mar 2026 (northern winter) and Jul 2026 (southern winter).
- Airport elevations: aviationweather.gov station info.

Run by .github/workflows/score-precip-type.yml. Pure standard library; caches in ./verify-cache.
Writes precip-type-results.json and prints a report.
"""
import csv, io, json, math, os, sys, urllib.parse
from collections import defaultdict
from datetime import datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from score_regions import fetch, region_of  # noqa: E402

MONTHS = ["2025-12", "2026-01", "2026-02", "2026-03", "2026-07"]
LEADS = [0, 1]
STATIONS = [
    # North America
    "CYYZ", "CYOW", "CYUL", "CYQB", "CYHZ", "CYWG", "CYYC", "CYEG", "KORD", "KBOS", "KMSP", "KDEN",
    "KSLC", "KDTW", "KBUF", "KPDX", "KSEA", "PANC",
    # Europe and the Alps
    "EGLL", "EGCC", "EIDW", "EDDF", "EDDM", "LSZH", "LOWW", "EPWA", "ESSA", "EFHK", "ENGM", "LKPR",
    # Asia
    "RJTT", "RJCC", "RKSI", "ZBAA", "OPLA", "OPIS", "VIDP", "OJAI", "LTAC",
    # Southern hemisphere
    "NZCH", "NZAA", "YMML", "YSSY", "SCEL", "SAEZ",
]
CORE = ["gem_seamless", "gfs_seamless", "ecmwf_ifs025", "ecmwf_aifs025_single", "icon_seamless", "ukmo_seamless"]
COARSE = ["ncep_aigfs025", "cma_grapes_global", "jma_gsm"]
# The app's region model lists (BlendRegionTable), without the three coarse models.
REGION_MODELS = {
    "na_east": CORE + ["gem_hrdps_continental", "gfs_hrrr", "ncep_nbm_conus", "ecmwf_ifs"],
    "na_west": CORE + ["gfs_hrrr", "ncep_nbm_conus", "ecmwf_ifs"],
    "europe_alps": [m for m in CORE if m not in ("gem_seamless", "gfs_seamless")]
                   + ["ecmwf_ifs", "meteofrance_seamless", "meteoswiss_icon_seamless"],
    "europe": [m for m in CORE if m not in ("gem_seamless", "gfs_seamless")]
              + ["ecmwf_ifs", "meteofrance_seamless", "knmi_seamless", "dmi_seamless", "metno_seamless"],
    "sw_asia": [m for m in CORE if m != "gem_seamless"] + ["ecmwf_ifs"],
    "east_asia": [m for m in CORE if m != "gem_seamless"] + ["ecmwf_ifs", "jma_seamless"],
    "oceania": [m for m in CORE if m != "gem_seamless"] + ["ecmwf_ifs"],
    "global": CORE + ["ecmwf_ifs"],
}
COARSE_REGIONS = {"sw_asia", "east_asia", "oceania", "global"}
# ModelBlend.precipitationWeight, by Open-Meteo id.
PW = {"gem_hrdps_continental": 0.18, "ncep_nbm_conus": 0.18, "ecmwf_ifs": 0.18, "meteoswiss_icon_seamless": 0.18,
      "gfs_hrrr": 0.16, "ecmwf_ifs025": 0.14, "jma_seamless": 0.14, "icon_seamless": 0.12,
      "meteofrance_seamless": 0.12, "knmi_seamless": 0.12, "dmi_seamless": 0.12, "metno_seamless": 0.12,
      "jma_gsm": 0.12, "gem_seamless": 0.10, "cma_grapes_global": 0.10, "gfs_seamless": 0.08,
      "ukmo_seamless": 0.08, "ecmwf_aifs025_single": 0.04, "ncep_aigfs025": 0.04}
WET_HOUR = 0.2     # ModelBlend.wetHourMm
TYPE_WET = 0.05    # ModelBlend.typeWetMm
VARS = ["temperature_2m", "dew_point_2m", "precipitation", "snowfall"]


# ---------- observations ----------
def metar_hours(icao, month):
    a = datetime.strptime(month + "-01", "%Y-%m-%d")
    b = (a.replace(day=28) + timedelta(days=4)).replace(day=1)
    q = {"station": icao, "data": ["tmpc", "dwpc", "wxcodes", "p01m"], "year1": a.year, "month1": a.month,
         "day1": 1, "year2": b.year, "month2": b.month, "day2": 1, "tz": "Etc/UTC", "format": "onlycomma",
         "latlon": "yes", "elev": "yes", "missing": "empty", "report_type": [3, 4]}
    url = "https://mesonet.agron.iastate.edu/cgi-bin/request/asos.py?" + urllib.parse.urlencode(q, doseq=True)
    body = fetch(url, f"iem-pt-{icao}-{month}.csv", kind="text")
    out, lat, lon, elev = {}, None, None, None
    if not body:
        return out, lat, lon, elev
    for row in csv.DictReader(io.StringIO(body)):
        try:
            ts = datetime.strptime(row["valid"], "%Y-%m-%d %H:%M")
            lat, lon = float(row["lat"]), float(row["lon"])
            if row.get("elevation"):
                elev = float(row["elevation"])
        except (ValueError, KeyError):
            continue
        hour = (ts + timedelta(minutes=30)).replace(minute=0)
        off = abs((ts - hour).total_seconds()) / 60
        if off > 20:
            continue
        k = hour.strftime("%Y-%m-%dT%H:00")
        if k in out and out[k]["off"] <= off:
            continue
        rec = {"off": off, "t": num(row.get("tmpc")), "wx": wx_kind(row.get("wxcodes") or ""),
               "p": num(row.get("p01m"))}
        out[k] = rec
    return out, lat, lon, elev


def num(s):
    try:
        return float(s) if s not in (None, "", "M", "T") else (0.1 if s == "T" else None)
    except ValueError:
        return None


def wx_kind(codes):
    """'rain', 'snow', 'mixed', or None (no precipitation at the station)."""
    toks = [t for t in codes.split() if not t.startswith("VC")]
    rain = snow = frozen = False
    for t in toks:
        core = t.lstrip("+-")
        if core.startswith(("BL", "DR")):
            continue
        if "FZ" in core or "PL" in core:
            frozen = True
        if "SN" in core or "SG" in core:
            snow = True
        if "RA" in core or "DZ" in core:
            rain = True
    if frozen or (rain and snow):
        return "mixed"
    return "snow" if snow else "rain" if rain else None


def station_elevation(icao):
    url = "https://aviationweather.gov/api/data/stationinfo?" + urllib.parse.urlencode({"ids": icao, "format": "json"})
    d = fetch(url, f"awc-station-{icao}.json")
    if isinstance(d, list) and d and d[0].get("elev") is not None:
        return float(d[0]["elev"])
    return None


# ---------- forecasts ----------
def previous_runs(lat, lon, models, month, tag):
    """({(model, lead): {time: (t, td, p, s)}}, Open-Meteo elevation)"""
    a = datetime.strptime(month + "-01", "%Y-%m-%d").date()
    b = (a.replace(day=28) + timedelta(days=4)).replace(day=1) - timedelta(days=1)
    vars_ = [v if n == 0 else f"{v}_previous_day{n}" for v in VARS for n in LEADS]
    q = {"latitude": round(lat, 4), "longitude": round(lon, 4), "hourly": ",".join(vars_),
         "models": ",".join(models), "timezone": "GMT", "start_date": a.isoformat(), "end_date": b.isoformat()}
    url = "https://previous-runs-api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q)
    units = max(1.0, len(vars_) * len(models) / 10) * max(1.0, ((b - a).days + 1) / 14)
    d = fetch(url, f"pt-{tag}-{month}-{'_'.join(models)}.json", units)
    if d is None:
        if len(models) > 1:      # one unknown or missing model fails the whole call: ask one by one
            out, elev = {}, None
            for m in models:
                o, e = previous_runs(lat, lon, [m], month, tag)
                out.update(o)
                elev = elev if elev is not None else e
            return out, elev
        return {}, None
    h = d.get("hourly", {})
    times = h.get("time", [])
    out = {}
    for m in models:
        for n in LEADS:
            cols = []
            for v in VARS:
                name = v if n == 0 else f"{v}_previous_day{n}"
                cols.append(h.get(f"{name}_{m}" if len(models) > 1 else name) or [])
            series = {}
            for i, t in enumerate(times):
                vals = tuple(c[i] if i < len(c) else None for c in cols)
                if vals[0] is not None:
                    series[t] = vals
            if series:
                out[(m, n)] = series
    return out, d.get("elevation")


# ---------- the app's rules ----------
def wet_bulb(t, td):
    """Stull (2011), as ModelBlend.wetBulbCelsius."""
    if td is None:
        return t
    a, b = 17.625, 243.04
    rh = min(100.0, max(1.0, 100.0 * math.exp(a * td / (b + td) - a * t / (b + t))))
    return (t * math.atan(0.151977 * math.sqrt(rh + 8.313659)) + math.atan(t + rh) - math.atan(rh - 1.676331)
            + 0.00391838 * rh ** 1.5 * math.atan(0.023101 * rh) - 4.686035)


def ptype(eff_t, wet, warm=3.0, cold=-2.0):
    """ModelBlend.precipitationType with `eff_t` as the deciding temperature. wet: {model: (p, s)}"""
    if eff_t >= warm:
        return "rain"
    if eff_t <= cold:
        return "snow"
    ww = sw = 0.0
    for m, (p, s) in wet.items():
        if p is None or p < TYPE_WET or s is None:
            continue
        w = max(0.01, PW.get(m, 0.08))
        ww += w
        sw += w if s / 0.7 >= 0.5 * p else 0
    if ww > 0:
        share = sw / ww
        return "snow" if share >= 0.7 else "rain" if share <= 0.3 else "mixed"
    return "snow" if eff_t <= 1 else "rain"


def blended_precip(values, nudge):
    """ModelBlend.blendedPrecipitation over `values` {model: mm}, with or without the top-2 nudge."""
    present = {m: v for m, v in values.items() if v is not None}
    if len(present) < 3:
        return None
    tot = sum(PW.get(m, 0.08) for m in present)
    mean = sum(max(0, v) * PW.get(m, 0.08) for m, v in present.items()) / tot
    if nudge:
        wet = sorted((max(0.0, v) for v in present.values() if v >= WET_HOUR), reverse=True)
        if len(present) >= 4 and len(wet) >= 2 and mean >= 0.1:
            return 0.7 * mean + 0.3 * (wet[0] + wet[1]) / 2
    return mean


def elevation_adjustment(om_elev, true_elev):
    """ModelBlend.elevationAdjustment (not on a calm night)."""
    if om_elev is None or true_elev is None:
        return 0.0
    diff = om_elev - true_elev
    if abs(diff) < 30:
        return 0.0
    return min(5.0, max(-5.0, diff * 0.0065))


# ---------- scoring ----------
class Cat:
    """Wet-hour contingency table."""
    def __init__(s): s.a = s.b = s.c = s.d = 0
    def add(s, fc, ob):
        if fc and ob: s.a += 1
        elif fc: s.b += 1
        elif ob: s.c += 1
        else: s.d += 1
    def row(s):
        pod = s.a / max(1, s.a + s.c)
        far = s.b / max(1, s.a + s.b)
        csi = s.a / max(1, s.a + s.b + s.c)
        fbias = (s.a + s.b) / max(1, s.a + s.c)
        return {"csi": round(csi, 4), "pod": round(pod, 4), "far": round(far, 4), "freq_bias": round(fbias, 3),
                "wet_obs": s.a + s.c, "hours": s.a + s.b + s.c + s.d}


def main():
    pt = defaultdict(lambda: defaultdict(lambda: [0.0, 0, 0]))       # (scope, lead) -> rule -> [score, n, mixed]
    cats = defaultdict(lambda: defaultdict(Cat))                     # (scope, lead) -> variant -> Cat
    amt = defaultdict(lambda: defaultdict(lambda: [0.0, 0.0, 0]))    # (scope, lead) -> variant -> [abs err, err, n]
    elev = defaultdict(lambda: [0.0, 0.0, 0])                        # lead -> [mae plain, mae corrected, n]
    elev_stations = {}
    for icao in STATIONS:
        true_elev = station_elevation(icao)
        for month in MONTHS:
            obs, lat, lon, iem_elev = metar_hours(icao, month)
            if not obs or lat is None:
                print(f"{icao} {month}: no METARs", file=sys.stderr, flush=True)
                continue
            if true_elev is None:
                true_elev = iem_elev
            reg = region_of(lat, lon)
            if reg == "europe" and 45.2 <= lat <= 48.2 and 5.5 <= lon <= 17.5:
                reg = "europe_alps"
            base = REGION_MODELS.get(reg, REGION_MODELS["global"])
            models = base + (COARSE if reg in COARSE_REGIONS else [])
            fc, om_elev = previous_runs(lat, lon, models, month, icao)
            adj = elevation_adjustment(om_elev, true_elev)
            elev_stations[icao] = {"open_meteo": om_elev, "airport": true_elev, "adjust": round(adj, 2)}
            scopes = ["all", reg] + (["coarse_regions"] if reg in COARSE_REGIONS else [])
            n_hours = 0
            for t, o in obs.items():
                for n in LEADS:
                    vals = {m: fc[(m, n)][t] for m in models if (m, n) in fc and t in fc[(m, n)]}
                    base_vals = {m: v for m, v in vals.items() if m in base}
                    if len(base_vals) < 4:
                        continue
                    n_hours += 1
                    temps = [v[0] for v in base_vals.values()]
                    dews = [v[1] for v in base_vals.values() if v[1] is not None]
                    bt = sum(temps) / len(temps)
                    btd = sum(dews) / len(dews) if dews else None
                    # 4. Elevation: blended temperature with and without the correction.
                    if o["t"] is not None and adj != 0:
                        e = elev[n]
                        e[0] += abs(bt - o["t"])
                        e[1] += abs(bt + adj - o["t"])
                        e[2] += 1
                    # 1. Rain or snow, at hours the airport reported one of them.
                    if o["wx"] in ("rain", "snow"):
                        wet = {m: (v[2], v[3]) for m, v in base_vals.items()}
                        wb = wet_bulb(bt, btd)
                        rules = {"air 3/-2 (before)": ptype(bt, wet),
                                 "wet-bulb 3/-2 (Saad)": ptype(wb, wet),
                                 "wet-bulb 2/-2": ptype(wb, wet, 2.0, -2.0),
                                 "wet-bulb 1.5/-1.5": ptype(wb, wet, 1.5, -1.5)}
                        for sc in scopes:
                            for name, call in rules.items():
                                r = pt[(sc, n)][name]
                                r[0] += 1.0 if call == o["wx"] else 0.5 if call == "mixed" else 0.0
                                r[1] += 1
                                r[2] += call == "mixed"
                    # 2 and 3. Hourly rain amount: wet-hour detection, and gauge amounts where reported.
                    ob_wet = o["wx"] is not None
                    variants = {"mean (before)": blended_precip({m: v[2] for m, v in base_vals.items()}, False),
                                "mean + top-2 nudge": blended_precip({m: v[2] for m, v in base_vals.items()}, True)}
                    if reg in COARSE_REGIONS:
                        allv = {m: v[2] for m, v in vals.items()}
                        variants["with coarse models"] = blended_precip(allv, False)
                        variants["with coarse + nudge (Saad)"] = blended_precip(allv, True)
                    for sc in scopes:
                        for name, p in variants.items():
                            if p is None:
                                continue
                            cats[(sc, n)][name].add(p >= WET_HOUR, ob_wet)
                            if o["p"] is not None and o["off"] <= 10:
                                a = amt[(sc, n)][name]
                                a[0] += abs(p - o["p"])
                                a[1] += p - o["p"]
                                a[2] += 1
            print(f"{icao} {month} {reg}: {n_hours} scored hours, elev OM={om_elev} airport={true_elev}",
                  file=sys.stderr, flush=True)

    report = {"months": MONTHS, "ptype": {}, "wet_hours": {}, "gauge_amounts": {}, "elevation": {},
              "elevation_stations": elev_stations}
    for (sc, n), rules in sorted(pt.items()):
        report["ptype"][f"{sc} day{n}"] = {k: {"score": round(v[0] / max(1, v[1]), 4), "hours": v[1],
                                               "mixed": v[2]} for k, v in rules.items()}
    for (sc, n), vs in sorted(cats.items()):
        report["wet_hours"][f"{sc} day{n}"] = {k: c.row() for k, c in vs.items()}
    for (sc, n), vs in sorted(amt.items()):
        report["gauge_amounts"][f"{sc} day{n}"] = {k: {"mae_mm": round(a[0] / max(1, a[2]), 4),
                                                       "bias_mm": round(a[1] / max(1, a[2]), 4), "hours": a[2]}
                                                   for k, a in vs.items()}
    for n, (a, b, c) in sorted(elev.items()):
        report["elevation"][f"day{n}"] = {"mae_plain": round(a / max(1, c), 3),
                                         "mae_corrected": round(b / max(1, c), 3), "hours": c}
    with open("precip-type-results.json", "w") as f:
        json.dump(report, f, indent=1)

    print("## Rain or snow (share right; 'mixed' counts half)")
    for k, rules in report["ptype"].items():
        print(f"  {k}")
        for name, v in sorted(rules.items(), key=lambda kv: -kv[1]["score"]):
            print(f"    {name:<24} {v['score']:.4f}  hours={v['hours']} mixed={v['mixed']}")
    print("\n## Wet hours (blend >= 0.2 mm vs the airport reporting precipitation)")
    for k, vs in report["wet_hours"].items():
        print(f"  {k}")
        for name, v in vs.items():
            print(f"    {name:<28} {v}")
    print("\n## Gauge amounts (US ASOS p01m)")
    for k, vs in report["gauge_amounts"].items():
        print(f"  {k}")
        for name, v in vs.items():
            print(f"    {name:<28} {v}")
    print("\n## Elevation correction to the airport's true elevation (hours where it applies)")
    for k, v in report["elevation"].items():
        print(f"  {k}: {v}")
    for icao, v in elev_stations.items():
        if v["adjust"]:
            print(f"    {icao}: {v}")


if __name__ == "__main__":
    main()
