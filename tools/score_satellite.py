#!/usr/bin/env python3
"""Does the satellite call today's sky (sunny / partly cloudy / cloudy) better than the forecast?

When no station within 10 km reports the sky, the app's "now" sky is Open-Meteo's best-match
forecast. Open-Meteo also serves what weather satellites measured, every 10-30 minutes, as
sunlight reaching the ground (GOES-19 over the Americas, MTG over Europe/Africa, Himawari over
Asia/Oceania). There's no cloud field, but sunlight against what a clear sky would give
("clear-sky index") says how much the sun is getting through, by day.

- Observations: METAR sky cover at ~75 airports worldwide (same as tools/score_sky.py): the
  most-covered layer, clear < 30 %, partly 30-69 %, cloudy >= 70 %.
- Forecast to beat: Open-Meteo best_match cloud cover from the Previous Runs archive (latest run
  for that day, what the app shows when no station is close).
- Satellite: Open-Meteo satellite archive at the native 10-30 minute step, taken 30 minutes
  before the airport report, since the newest satellite data is 20-30 minutes old when the app
  asks. Clear-sky sunshine from the Ineichen clear-sky model (Linke turbidity 3).
- Daylight only: sun at least MIN_ELEV degrees up, so the app would use it.
- Held out: airports are split into two halves; thresholds fitted on one half are scored on the
  other, so nothing is fitted on the airports it's scored at. Results by region, with the share
  of airports where the satellite beats the forecast, so one place can't carry it.

Run by .github/workflows/score-satellite.yml.
"""
import bisect, json, math, os, sys
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import score_regions as sr  # noqa: E402
import score_sky as ss      # noqa: E402

MONTHS = os.environ.get("SAT_MONTHS", "2026-01,2026-04,2026-07,2026-10").split(",")
LAGS = [0, 30, 60]          # minutes between the newest satellite step and the airport report
SHIP_LAG = 30
WINDOW = int(os.environ.get("SAT_WINDOW", "40"))   # minutes of satellite steps averaged
ELEV_BANDS = [5, 10, 15, 20, 30]
SHIP_ELEV = 15              # mornings and afternoons count too; the gain is about the same as at 30°
STATIONS = sr.STATIONS + ss.EXTRA


# ---------- sun and clear sky (same formulas as the app: SatelliteSky.swift / .kt) ----------
def sun_elevation(t, lat, lon):
    """Degrees above the horizon at UTC datetime t (NOAA's simplified formulas)."""
    doy = t.timetuple().tm_yday
    hour = t.hour + t.minute / 60 + t.second / 3600
    g = 2 * math.pi / 365 * (doy - 1 + (hour - 12) / 24)
    eqt = 229.18 * (0.000075 + 0.001868 * math.cos(g) - 0.032077 * math.sin(g)
                    - 0.014615 * math.cos(2 * g) - 0.040849 * math.sin(2 * g))
    decl = (0.006918 - 0.399912 * math.cos(g) + 0.070257 * math.sin(g) - 0.006758 * math.cos(2 * g)
            + 0.000907 * math.sin(2 * g) - 0.002697 * math.cos(3 * g) + 0.00148 * math.sin(3 * g))
    tst = hour * 60 + eqt + 4 * lon
    ha = math.radians(tst / 4 - 180)
    la = math.radians(lat)
    cz = math.sin(la) * math.sin(decl) + math.cos(la) * math.cos(decl) * math.cos(ha)
    return math.degrees(math.asin(max(-1, min(1, cz))))


def clear_sky(t, lat, lon, elev_m, tl=3.0):
    """(GHI, DNI) W/m² under a clear sky (Ineichen-Perez), or None with the sun below 2°."""
    e = sun_elevation(t, lat, lon)
    if e < 2:
        return None
    z = math.radians(90 - e)
    cz = math.cos(z)
    am = 1 / (cz + 0.50572 * (96.07995 - math.degrees(z)) ** -1.6364)
    doy = t.timetuple().tm_yday
    i0 = 1361 * (1 + 0.033 * math.cos(2 * math.pi * doy / 365))
    h = max(0.0, elev_m or 0.0)
    fh1, fh2 = math.exp(-h / 8000), math.exp(-h / 1250)
    cg1, cg2 = 5.09e-5 * h + 0.868, 3.92e-5 * h + 0.0387
    ghi = cg1 * i0 * cz * math.exp(-cg2 * am * (fh1 + fh2 * (tl - 1)))
    b = 0.664 + 0.163 / fh1
    dni = min(b * i0 * math.exp(-0.09 * am * (tl - 1)), ghi / cz)
    return ghi, dni


