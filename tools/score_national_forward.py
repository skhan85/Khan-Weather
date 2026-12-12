#!/usr/bin/env python3
"""Score the live national forecast log (tools/log_national.py, branch national-log) against
airport observations: does any national service make the app's forecast better, and where?

For every logged snapshot and airport:
  app      = the app's regional blend (Packages/WeatherCore/blend-regions.json, byDay weights by
             lead day) of the Open-Meteo models logged with it, plus DWD MOSMIX at the app's own
             weight (ModelBlend.mosmixWeight) where the airport has a MOSMIX station, plus NOAA
             LAMP/MOS at NoaaMos.bandWeights where logged (US airports, from 2026-12-12)
  +source  = (1 - w) * app + w * source, for w in WEIGHTS
Same win rule as score_national.py: w is chosen on the region's other airports and scored on
the airport left out; a source wins a day row only if that held-out score beats the app by at
least 1% and is better at 60% or more of the airports. Rows for MOSMIX ask instead whether its
weight should change (app without MOSMIX + w * MOSMIX).

  python3 score_national_forward.py <national-log dir>
"""
import csv, glob, gzip, io, json, os, sys, time, urllib.parse, urllib.request
from collections import defaultdict
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from log_national import AIRPORTS, IDS, REGIONS, region_of  # noqa: E402

TABLE = os.path.join(HERE, "..", "Packages", "WeatherCore", "blend-regions.json")
MOSMIX_W = 0.12
NOAA_BANDS = [(24, 0.35), (48, 0.30), (72, 0.25)]
WEIGHTS = [0.0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
SOURCES = ["nws", "metno", "metoffice", "mosmix"]
DAYS = 6
MIN_AIRPORTS = 3
UA = "weather-verify/1.0"


def load_log(d):
    snaps = defaultdict(dict)   # (t, icao) -> src -> {hour: °C}
    for f in sorted(glob.glob(os.path.join(d, "*.jsonl.gz"))):
        for line in gzip.open(f, "rt"):
            r = json.loads(line)
            snaps[(r["t"], r["st"])][r["src"]] = {int(h): v for h, v in r["h"] if v is not None}
    return snaps


def metars(icao, start, end):
    q = {"station": icao, "data": "tmpc", "year1": start.year, "month1": start.month, "day1": start.day,
         "year2": end.year, "month2": end.month, "day2": end.day, "tz": "Etc/UTC",
         "format": "onlycomma", "missing": "empty", "report_type": [3, 4]}
    url = "https://mesonet.agron.iastate.edu/cgi-bin/request/asos.py?" + urllib.parse.urlencode(q, doseq=True)
    for i in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=90) as r:
                body = r.read().decode()
            break
        except Exception as e:
            print(f"  {icao}: {e}", file=sys.stderr, flush=True)
            time.sleep(10 * (i + 1))
    else:
        return {}
    best = {}
    for row in csv.DictReader(io.StringIO(body)):
        try:
            v = float(row["tmpc"])
            ts = datetime.strptime(row["valid"], "%Y-%m-%d %H:%M").replace(tzinfo=timezone.utc)
        except (ValueError, KeyError, TypeError):
            continue
        if not -70 < v < 60:
            continue
        hour = (ts + timedelta(minutes=30)).replace(minute=0)
        off = abs((ts - hour).total_seconds())
        if off > 1200:
            continue
        k = int(hour.timestamp())
        if k not in best or off < best[k][0]:
            best[k] = (off, v)
    return {k: v for k, (_, v) in best.items()}


