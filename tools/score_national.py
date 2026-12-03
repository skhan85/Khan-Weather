#!/usr/bin/env python3
"""Score free national forecast sources against the app's blend, region by region.

The app's blend (Packages/WeatherCore/blend-regions.json) was fitted by tools/score_regions.py.
This script asks whether any other free source makes it better anywhere:

- More national models on Open-Meteo's Single Runs archive that the blend doesn't use yet
  (CANDIDATES: Australia's BoM ACCESS-G, Korea's KMA, Japan's JMA GSM, China's CMA, Italy's ARPAE,
  MeteoSwiss, Canada's RDPS, NOAA's AI GFS, ...). A model whose archive is empty is just skipped.
- NOAA's station forecasts (MOS) for US airports, from the Iowa Environmental Mesonet archive:
  GFS MOS, GFS extended MOS, LAMP and the National Blend's station text (NBS). These are made
  for the airport itself, so a win there only holds right next to an airport.

Set-up as in score_regions.py: the ~65 airports' METARs, single runs every EVERY days
alternating 00/12 UTC, app opened at run + 5 h, six day rows. For each region and day row:
  app      = the app's weights as they are now
  refit    = weights refitted over the app's models only (held out by airport)
  +source  = weights refitted over the app's models plus that one source (held out by airport)
all scored on the same hours (the hours the source covers). A source "wins" a day row only when
+source beats both app and refit by at least 1% held out. Weights are never fitted to one place:
every score is on airports left out of the fit, and a region needs MIN_STATIONS airports.

Writes national-report.json and prints a report.

  python3 score_national.py
"""
import hashlib, json, os, sys, time, urllib.error, urllib.parse, urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta

import score_regions as sr

START = date.fromisoformat(os.environ.get("NAT_START", "2026-04-04"))
END = date.fromisoformat(os.environ.get("NAT_END", "2026-11-20"))
EVERY = int(os.environ.get("NAT_EVERY", "8"))
DAYS = 6
TABLE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Packages", "WeatherCore", "blend-regions.json")

NAMES = dict(sr.NAMES, metno_seamless="norway", meteoswiss_icon_seamless="swiss",
             ncep_aigfs025="usAI", jma_gsm="japanGlobal")
IDS = {v: k for k, v in NAMES.items()}

# Open-Meteo models to try, per region ("*" = everywhere). Probed 2026-11-28 (probe_national.py).
# BoM's ACCESS-G and Korea's KMA have no Single Runs archive (logged live by log_national.py
# instead); models that are already inside a "seamless" one the app uses (ICON-D2/EU, AROME,
# HARMONIE) aren't tried on their own.
CANDIDATES = json.loads(os.environ.get("NAT_CANDIDATES", "{}")) or {
    "*": ["ncep_aigfs025", "cma_grapes_global", "jma_gsm"],
    "na_east": ["gem_regional", "ncep_rrfs_conus"],
    "na_west": ["gem_regional", "ncep_rrfs_conus"],
    "europe": ["italia_meteo_arpae_icon_2i", "meteoswiss_icon_seamless", "metno_nordic"],
    "east_asia": ["jma_msm"],
}
# IEM MOS products at North American airports (the National Blend's station text covers
# Canadian airports too). Each is taken from the 00/12 UTC run, out well before the app opens
# at run + 5 h (LAMP and the NBM really run every hour or more often, so this is a little
# unfair to them, never to the blend).
MOS = {
    "mos_gfs": "GFS",      # GFS MOS (MAV), 3-hourly to 72 h
    "mos_gfsx": "MEX",     # GFS extended MOS, to 8 days
    "mos_lamp": "LAV",     # GFS LAMP, hourly to 25 h
    "mos_nbs": "NBS",      # National Blend station text, to 72 h
    "mos_nbe": "NBE",      # National Blend extended station text, to 8 days
}
MOS_SKIP = set()           # (station, model) the archive doesn't have
EXTRA_STATIONS = os.environ.get("NAT_EXTRA_STATIONS", "KHIO,KPDX,KMCO,KSFB,KORL").split(",")
# What the app would use: one hourly NOAA series, LAMP to 25 h, then GFS MOS to 72 h, then
# extended MOS, each filled in hour by hour between its 1/3/6-hourly steps ("mos_chain").
# And the same series from a nearby airport instead ("mos_near_<band>"), to see how far from
# an airport its station forecast still helps. km are airport-to-airport.
NEIGHBOURS = {"KORD": ("KMDW", 16), "KSEA": ("KBFI", 12), "KSFO": ("KOAK", 18), "KDFW": ("KDAL", 18),
              "KMSP": ("KSTP", 14), "KPHX": ("KSDL", 21), "KLAX": ("KSMO", 11), "KATL": ("KPDK", 30),
              "KBOS": ("KBED", 24), "KMIA": ("KFLL", 33), "KDCA": ("KIAD", 37), "KDEN": ("KAPA", 33),
              "KHIO": ("KPDX", 28), "KPDX": ("KHIO", 28), "KMCO": ("KORL", 13), "KORL": ("KMCO", 13),
              "KSFB": ("KORL", 26), "KSLC": ("KOGD", 50)}