# ---------- satellite archive ----------
def satellite(lat, lon, month, tag):
    a = date.fromisoformat(month + "-01")
    b = (a.replace(day=28) + timedelta(days=4)).replace(day=1) - timedelta(days=1)
    q = {"latitude": round(lat, 4), "longitude": round(lon, 4),
         "hourly": "shortwave_radiation,direct_normal_irradiance", "models": "satellite_radiation_seamless",
         "temporal_resolution": "native", "timezone": "GMT",
         "start_date": a.isoformat(), "end_date": b.isoformat()}
    url = "https://satellite-api.open-meteo.com/v1/archive?" + sr.urllib.parse.urlencode(q)
    d = sr.fetch(url, f"sat-{tag}-{month}.json", units=3)
    if not d or "hourly" not in d:
        return {}, None
    h = d["hourly"]
    out = {}
    for t, g, n in zip(h["time"], h.get("shortwave_radiation") or [], h.get("direct_normal_irradiance") or []):
        if g is not None:
            out[datetime.strptime(t, "%Y-%m-%dT%H:%M")] = (g, n)
    return out, d.get("elevation")


def features(sat, step, t_end, lat, lon, elev):
    """Clear-sky index of sunlight (kc) and of direct sun (kb) for the step ending at t_end."""
    v = sat.get(t_end)
    if v is None:
        return None
    mid = t_end - timedelta(minutes=step / 2)
    cs = clear_sky(mid, lat, lon, elev)
    if not cs or cs[0] < 20:
        return None
    g, n = v
    kc = g / cs[0]
    kb = (n / cs[1]) if (n is not None and cs[1] > 20) else None
    return kc, kb


def latest_before(sat, t, lag):
    """The newest satellite step ending at or before t - lag."""
    limit = t - timedelta(minutes=lag)
    for back in range(0, 60, 5):
        k = limit - timedelta(minutes=back)
        if k in sat:
            return k
    return None


def station(icao):
    obs, lat, lon = ss.metar_sky(icao)
    if not obs or lat is None:
        return icao, None
    rid = sr.region_of(lat, lon)
    rows = []
    for month in MONTHS:
        sat, elev = satellite(lat, lon, month, icao)
        if not sat:
            continue
        times = sorted(sat)
        step = min(((b - a).total_seconds() / 60 for a, b in zip(times, times[1:]) if b > a), default=60)
        bm = ss.prev_runs(lat, lon, ["best_match"], month, icao, True).get(("best_match", "cloud_cover"), {})
        for key, o in obs.items():
            if not key.startswith(month):
                continue
            b = bm.get(key)
            if b is None:
                continue
            t = datetime.strptime(key, "%Y-%m-%dT%H:%M")
            e = sun_elevation(t, lat, lon)
            if e < min(ELEV_BANDS):
                continue
            f = {}
            for lag in LAGS:
                k = latest_before(sat, t, lag)
                if k is None:
                    continue
                x = features(sat, step, k, lat, lon, elev)
                if x:
                    f[lag] = x
            if SHIP_LAG not in f:
                continue
            # The steps of the last WINDOW minutes the app would have: their mean and spread.
            ks = []
            last = latest_before(sat, t, SHIP_LAG)
            k = last
            while k is not None and (last - k).total_seconds() < WINDOW * 60:
                x = features(sat, step, k, lat, lon, elev)
                if x:
                    ks.append(x[0])
                k = k - timedelta(minutes=step) if (k - timedelta(minutes=step)) in sat else None
            w = (sum(ks) / len(ks), max(ks) - min(ks), len(ks)) if ks else None
            rows.append({"t": key, "elev": e, "obs": o, "bm": b, "f": f, "w": w, "step": step})
    return icao, {"region": rid, "rows": rows, "lat": lat, "lon": lon}


# ---------- fitting and scoring ----------
def feature(r, lag, kind):
    if kind in ("kcm", "kcm_var"):
        return r["w"][0] if r.get("w") and lag == SHIP_LAG else None
    x = r["f"].get(lag)
    if not x:
        return None
    kc, kb = x
    if kind == "kc":
        return kc
    if kind == "kb":
        return kb
    if kind == "mix":   # half sunlight, half direct sun
        return None if kb is None else 0.5 * (kc + kb)
    return None