def main():
    logdir = sys.argv[1]
    snaps = load_log(logdir)
    table = json.load(open(TABLE))
    regs = {r["id"]: r for r in table["regions"]}
    where = {a: (la, lo) for a, la, lo in AIRPORTS}
    ts = sorted({t for t, _ in snaps})
    start = datetime.fromtimestamp(ts[0], timezone.utc).date()
    end = datetime.fromtimestamp(ts[-1], timezone.utc).date() + timedelta(days=DAYS + 1)
    end = min(end, datetime.now(timezone.utc).date() + timedelta(days=1))
    print(f"{len(ts)} snapshots {start}..{datetime.fromtimestamp(ts[-1], timezone.utc):%Y-%m-%d %H}Z, "
          f"{len({a for _, a in snaps})} airports", flush=True)
    obs = {}
    for a in where:
        obs[a] = metars(a, start, end)
        print(f"  {a}: {len(obs[a])} obs hours", flush=True)
        time.sleep(2)

    # err[src][region][day][airport] -> list of (app_err, src_value - truth... ) kept as
    # (app, base_without_mosmix, src, truth) so any weight can be scored later.
    pts = defaultdict(lambda: defaultdict(lambda: defaultdict(list)))   # src -> day -> airport -> [(app, src, truth)]
    for (t, a), series in snaps.items():
        la, lo = where[a]
        reg = region_of(la, lo)
        r = regs.get(reg, table["global"])
        for h in sorted({h for s in series.values() for h in s}):
            truth = obs[a].get(h)
            if truth is None or h <= t:
                continue
            day = (h - t) // 86400
            if day >= DAYS:
                continue
            w = r["byDay"][min(day, len(r["byDay"]) - 1)]
            tot = val = 0.0
            for name, wt in w.items():
                v = series.get("om:" + IDS[name], {}).get(h)
                if v is not None:
                    tot += wt; val += wt * v
            if tot < 0.6:
                continue
            blend = val / tot
            mx = series.get("mosmix", {}).get(h)
            app = blend if mx is None else (1 - MOSMIX_W) * blend + MOSMIX_W * mx
            nm = series.get("noaamos", {}).get(h)
            nw = next((w for up, w in NOAA_BANDS if h - t <= up * 3600), 0)
            if nm is not None and nw:
                blend = (1 - nw) * blend + nw * nm
                app = (1 - nw) * app + nw * nm
            for src in SOURCES:
                v = series.get(src, {}).get(h)
                if v is None:
                    continue
                base = blend if src == "mosmix" else app
                pts[src][day][a].append((base, v, truth, app))

    def mae(rows, w):
        return sum(abs((1 - w) * b + w * v - y) for b, v, y, _ in rows) / len(rows)

    report = {}
    groups = [(rid, [a for a, la, lo in AIRPORTS if region_of(la, lo) == rid]) for rid, _ in REGIONS]
    groups.append(("canada", [a for a, _, _ in AIRPORTS if a.startswith("C")]))
    groups.append(("us", [a for a, _, _ in AIRPORTS if a.startswith("K")]))
    groups.append(("all", [a for a, _, _ in AIRPORTS]))
    for src in SOURCES:
        print(f"\n=== {src} ({'weight vs app without it; app uses ' + str(MOSMIX_W) if src == 'mosmix' else 'added to app'})")
        for rid, members in groups:
            line = []
            for day in range(DAYS):
                by = {a: pts[src][day][a] for a in members if len(pts[src][day].get(a, [])) >= 20}
                if len(by) < MIN_AIRPORTS:
                    continue
                app_err = held = 0.0; n = 0; better = 0; picks = []
                for a, rows in by.items():
                    others = [x for b, rr in by.items() if b != a for x in rr]
                    wa = min(WEIGHTS, key=lambda w: mae(others, w))
                    picks.append(wa)
                    ea = sum(abs(x[3] - x[2]) for x in rows) / len(rows)
                    eh = mae(rows, wa)
                    app_err += ea * len(rows); held += eh * len(rows); n += len(rows)
                    better += eh < ea - 1e-9
                allrows = [x for rr in by.values() for x in rr]
                wfull = min(WEIGHTS, key=lambda w: mae(allrows, w))
                ea, eh = app_err / n, held / n
                win = eh <= ea * 0.99 and better >= 0.6 * len(by)
                report.setdefault(src, {}).setdefault(rid, {})[day] = dict(
                    airports=len(by), hours=n, app=round(ea, 3), held_out=round(eh, 3),
                    better_at=f"{better}/{len(by)}", weight=wfull, win=win)
                line.append(f"d{day} {ea:.3f}->{eh:.3f} w{wfull:.2f} {better}/{len(by)}{' WIN' if win else ''}")
            if line:
                print(f"  {rid:9s} " + " | ".join(line), flush=True)
    json.dump(report, open("national-forward-report.json", "w"), indent=1)


if __name__ == "__main__":
    main()
