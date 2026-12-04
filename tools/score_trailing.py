#!/usr/bin/env python3
"""Does a nearby airport's recent error make the morning forecast of today's high and low better?

score_highlow.py found that a place's own error over the last two weeks predicts today's
(morning high 0.97 -> 0.92 °C, low 1.14 -> 1.04, better in every region, held out). But the app
has no thermometer of record at most places (Milton's nearest airports are 25-35 km away), so
the question that decides whether it can ship is whether the error carries over to a place
some km away. Each airport in turn is "here"; the others of its metro area are its neighbours.

    here = models' high here + c + k(distance) * (neighbours' mean error over the last W days)

- Truth: each airport's hourly METARs (IEM), warmest / coldest hour of its local solar day.
- Forecast: the mean of six global models from Open-Meteo's Previous Runs archive, the same
  hours. Lead 0 is the forecast made that morning (the run of the same day), lead 1 the day before.
- Trailing error: mean (recorded - forecast) over the W days before (ending yesterday for lead 0,
  the day before yesterday for lead 1), same lead.
- c, k per distance band and W fitted on every region except the one scored (held out by region).

Ways (MAE °C):
  forecast   models + c
  own        + k * own trailing error (the best case: a station of record right here)
  nbr        + k(band) * inverse-distance mean of the neighbours' trailing errors

Run by .github/workflows/score-trailing.yml.
"""
import json, os, sys
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import score_regions as sr  # noqa: E402
import score_neighbours as nb  # noqa: E402

MONTHS = os.environ.get("TR_MONTHS", "2026-01,2026-02,2026-04,2026-07,2026-10,2026-11").split(",")
LEADS = [0, 1]
WS = [7, 14, 21]
KS = [i / 20 for i in range(0, 21)]
CS = [i / 10 for i in range(-25, 26)]


def prev_runs(lat, lon, month, tag):
    a = date.fromisoformat(month + "-01")
    b = (a.replace(day=28) + timedelta(days=4)).replace(day=1) - timedelta(days=1)
    b = min(b, nb.END)
    vars_ = ["temperature_2m"] + [f"temperature_2m_previous_day{n}" for n in LEADS if n]
    q = {"latitude": round(lat, 4), "longitude": round(lon, 4), "hourly": ",".join(vars_),
         "models": ",".join(nb.MODELS), "timezone": "GMT", "timeformat": "iso8601",
         "start_date": a.isoformat(), "end_date": b.isoformat()}
    url = "https://previous-runs-api.open-meteo.com/v1/forecast?" + sr.urllib.parse.urlencode(q)
    units = max(1.0, len(vars_) * len(nb.MODELS) / 10) * max(1.0, ((b - a).days + 1) / 14)
    d = sr.fetch(url, f"tr-{tag}-{month}-{b}.json", units)
    if not d:
        return {}
    h = d.get("hourly", {})
    times = h.get("time", [])
    out = {}
    for lead, v in zip(LEADS, vars_):
        series = {m: {t: x for t, x in zip(times, h.get(f"{v}_{m}") or []) if x is not None} for m in nb.MODELS}
        out[lead] = nb.mean_series(series)
    return out


def day_extremes(series, lon):
    """{local solar day: (max, min)} for days with all 24 hours."""
    by = defaultdict(list)
    off = timedelta(hours=lon / 15)
    for k, v in series.items():
        ts = datetime.strptime(k[:13], "%Y-%m-%dT%H")
        by[(ts + off).date()].append(v)
    return {d: (max(v), min(v)) for d, v in by.items() if len(v) >= 23}