BANDS_KM = [(0, 15), (15, 25), (25, 40), (40, 60)]
MIN_STATIONS = sr.MIN_STATIONS
WIN = 0.99
FIXED_W = [0.1, 0.2, 0.3, 0.4, 0.5]


def table():
    t = json.load(open(TABLE))
    regs = {r["id"]: r for r in t["regions"]}
    regs["global"] = t["global"]
    return regs


def f_to_c(v):
    return (v - 32) * 5 / 9


def iem_json(url, name):
    """Cached GET; a 404 (no such station/run) is cached as empty too."""
    path = os.path.join(sr.CACHE, name)
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    os.makedirs(sr.CACHE, exist_ok=True)
    d = None
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "weather-verify/1.0"})
            with urllib.request.urlopen(req, timeout=40) as r:
                d = json.load(r)
            break
        except urllib.error.HTTPError as e:
            if e.code in (404, 422):
                d = {}
                break
            time.sleep(10 * (attempt + 1))
        except Exception:
            time.sleep(10 * (attempt + 1))
    if d is not None:
        with open(path, "w") as f:
            json.dump(d, f)
    return d or {}


def mos_series(icao, model, runtime):
    """{UTC hour 'YYYY-MM-DDTHH:00': °C} from one MOS run at one station, or {}."""
    if (icao, model) in MOS_SKIP:
        return {}
    q = {"station": icao, "model": model, "runtime": runtime.strftime("%Y-%m-%d %H:00Z")}
    url = "https://mesonet.agron.iastate.edu/api/1/mos.json?" + urllib.parse.urlencode(q)
    d = iem_json(url, f"mos-{icao}-{model}-{runtime:%Y%m%d%H}.json")
    rows = d.get("data", []) if isinstance(d, dict) else []
    out = {}
    for r in rows:
        ft, v = r.get("ftime"), r.get("tmp")
        if ft is None or v is None:
            continue
        try:
            v = float(v)
        except (TypeError, ValueError):
            continue
        if v > 900:
            continue
        ts = ft.replace(" ", "T")[:13] + ":00"
        out[ts] = f_to_c(v)
    return out