def classify(v, hi, lo):
    return 0 if v >= hi else (2 if v < lo else 1)


GRID = [i / 100 for i in range(10, 131, 2)]


def fit(rows, lag, kind):
    """Thresholds (hi, lo): clear at or above hi, cloudy below lo, maximizing class hits."""
    # Counts of each class below each grid edge, so every (hi, lo) pair is scored at once.
    below = [[0, 0, 0] for _ in GRID]
    total = [0, 0, 0]
    for r in rows:
        v = feature(r, lag, kind)
        if v is None:
            continue
        c = ss.sky_class(r["obs"])
        total[c] += 1
        idx = bisect.bisect_right(GRID, v)     # v < GRID[i] for every i >= idx
        if idx < len(GRID):
            below[idx][c] += 1
    for i in range(1, len(GRID)):
        for c in range(3):
            below[i][c] += below[i - 1][c]
    if not sum(total):
        return None
    best = None
    for i, lo in enumerate(GRID):
        for j in range(i + 1, len(GRID)):
            hi = GRID[j]
            hits = below[i][2] + (below[j][1] - below[i][1]) + (total[0] - below[j][0])
            if best is None or hits > best[0]:
                best = (hits, hi, lo)
    return best[1], best[2]


VAR_GRID = [0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 0.5, 0.6, 9.0]


def spread(r):
    return r["w"][1] if r.get("w") and r["w"][2] >= 2 else 0.0


def predict(r, lag, kind, th):
    v = feature(r, lag, kind)
    if v is None:
        return None
    if kind == "kcm_var" and spread(r) >= th[2]:
        return 1
    return classify(v, th[0], th[1])


def fit_any(rows, lag, kind):
    """(hi, lo) or, for kcm_var, (hi, lo, spread at which a mixed sky is called partly cloudy)."""
    if kind != "kcm_var":
        return fit(rows, lag, kind)
    best = None
    for v in VAR_GRID:
        calm = [r for r in rows if spread(r) < v]
        mixed = sum(1 for r in rows if spread(r) >= v and feature(r, lag, kind) is not None
                    and ss.sky_class(r["obs"]) == 1)
        th = fit(calm, lag, kind) or (1.0, 0.5)
        hits = mixed + sum(1 for r in calm if feature(r, lag, kind) is not None
                           and classify(feature(r, lag, kind), *th) == ss.sky_class(r["obs"]))
        if best is None or hits > best[0]:
            best = (hits, th[0], th[1], v)
    return best[1:]


def score(rows, lag, kind, th, min_elev):
    """(n, satellite hits, forecast hits) over rows where the satellite has a value."""
    n = hs = hb = 0
    for r in rows:
        if r["elev"] < min_elev:
            continue
        p = predict(r, lag, kind, th)
        if p is None:
            continue
        c = ss.sky_class(r["obs"])
        n += 1
        hs += p == c
        hb += ss.sky_class(r["bm"]) == c
    return n, hs, hb


