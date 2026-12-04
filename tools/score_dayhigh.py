#!/usr/bin/env python3
"""Once the afternoon is over, can nearby airports' recorded highs make today's high more accurate?

The app's high for today stays a forecast all day: the warmest blended hour plus an allowance
(ModelBlend.highAllowance). By evening the afternoon has happened, and airports a few tens of km
away have recorded how warm it got. Their error (recorded high minus the models' high there) is
often shared over a wide area (cloud breaking early, a warm front arriving late), so the idea is

    high here = forecast high here + c + k(distance) * (neighbour's recorded high - forecast high there)

Scored like tools/score_neighbours.py (same metro groups, IEM METARs, Open-Meteo single runs,
mean of six global models; the same download cache): each airport in turn is "here" and the other
airports of its metro area are its neighbours. Highs are the warmest hour 10:00-18:00 local solar
time, so the forecast and the record are measured the same way. c and k are fitted on every
region except the one scored (held out by region), so nothing is tuned to any one place.

Ways compared (MAE, °C):
  forecast       forecast high + c
  nearest        + k * the nearest neighbour's error
  idw            + k * inverse-distance mean of the neighbours' errors
  nearest_cheap  + k * (neighbour's recorded high - forecast high HERE): no forecast at the airport

  python3 score_dayhigh.py
"""
import json, os, sys, time
from collections import defaultdict
from datetime import datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import score_regions as sr  # noqa: E402
import score_neighbours as nb  # noqa: E402

KS = [i / 20 for i in range(0, 21)]
CS = [i / 10 for i in range(-10, 21)]
WINDOW = range(10, 19)   # local solar hours that hold the day's high


def local_day_max(series, lon, day):
    """Warmest value over WINDOW local solar hours of `day` (needs all of them)."""
    off = timedelta(hours=lon / 15)
    vals = []
    for h in WINDOW:
        t = (datetime(day.year, day.month, day.day, h) - off)
        t = (t + timedelta(minutes=30)).replace(minute=0, second=0, microsecond=0).strftime("%Y-%m-%dT%H:00")
        if t not in series:
            return None
        vals.append(series[t])
    return max(vals)