def main():
    sr.END = nb.END
    stations = {}
    for region, groups in nb.GROUPS.items():
        for gi, g in enumerate(groups):
            for icao in g:
                obs, lat, lon = sr.metars(icao)
                if len(obs) < 1500 or lat is None:
                    continue
                stations[icao] = {"region": region, "group": (region, gi), "lat": lat, "lon": lon,
                                  "truth": day_extremes(obs, lon)}
    print(f"{len(stations)} airports with observations", file=sys.stderr, flush=True)
    if os.environ.get("NB_STAGE") == "obs":
        return
    for n, (icao, st) in enumerate(stations.items()):
        fc = {lead: {} for lead in LEADS}
        for month in MONTHS:
            got = prev_runs(st["lat"], st["lon"], month, icao)
            for lead in LEADS:
                fc[lead].update(day_extremes(got.get(lead, {}), st["lon"]))
        st["fc"] = fc
        if n % 20 == 0:
            print(f"  {n}/{len(stations)}", file=sys.stderr, flush=True)

    report = {}
    for kind, ix in (("high", 0), ("low", 1)):
        for lead in LEADS:
            err = {}     # icao -> {day: recorded - forecast}
            for icao, st in stations.items():
                f = st["fc"][lead]
                err[icao] = {d: st["truth"][d][ix] - f[d][ix] for d in f if d in st["truth"]}

            def trailing(icao, day, W):
                last = day - timedelta(days=1 + lead)
                v = [err[icao].get(last - timedelta(days=i)) for i in range(W)]
                v = [x for x in v if x is not None]
                return sum(v) / len(v) if len(v) >= W // 2 else None

            cases = []
            for icao, st in stations.items():
                nbrs = sorted((nb.km((st["lat"], st["lon"]), (so["lat"], so["lon"])), o)
                              for o, so in stations.items() if o != icao and so["group"] == st["group"])
                nbrs = [(dd, o) for dd, o in nbrs if nb.band_of(dd) is not None]
                for day, e in err[icao].items():
                    own = {W: trailing(icao, day, W) for W in WS}
                    nt = {W: [(dd, t) for dd, o in nbrs if (t := trailing(o, day, W)) is not None] for W in WS}
                    cases.append({"icao": icao, "region": st["region"], "e": e, "own": own, "nbr": nt,
                                  "band": nb.band_of(nbrs[0][0]) if nbrs else None})

            def pred(c, way, cc, W, kb):
                """Predicted error (what has to be added to the models)."""
                if way == "own":
                    t = c["own"][W]
                    return cc + (kb[0] * (t - cc) if t is not None else 0)
                if way == "nbr":
                    full = c["nbr"][W]
                    if not full:
                        return cc
                    w = [(1 / dd ** 2, kb[nb.band_of(dd)] * (t - cc)) for dd, t in full]
                    return cc + sum(a * b for a, b in w) / sum(a for a, _ in w)
                return cc

            def mae(rows, f):
                return sum(abs(c["e"] - f(c)) for c in rows) / len(rows) if rows else float("nan")

            def fit(train, way):
                cc = min(CS, key=lambda x: mae(train, lambda c: x))
                if way == "forecast":
                    return cc, WS[0], [0.0] * len(nb.BANDS)
                best = None
                for W in WS:
                    if way == "own":
                        k = min(KS, key=lambda k: mae(train, lambda c: pred(c, way, cc, W, [k])))
                        kb = [k]
                    else:
                        kb = []
                        for bi in range(len(nb.BANDS)):
                            rows = [c for c in train if c["band"] == bi]
                            if len(rows) < 200:
                                kb.append(0.0)
                                continue
                            kb.append(min(KS, key=lambda k: mae(rows, lambda c: pred(c, way, cc, W, [k] * len(nb.BANDS)))))
                    m = mae(train, lambda c: pred(c, way, cc, W, kb))
                    if best is None or m < best[0]:
                        best = (m, W, kb)
                return cc, best[1], best[2]

            ways = ["forecast", "own", "nbr"]
            regions = sorted({c["region"] for c in cases})
            held = {(w, r): fit([c for c in cases if c["region"] != r], w) for w in ways for r in regions}
            allfit = {w: fit(cases, w) for w in ways}
            key = f"{kind}-d{lead}"
            print(f"\n## {kind}, lead {lead}: MAE °C held out by region  (all-region fit: "
                  + "; ".join(f"{w} c={allfit[w][0]:+.1f} W={allfit[w][1]} k={allfit[w][2]}" for w in ways) + ")")
            report[key] = {"fit": {w: list(allfit[w]) for w in ways}, "regions": {}}
            print(f"  {'region':<10} {'n':>6} " + " ".join(f"{w:>9}" for w in ways))
            for r in regions + ["ALL"]:
                rows = [c for c in cases if r == "ALL" or c["region"] == r]
                vals = {w: mae(rows, lambda c, w=w: pred(c, w, *held[(w, c["region"])])) for w in ways}
                print(f"  {r:<10} {len(rows):>6} " + " ".join(f"{vals[w]:>9.3f}" for w in ways))
                report[key]["regions"][r] = {"n": len(rows), **vals}
            print("  by distance to the nearest neighbour:")
            for bi, (a, b) in enumerate(nb.BANDS):
                rows = [c for c in cases if c["band"] == bi]
                if rows:
                    print(f"    {a}-{b} km n={len(rows):>6}: " + "  ".join(
                        f"{w} {mae(rows, lambda c, w=w: pred(c, w, *held[(w, c['region'])])):.3f}" for w in ways))
            worse = sum(
                mae(rs, lambda c: pred(c, "nbr", *held[("nbr", c["region"])])) >
                mae(rs, lambda c: pred(c, "forecast", *held[("forecast", c["region"])]))
                for rs in [[c for c in cases if c["icao"] == i] for i in stations] if rs)
            print(f"  airports made worse by nbr: {worse} of {len(stations)}")
            report[key]["worse"] = worse
    with open("trailing-report.json", "w") as f:
        json.dump(report, f, indent=1, default=str)


if __name__ == "__main__":
    main()