def main():
    if os.environ.get("SAT_STAGE") == "obs":
        with ThreadPoolExecutor(6) as ex:
            list(ex.map(ss.metar_sky, STATIONS))
        return
    with ThreadPoolExecutor(4) as ex:
        results = dict(ex.map(station, STATIONS))
    results = {k: v for k, v in results.items() if v and v["rows"]}
    names = sorted(results)
    folds = [names[0::2], names[1::2]]
    print(f"{len(results)} airports with sky reports, forecasts and satellite data\n")
    report = {"variants": {}, "regions": {}, "stations": {}}

    def held_out(lag, kind, min_elev):
        """Per-airport (n, sat hits, fc hits), each scored with thresholds fitted on the other half."""
        per = {}
        for i, test in enumerate(folds):
            train = [r for k in folds[1 - i] for r in results[k]["rows"] if r["elev"] >= min_elev]
            th = fit_any(train, lag, kind)
            if not th:
                continue
            for k in test:
                per[k] = score(results[k]["rows"], lag, kind, th, min_elev)
        return per

    best = None
    for kind in ("kc", "kb", "mix", "kcm", "kcm_var"):
        for lag in (LAGS if kind in ("kc", "kb", "mix") else [SHIP_LAG]):
            for me in ELEV_BANDS:
                per = held_out(lag, kind, me)
                n = sum(p[0] for p in per.values())
                if not n:
                    continue
                hs = sum(p[1] for p in per.values()) / n
                hb = sum(p[2] for p in per.values()) / n
                wins = sum(1 for p in per.values() if p[0] and p[1] > p[2])
                report["variants"][f"{kind}-lag{lag}-elev{me}"] = {"n": n, "sat": hs, "fc": hb, "wins": wins, "of": len(per)}
                print(f"{kind:3s} lag {lag:2d} min sun>={me:2d}°  n={n:6d}  satellite {100*hs:5.1f}%  "
                      f"forecast {100*hb:5.1f}%  airports won {wins}/{len(per)}")
                if lag == SHIP_LAG and me == SHIP_ELEV and (best is None or hs - hb > best[0]):
                    best = (hs - hb, kind, me)
    print()
    _, kind, me = best
    kind = os.environ.get("SAT_KIND", kind)
    print(f"Chosen at lag {SHIP_LAG}: {kind}, sun >= {me}°\n")
    per = held_out(SHIP_LAG, kind, me)
    for rid in sorted({v["region"] for v in results.values()}) + ["ALL"]:
        sts = [k for k in per if rid == "ALL" or results[k]["region"] == rid]
        n = sum(per[k][0] for k in sts)
        if not n:
            continue
        hs = sum(per[k][1] for k in sts) / n
        hb = sum(per[k][2] for k in sts) / n
        wins = sum(1 for k in sts if per[k][0] and per[k][1] > per[k][2])
        report["regions"][rid] = {"n": n, "sat": hs, "fc": hb, "wins": wins, "of": len(sts)}
        print(f"  {rid:12s} n={n:6d}  satellite {100*hs:5.1f}%  forecast {100*hb:5.1f}%  won {wins}/{len(sts)}")
    # By month, all airports (snow on the ground can read as cloud).
    print()
    for month in MONTHS:
        tot = [0, 0, 0]
        for i, test in enumerate(folds):
            th = fit_any([r for k in folds[1 - i] for r in results[k]["rows"] if r["elev"] >= me], SHIP_LAG, kind)
            for k in test:
                s = score([r for r in results[k]["rows"] if r["t"].startswith(month)], SHIP_LAG, kind, th, me)
                tot = [a + b for a, b in zip(tot, s)]
        if tot[0]:
            print(f"  {month}  n={tot[0]:6d}  satellite {100*tot[1]/tot[0]:5.1f}%  forecast {100*tot[2]/tot[0]:5.1f}%")
    allrows = [r for v in results.values() for r in v["rows"] if r["elev"] >= me]
    th = fit_any(allrows, SHIP_LAG, kind)
    report["ship"] = {"kind": kind, "min_elev": me, "lag": SHIP_LAG, "window": WINDOW, "thresholds": th}
    print(f"\nThresholds fitted on all airports ({kind}): {th}")
    # How each observed sky was called (fitted on all, so a little flattering), and the
    # forecast's, so a choice that never says "partly cloudy" shows up.
    for name, pick in (("satellite", lambda r: predict(r, SHIP_LAG, kind, th)),
                       ("forecast", lambda r: ss.sky_class(r["bm"]))):
        m = [[0] * 3 for _ in range(3)]
        for r in allrows:
            p = pick(r)
            if p is not None and predict(r, SHIP_LAG, kind, th) is not None:
                m[ss.sky_class(r["obs"])][p] += 1
        print(f"  {name:9s} observed clear -> {m[0]}, partly -> {m[1]}, cloudy -> {m[2]} (called clear, partly, cloudy)")
    # Per airport, held out.
    print("\nPer airport (held out): satellite / forecast hits %")
    line = []
    for k in names:
        if k in per and per[k][0]:
            n, a, b = per[k]
            report["stations"][k] = {"region": results[k]["region"], "n": n, "sat": a / n, "fc": b / n}
            line.append(f"{k} {100*a/n:.0f}/{100*b/n:.0f}")
    for i in range(0, len(line), 8):
        print("  " + ", ".join(line[i:i + 8]))
    with open("satellite-report.json", "w") as f:
        json.dump(report, f, indent=1)


if __name__ == "__main__":
    main()