def main():
    sr.END = nb.END
    stations = {}
    for region, groups in nb.GROUPS.items():
        for gi, g in enumerate(groups):
            for icao in g:
                obs, lat, lon = sr.metars(icao)
                if len(obs) < 1500 or lat is None:
                    continue
                stations[icao] = {"region": region, "group": (region, gi), "lat": lat, "lon": lon, "obs": obs}
    print(f"{len(stations)} airports with data", file=sys.stderr, flush=True)
    if os.environ.get("NB_STAGE") == "obs":
        return
    runs = []
    d, k = nb.START, 0
    while d <= nb.END:
        runs.append(datetime(d.year, d.month, d.day, 0 if k % 2 == 0 else 12))
        d += timedelta(days=nb.EVERY)
        k += 1
    model = defaultdict(dict)
    t_stop = time.time() + 60 * float(os.environ.get("DH_FETCH_MINUTES", "0"))
    for n, (icao, st) in enumerate(stations.items()):
        for run in runs:
            path = os.path.join(sr.CACHE, f"sr-{icao}-{run:%Y%m%d%H}-2-{'_'.join(nb.MODELS)}.json")
            if not os.path.exists(path) and time.time() > t_stop:
                continue
            model[icao][run] = nb.mean_series(sr.single_run(st["lat"], st["lon"], nb.MODELS, run, icao, 2))
    print(f"{sum(1 for i in model if model[i])} airports with cached forecasts", file=sys.stderr, flush=True)

    cases = []
    for icao, st in stations.items():
        nbrs = sorted((nb.km((st["lat"], st["lon"]), (so["lat"], so["lon"])), other)
                      for other, so in stations.items() if other != icao and so["group"] == st["group"])
        nbrs = [(dist, o) for dist, o in nbrs if nb.band_of(dist) is not None]
        if not nbrs:
            continue
        for run in runs:
            mt = model[icao].get(run)
            if not mt:
                continue
            issue = run + timedelta(hours=nb.ISSUE_DELAY)
            local = issue + timedelta(hours=st["lon"] / 15)
            day = local.date() if local.hour < 10 else local.date() + timedelta(days=1)
            fa, ta = local_day_max(mt, st["lon"], day), local_day_max(st["obs"], st["lon"], day)
            if fa is None or ta is None:
                continue
            errs = []
            for dist, other in nbrs:
                so = stations[other]
                mo = model[other].get(run) or {}
                fb, tb = local_day_max(mo, so["lon"], day), local_day_max(so["obs"], so["lon"], day)
                if tb is None:
                    continue
                errs.append((dist, None if fb is None else tb - fb, tb))
            if not errs:
                continue
            cases.append({"icao": icao, "region": st["region"], "truth": ta, "fc": fa, "errs": errs})
    print(f"{len(cases)} airport-days", file=sys.stderr, flush=True)

    def pred(c, way, cc, kb):
        base = c["fc"] + cc
        if way == "forecast":
            return base
        if way == "nearest_cheap":
            dist, _, tb = c["errs"][0]
            return base + kb[nb.band_of(dist)] * (tb - c["fc"] - cc)
        full = [(dist, e) for dist, e, _ in c["errs"] if e is not None]
        if not full:
            return base
        if way == "nearest":
            dist, e = full[0]
            return base + kb[nb.band_of(dist)] * e
        w = [(1 / dist ** 2, kb[nb.band_of(dist)] * e) for dist, e in full]
        return base + sum(a * b for a, b in w) / sum(a for a, _ in w)

    def mae(rows, f):
        return sum(abs(f(c) - c["truth"]) for c in rows) / len(rows) if rows else float("nan")

    def fit(train, way):
        cc = min(CS, key=lambda x: mae(train, lambda c: c["fc"] + x))
        if way == "forecast":
            return cc, [0.0] * len(nb.BANDS)
        kb = []
        for bi in range(len(nb.BANDS)):
            rows = [c for c in train if nb.band_of(c["errs"][0][0]) == bi]
            if len(rows) < 100:
                kb.append(0.0)
                continue
            kb.append(min(KS, key=lambda k: mae(rows, lambda c: pred(c, way, cc, [k] * len(nb.BANDS)))))
        return cc, kb

    ways = ["forecast", "nearest", "idw", "nearest_cheap"]
    regions = sorted({c["region"] for c in cases})
    held = {(w, r): fit([c for c in cases if c["region"] != r], w) for w in ways for r in regions}
    allfit = {w: fit(cases, w) for w in ways}
    print("fitted on all regions (c, k per band", [f"{a}-{b}km" for a, b in nb.BANDS], "):")
    for w in ways:
        print(f"  {w:<14} c={allfit[w][0]:+.1f} k={allfit[w][1]}")
    report = {"all": {w: {"c": allfit[w][0], "k": allfit[w][1]} for w in ways}, "regions": {}}

    print("\n## Today's high by evening, MAE °C, held out by region")
    print(f"  {'region':<10} {'n':>5} " + " ".join(f"{w:>14}" for w in ways))
    for r in regions + ["ALL"]:
        rows = [c for c in cases if r == "ALL" or c["region"] == r]
        vals = {w: mae(rows, lambda c, w=w: pred(c, w, *held[(w, c["region"])])) for w in ways}
        print(f"  {r:<10} {len(rows):>5} " + " ".join(f"{vals[w]:>14.3f}" for w in ways))
        report["regions"][r] = {"n": len(rows), **vals}

    print("\n## By distance to the nearest neighbour (held out)")
    for bi, (a, b) in enumerate(nb.BANDS):
        rows = [c for c in cases if nb.band_of(c["errs"][0][0]) == bi]
        if rows:
            print(f"  {a}-{b} km n={len(rows):>5}: " + "  ".join(
                f"{w} {mae(rows, lambda c, w=w: pred(c, w, *held[(w, c['region'])])):.3f}" for w in ways))

    print("\n## By airport: forecast -> nearest (held out)")
    worse = 0
    for icao in sorted({c["icao"] for c in cases}):
        rows = [c for c in cases if c["icao"] == icao]
        f0 = mae(rows, lambda c: pred(c, "forecast", *held[("forecast", c["region"])]))
        f1 = mae(rows, lambda c: pred(c, "nearest", *held[("nearest", c["region"])]))
        worse += f1 > f0
        print(f"  {icao} {rows[0]['region']:<10} n={len(rows):>3} {rows[0]['errs'][0][0]:5.1f} km: {f0:.2f} -> {f1:.2f}"
              f"{'  WORSE' if f1 > f0 else ''}")
    print(f"airports made worse: {worse}")
    with open("dayhigh-report.json", "w") as f:
        json.dump(report, f, indent=1)


if __name__ == "__main__":
    main()