def fill(series, max_gap=6):
    """Hourly values between a forecast's steps, straight-line, gaps up to max_gap hours."""
    pts = sorted((datetime.strptime(t, "%Y-%m-%dT%H:00"), v) for t, v in series.items())
    out = {}
    for (t0, v0), (t1, v1) in zip(pts, pts[1:]):
        gap = int((t1 - t0).total_seconds() // 3600)
        if gap > max_gap:
            continue
        for k in range(gap):
            out[(t0 + timedelta(hours=k)).strftime("%Y-%m-%dT%H:00")] = v0 + (v1 - v0) * k / gap
    if pts:
        out[pts[-1][0].strftime("%Y-%m-%dT%H:00")] = pts[-1][1]
    return out


def mos_chain(icao, run):
    """LAMP (hourly, to 25 h), then GFS MOS (3-hourly, filled in) to 72 h. Extended MOS gives
    only 12-hourly temperatures, too coarse for hourly use, so the chain stops at 72 h."""
    out = fill(mos_series(icao, "GFS", run), 3)
    out.update(fill(mos_series(icao, "LAV", run), 3))
    return out


def main():
    regs = table()
    stations = []
    for icao in sr.STATIONS + [s for s in EXTRA_STATIONS if s]:
        obs, lat, lon = sr.metars(icao)
        if len(obs) < 1500 or lat is None:
            print(f"{icao}: only {len(obs)} reports, skipped", file=sys.stderr, flush=True)
            continue
        stations.append((icao, lat, lon, sr.region_of(lat, lon), obs))
    if os.environ.get("NAT_STAGE") == "obs":
        return

    runs = []
    d, k = START, 0
    while d <= END:
        runs.append(datetime(d.year, d.month, d.day, 0 if k % 2 == 0 else 12))
        d += timedelta(days=EVERY)
        k += 1

    rows = defaultdict(list)       # (icao, day) -> [{model: err}]
    seen = defaultdict(int)        # source -> scored hours
    for icao, lat, lon, reg, obs in stations:
        app = regs.get(reg, regs["global"])
        app_ids = [IDS[m] for m in app["models"]]
        na = sr.in_north_america(lat, lon)
        cands = CANDIDATES.get("*", []) + CANDIDATES.get(reg, [])
        # One call per run for the app's models and the candidates together (Open-Meteo's free
        # tier is 10,000 calls a day per IP); sr.single_run asks model by model only when one
        # missing run fails the whole call.
        both = app_ids + [m for m in cands if m not in app_ids]

        def load(run):
            if sr.DAILY_LIMIT[0]:
                return run, {}
            q = {"latitude": round(lat, 4), "longitude": round(lon, 4), "hourly": "temperature_2m",
                 "models": ",".join(both), "run": run.strftime("%Y-%m-%dT%H:%M"), "timezone": "GMT",
                 "forecast_days": 7}
            url = "https://single-runs-api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q)
            d = sr.fetch(url, f"nat-{icao}-{run:%Y%m%d%H}-{len(both)}-{hashlib.md5(','.join(both).encode()).hexdigest()[:8]}.json",
                         max(1.0, len(both) / 10))
            s = {}
            if d:
                h = d.get("hourly", {})
                for m in both:
                    vals = h.get(f"temperature_2m_{m}") or []
                    ser = {t: v for t, v in zip(h.get("time", []), vals) if v is not None}
                    if ser:
                        s[m] = ser
            elif not sr.DAILY_LIMIT[0]:
                # One missing run fails the whole call: the app's models together, then each
                # candidate on its own.
                s = sr.single_run(lat, lon, app_ids, run, icao, 7)
                for m in cands:
                    s.update(sr.single_run(lat, lon, [m], run, icao, 7))
            if na:
                for name, model in MOS.items():
                    ms = mos_series(icao, model, run)
                    if ms:
                        s[name] = ms
                ch = mos_chain(icao, run)
                if ch:
                    s["mos_chain"] = ch
                if icao in NEIGHBOURS:
                    other, km = NEIGHBOURS[icao]
                    ch = mos_chain(other, run)
                    band = next((f"{a}_{b}" for a, b in BANDS_KM if a <= km < b), None)
                    if ch and band:
                        s[f"mos_near_{band}"] = ch
            return run, s

        # A station the archive has no MOS for at all: don't ask for every run.
        if na:
            for name, model in MOS.items():
                if not mos_series(icao, model, datetime(2026, 10, 1, 0)) and not mos_series(icao, model, datetime(2026, 6, 1, 12)):
                    MOS_SKIP.add((icao, model))
                    print(f"  {icao}: no {model}", file=sys.stderr, flush=True)

        with ThreadPoolExecutor(3) as pool:
            for run, series in pool.map(load, runs):
                issue = run + timedelta(hours=sr.ISSUE_DELAY)
                for lead in range(24 * DAYS):
                    t = (issue + timedelta(hours=lead)).strftime("%Y-%m-%dT%H:00")
                    o = obs.get(t)
                    if o is None:
                        continue
                    e = {m: s[t] - o for m, s in series.items() if t in s}
                    day = lead // 24
                    if na and day <= 1:
                        e.pop("gfs_seamless", None)
                    if sum(m in e for m in app_ids) >= 3:
                        rows[(icao, day)].append(e)
                        for m in e:
                            seen[m] += 1
        print(f"  {icao} {reg}: {sum(len(rows[(icao, n)]) for n in range(DAYS))} hours", file=sys.stderr, flush=True)

    if sr.DAILY_LIMIT[0]:
        print("Open-Meteo's daily limit was reached; the cache keeps what came in. Run again tomorrow.")
        sys.exit(3)

    by_region = defaultdict(list)
    for icao, lat, lon, reg, obs in stations:
        by_region[reg].append(icao)

    report = {"period": [START.isoformat(), END.isoformat()], "every_days": EVERY, "hours_per_source": dict(seen),
              "regions": {}}

    def fit_on(rows_, members):
        sr.ALL = members
        sr.STATS.clear()
        st = sr.stats(rows_)
        S, N, cover, n = st
        mem = [m for i, m in enumerate(members) if n and cover[i] >= sr.COVER * n]
        return sr.fit(st, mem) if mem else {}

    for reg, icaos in sorted(by_region.items()):
        app = regs.get(reg, regs["global"])
        app_ids = [IDS[m] for m in app["models"]]
        res = {"stations": icaos, "days": []}
        for n in range(DAYS):
            app_w = {IDS[m]: w for m, w in app["byDay"][n].items()}
            srcs = sorted({m for s in icaos for e in rows[(s, n)] for m in e} - set(app_ids))
            day = {}
            for src in srcs:
                with_src = {s: [e for e in rows[(s, n)] if src in e] for s in icaos}
                have = [s for s in icaos if len(with_src[s]) >= 50]
                if not have:
                    continue
                tot = {"app": 0.0, "refit": 0.0, "plus": 0.0, "alone": 0.0}
                hours = 0
                better = 0
                held = len(have) >= MIN_STATIONS
                for s in have:
                    test = with_src[s]
                    train = [e for x in have if x != s for e in with_src[x]] if held else []
                    w_refit = fit_on(train, app_ids) if held else app_w
                    w_plus = fit_on(train, app_ids + [src]) if held else {}
                    hn = len(test)
                    hours += hn
                    tot["app"] += sr.mae(test, app_w) * hn
                    tot["refit"] += sr.mae(test, w_refit) * hn
                    tot["alone"] += sum(abs(e[src]) for e in test)
                    if held:
                        p_ = sr.mae(test, w_plus)
                        tot["plus"] += p_ * hn
                        better += p_ < sr.mae(test, w_refit)
                # As the app applies a station forecast: (1 - w) x app blend + w x source.
                # No fitting, so no held-out step needed; one line per weight.
                fixed = {}
                for w in FIXED_W:
                    err = sum(abs((1 - w) * sr.blend_err(e, app_w) + w * e[src]) for x in have for e in with_src[x])
                    fixed[str(w)] = round(err / hours, 3)
                r = {k: round(v / hours, 3) for k, v in tot.items() if v or k != "plus"}
                r["fixed"] = fixed
                # Airports where the best fixed weight beats the app alone.
                bw = min(FIXED_W, key=lambda w: fixed[str(w)])
                r["fixed_better_at"] = round(sum(
                    sum(abs((1 - bw) * sr.blend_err(e, app_w) + bw * e[src]) for e in with_src[x])
                    < sum(abs(sr.blend_err(e, app_w)) for e in with_src[x]) for x in have) / len(have), 2)
                r["hours"] = hours
                r["stations"] = len(have)
                r["bias"] = round(sum(e[src] for s in have for e in with_src[s]) / hours, 3)
                if held:
                    allw = fit_on([e for s in have for e in with_src[s]], app_ids + [src])
                    r["weight"] = round(allw.get(src, 0.0), 3)
                    r["weights"] = {NAMES.get(m, m): round(w, 3) for m, w in allw.items()}
                    r["better_at"] = round(better / len(have), 2)
                    # A win must hold at most airports, not ride on a few.
                    r["wins"] = r["plus"] < min(r["app"], r["refit"]) * WIN and r["better_at"] >= 0.6
                day[src] = r
            res["days"].append(day)
        report["regions"][reg] = res

    with open("national-report.json", "w") as f:
        json.dump(report, f, indent=1)
    print("hours per source:", json.dumps(dict(sorted(seen.items()))))
    for reg, res in report["regions"].items():
        print(f"\n## {reg} ({len(res['stations'])} airports)")
        for n, day in enumerate(res["days"]):
            for src, r in sorted(day.items()):
                flag = "WIN" if r.get("wins") else "   "
                print(f"  day{n} {flag} {src:28s} app={r['app']:.3f} refit={r['refit']:.3f} "
                      f"plus={r.get('plus', float('nan')):.3f} alone={r['alone']:.3f} bias={r['bias']:+.2f} "
                      f"w={r.get('weight', '-')} better_at={r.get('better_at', '-')} n={r['hours']} st={r['stations']}")
                if src.startswith("mos_"):
                    print(f"        fixed {r['fixed']} better_at={r['fixed_better_at']}")
    print("\nNATIONAL-REPORT-JSON")
    print(json.dumps(report["regions"]))


if __name__ == "__main__":
    main()
