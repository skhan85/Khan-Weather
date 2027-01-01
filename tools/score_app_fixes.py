#!/usr/bin/env python3
"""Try fixes for Khan Weather's daily high and low on the app forecast log (tools/log_apps.py),
scored against the same stations as tools/score_apps.py, before changing the app.

The log holds what the real app showed each evening at the 8 family places, plus its next 60
hourly temperatures. For Khan Weather only, this tries:

- shift      every high (or low) moved by a fixed amount
- lift       tomorrow's high rebuilt as warmest hour + f x (the app's lift above its warmest
             hour, less the 0.3 allowance) + a, to see whether the per-model peak lift overshoots
- trailing   each place's own recent error (mean over the last W evenings whose truth was known
             when that evening's forecast was made), times k, taken off

Highs logged before the 20 Dec 2026 change (highAllowance 0.9 -> 0.3) are lowered by 0.6 first so
every evening matches today's app. Shifts are also fitted on the first half of the evenings and
scored on the second half (time split), so a fit can't just memorise the month.

  python3 score_app_fixes.py app-forecast-log.jsonl
"""
import json
import os
import sys
from collections import defaultdict
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from log_apps import PLACES  # noqa: E402
import score_apps as sa  # noqa: E402

CHANGE_DAY = "2026-12-20"   # highAllowance 0.9 -> 0.3 (PR 167, 20 Dec 00:26 Toronto)
OLD_HIGH_EXTRA = 0.6
QS = [("tomorrow_high", "Tomorrow's high"), ("tonight_low", "Tonight's low"),
      ("tomorrow_night_low", "Tomorrow night's low")]
TZ = {p["id"]: ZoneInfo(p["tz"]) for p in PLACES}


def truth_end(snap, q):
    d = date.fromisoformat(snap["date"])
    tz = TZ[snap["place"]]
    if q == "tonight_low":
        return sa.window(tz, d, 19, 1, 7)[1]
    if q == "tomorrow_high":
        return sa.window(tz, d + timedelta(days=1), 7, 0, 19)[1]
    return sa.window(tz, d + timedelta(days=1), 19, 1, 7)[1]


def warmest_tomorrow(snap):
    """Warmest logged hour on tomorrow's calendar day (the hours the app's high is built from)."""
    tz = TZ[snap["place"]]
    d1 = date.fromisoformat(snap["date"]) + timedelta(days=1)
    vals = [h[1] for h in snap["sources"]["khan"].get("hourly", [])
            if h[1] is not None and datetime.fromtimestamp(h[0], tz).date() == d1]
    return max(vals) if len(vals) >= 20 else None


def build(snaps, obs):
    """[(place, date, fetched, q, value, [truths], extra)] for Khan Weather."""
    rows = []
    for snap in snaps:
        if "khan" not in snap["sources"]:
            continue
        temps, wet = obs.get(snap["place"], ({}, None))
        truth = sa.truth_for(snap, temps, wet, TZ[snap["place"]])
        q = sa.quantities(snap).get("khan", {})
        for k, _ in QS:
            if k not in q or k not in truth:
                continue
            v = q[k]
            extra = {}
            if k == "tomorrow_high":
                if snap["date"] < CHANGE_DAY:
                    v -= OLD_HIGH_EXTRA
                w = warmest_tomorrow(snap)
                if w is not None:
                    extra["warm"] = w
                    extra["lift"] = max(0.0, v - w - 0.3)
            rows.append((snap["place"], snap["date"], snap["fetched"], k, v, truth[k], extra, truth_end(snap, k)))
    return rows


def mae(pairs):
    e = [abs(v - t) for v, ts in pairs for t in ts]
    return (sum(e) / len(e), len(e)) if e else (float("nan"), 0)


def bias(pairs):
    e = [v - t for v, ts in pairs for t in ts]
    return sum(e) / len(e) if e else float("nan")


def trailing(rows, w, k, cap=2.0, min_n=4):
    """Value minus k x the place's mean error over its last w evenings already verified."""
    out = []
    by = defaultdict(list)
    for r in rows:
        by[(r[0], r[3])].append(r)
    for key, rs in by.items():
        rs.sort(key=lambda r: r[2])
        for r in rs:
            past = [p for p in rs if p[7] <= r[2]][-w:]
            corr = 0.0
            if len(past) >= min_n:
                b = sum(sum(p[4] - t for t in p[5]) / len(p[5]) for p in past) / len(past)
                corr = max(-cap, min(cap, k * b))
            out.append((r, r[4] - corr))
    return out


def per_place(pairs_with_place):
    by = defaultdict(list)
    for place, v, ts in pairs_with_place:
        by[place].append((v, ts))
    return {p: mae(v)[0] for p, v in by.items()}


# Recorded daily extremes (what the app's rows aim at), where the day is the local calendar day:
# ECCC climate-daily for the Ontario stations, NOAA GHCN-Daily for the US airports (ASOS days are
# local standard time). UK and Pakistan days run 09-09 / differ, so they're left out here.
GHCN_IDS = {"KHIO": "USW00094261", "KSFB": "USW00012854", "KORL": "USW00012841"}
GHCN_DATA = ("https://www.ncei.noaa.gov/access/services/data/v1?dataset=daily-summaries&stations={}"
             "&startDate={}&endDate={}&dataTypes=TMAX,TMIN&format=json&units=metric")


def eccc_daily(cid, start, end):
    q = {"CLIMATE_IDENTIFIER": cid, "datetime": f"{start}/{end}", "f": "json", "limit": 1000}
    d = sa.fetch("https://api.weather.gc.ca/collections/climate-daily/items?" + sa.urllib.parse.urlencode(q),
                 f"fix-eccc-daily-{cid}-{start}-{end}.json") or {}
    out = {}
    for f in d.get("features", []):
        p = f["properties"]
        day = (p.get("LOCAL_DATE") or "")[:10]
        if day:
            out[day] = (p.get("MAX_TEMPERATURE"), p.get("MIN_TEMPERATURE"))
    return out


def ghcn_daily(icao, start, end):
    sid = GHCN_IDS.get(icao)
    if not sid:
        return {}
    d = sa.fetch(GHCN_DATA.format(sid, start, end), f"fix-ghcn-{sid}-{start}-{end}.json") or []
    out = {}
    for r in d if isinstance(d, list) else []:
        def v(k):
            try:
                return float(r.get(k))
            except (TypeError, ValueError):
                return None
        out[r.get("DATE", "")[:10]] = (v("TMAX"), v("TMIN"))
    return out


def recorded_section(snaps, obs, start, end):
    """Tomorrow's row high/low against each station's recorded max/min for that calendar day."""
    rec = {}
    for place in sorted({s["place"] for s in snaps}):
        stations, _ = sa.TRUTH[place]
        rec[place] = {st: (eccc_daily(st, start, end) if st in sa.ECCC else ghcn_daily(st, start, end))
                      for st in stations}
    lines = ["# Against recorded daily high and low (calendar day; Ontario and US places)", ""]
    gaps = {"high": [], "low": []}
    rows = {"high": [], "low": []}
    for snap in snaps:
        k = snap["sources"].get("khan")
        if not k:
            continue
        d1 = (date.fromisoformat(snap["date"]) + timedelta(days=1)).isoformat()
        row = next((r for r in k.get("rows", []) if r["date"] == d1), None)
        if not row:
            continue
        tz = TZ[snap["place"]]
        a, b = sa.window(tz, date.fromisoformat(d1), 0, 1, 0)
        hi = row["high"] - (OLD_HIGH_EXTRA if snap["date"] < CHANGE_DAY else 0)
        for st, days in rec.get(snap["place"], {}).items():
            mx, mn = days.get(d1, (None, None))
            series = obs.get(snap["place"], ({}, None))[0].get(st, {})
            vals = [v for t, v in series.items() if a <= t < b]
            if mx is not None:
                rows["high"].append((snap["place"], hi, mx))
                if len(vals) >= 20:
                    gaps["high"].append(mx - max(vals))
            if mn is not None:
                rows["low"].append((snap["place"], row["low"], mn))
                if len(vals) >= 20:
                    gaps["low"].append(mn - min(vals))
    # The other apps' tomorrow rows against the same records, for comparison.
    other = defaultdict(list)
    for snap in snaps:
        d1 = (date.fromisoformat(snap["date"]) + timedelta(days=1)).isoformat()
        for name, src in snap["sources"].items():
            if name == "khan":
                continue
            row = next((r for r in src.get("rows", []) if r.get("date") == d1), None)
            if not row:
                continue
            for st, days in rec.get(snap["place"], {}).items():
                mx, mn = days.get(d1, (None, None))
                if mx is not None and row.get("high") is not None:
                    other[(name, "high")].append(row["high"] - mx)
                if mn is not None and row.get("low") is not None:
                    other[(name, "low")].append(row["low"] - mn)
    for (name, kind), e in sorted(other.items()):
        lines.append(f"{name} tomorrow's {kind}: error {sum(abs(x) for x in e) / len(e):.3f}°, "
                     f"bias {sum(e) / len(e):+.2f}° ({len(e)} pairs)")
    lines.append("")
    for kind in ("high", "low"):
        rs = rows[kind]
        if not rs:
            lines.append(f"No recorded {kind}s yet.")
            continue
        g = gaps[kind]
        if g:
            lines.append(f"Recorded {kind} minus the {'warmest' if kind == 'high' else 'coldest'} hourly reading "
                         f"that day: {sum(g) / len(g):+.2f}° ({len(g)} station-days)")
        base = sum(abs(v - t) for _, v, t in rs) / len(rs)
        bias_ = sum(v - t for _, v, t in rs) / len(rs)
        lines.append(f"Tomorrow's {kind} as shown: error {base:.3f}°, bias {bias_:+.2f}° ({len(rs)} pairs)")
        lines += ["", "| Shift | Error | Bias |", "|---|---|---|"]
        for s10 in range(-8, 9, 1):
            s = s10 / 10
            e = sum(abs(v + s - t) for _, v, t in rs) / len(rs)
            lines.append(f"| {s:+.1f} | {e:.3f}° | {bias_ + s:+.2f}° |")
        by = defaultdict(list)
        for place, v, t in rs:
            by[place].append(v - t)
        lines += ["", "| Place | Error | Bias | Pairs |", "|---|---|---|---|"]
        for place, e in sorted(by.items()):
            lines.append(f"| {place} | {sum(abs(x) for x in e) / len(e):.2f}° | {sum(e) / len(e):+.2f}° | {len(e)} |")
        lines.append("")
    return "\n".join(lines)


def main():
    path = sys.argv[1]
    snaps = [json.loads(l) for l in open(path) if l.strip()]
    start = min(s["date"] for s in snaps)
    end = min(date.today(), max(date.fromisoformat(s["date"]) for s in snaps) + timedelta(days=2)).isoformat()
    obs = {}
    for place in sorted({s["place"] for s in snaps}):
        stations, airport = sa.TRUTH[place]
        temps = {st: (sa.eccc(st, start, end) if st in sa.ECCC else sa.metar(st, start, end)[0]) for st in stations}
        obs[place] = (temps, sa.metar(airport, start, end)[1])
    rows = build(snaps, obs)
    dates = sorted({r[1] for r in rows})
    mid = dates[len(dates) // 2]
    out = [f"# Khan Weather high/low fixes ({len(dates)} evenings {dates[0]}..{dates[-1]}, split at {mid})", ""]
    for q, title in QS:
        rs = [r for r in rows if r[3] == q]
        if not rs:
            continue
        base = [(r[4], r[5]) for r in rs]
        m0, n = mae(base)
        out += [f"## {title} ({n} pairs)", "",
                f"As shown (highs before {CHANGE_DAY} lowered {OLD_HIGH_EXTRA}): error {m0:.3f}°, bias {bias(base):+.2f}°"]
        before = [(r[4], r[5]) for r in rs if r[1] < CHANGE_DAY]
        after = [(r[4], r[5]) for r in rs if r[1] >= CHANGE_DAY]
        out.append(f"Before {CHANGE_DAY}: {mae(before)[0]:.3f}° bias {bias(before):+.2f}° ({len(before)} evenings); "
                   f"from it: {mae(after)[0]:.3f}° bias {bias(after):+.2f}° ({len(after)})")
        out += ["", "| Fix | Error | Bias | Second half: fix vs as shown |", "|---|---|---|---|"]
        cands = []
        for s10 in range(-10, 11):
            s = s10 / 10
            p = [(r[4] + s, r[5]) for r in rs]
            h2 = [(r[4] + s, r[5]) for r in rs if r[1] >= mid]
            cands.append((mae(p)[0], f"shift {s:+.1f}", bias(p), mae(h2)[0]))
        if q == "tomorrow_high":
            for f in (0.0, 0.25, 0.5, 0.75, 1.0):
                for a10 in range(-3, 7):
                    a = a10 / 10
                    p = [((r[6]["warm"] + f * r[6]["lift"] + a) if "warm" in r[6] else r[4], r[5]) for r in rs]
                    h2 = [pp for pp, r in zip(p, rs) if r[1] >= mid]
                    cands.append((mae(p)[0], f"lift x{f:.2f} + {a:+.1f}", bias(p), mae(h2)[0]))
        for w in (5, 7, 10, 14):
            for k in (0.3, 0.5, 0.7, 1.0):
                t = trailing(rs, w, k)
                p = [(v, r[5]) for r, v in t]
                h2 = [(v, r[5]) for r, v in t if r[1] >= mid]
                cands.append((mae(p)[0], f"trailing W{w} k{k}", bias(p), mae(h2)[0]))
        h2base = mae([(r[4], r[5]) for r in rs if r[1] >= mid])[0]
        cands.sort()
        for e, name, b, e2 in cands[:12]:
            out.append(f"| {name} | {e:.3f}° | {b:+.2f}° | {e2:.3f}° vs {h2base:.3f}° |")
        # Time split for the shift: fit on the first half, score on the second.
        first = [r for r in rs if r[1] < mid]
        second = [r for r in rs if r[1] >= mid]
        if first and second:
            best = min((mae([(r[4] + s / 10, r[5]) for r in first])[0], s / 10) for s in range(-10, 11))[1]
            out.append("")
            out.append(f"Time split: best shift on first half {best:+.1f}; second half {mae([(r[4] + best, r[5]) for r in second])[0]:.3f}° "
                       f"vs as shown {mae([(r[4], r[5]) for r in second])[0]:.3f}°")
        # By place for the top few kinds of fix.
        shown = {}
        picks = [cands[0][1]] + [c[1] for c in cands if c[1].startswith("trailing")][:1] + \
                [c[1] for c in cands if c[1].startswith("shift")][:1]
        for name in dict.fromkeys(picks):
            if name.startswith("shift"):
                s = float(name.split()[1])
                shown[name] = per_place([(r[0], r[4] + s, r[5]) for r in rs])
            elif name.startswith("trailing"):
                w, k = int(name.split()[1][1:]), float(name.split()[2][1:])
                shown[name] = per_place([(r[0], v, r[5]) for r, v in trailing(rs, w, k)])
            else:
                f, a = float(name.split()[1][1:]), float(name.split()[3])
                shown[name] = per_place([(r[0], (r[6]["warm"] + f * r[6]["lift"] + a) if "warm" in r[6] else r[4], r[5])
                                         for r in rs])
        base_pp = per_place([(r[0], r[4], r[5]) for r in rs])
        bias_pp = defaultdict(list)
        for r in rs:
            bias_pp[r[0]] += [r[4] - t for t in r[5]]
        names = list(shown)
        out += ["", "| Place | As shown (bias) | " + " | ".join(names) + " |", "|---" * (len(names) + 2) + "|"]
        for place in sorted(base_pp):
            b = sum(bias_pp[place]) / len(bias_pp[place])
            out.append(f"| {place} | {base_pp[place]:.2f}° ({b:+.2f}) | " +
                       " | ".join(f"{shown[n][place]:.2f}°" for n in names) + " |")
        out.append("")
    # Each truth station's own bias for the lows and highs, to see whether a place's error comes
    # from the app or from where its stations sit (lakeshore stations keep winter nights mild).
    out += ["## Bias by station (as shown)", "", "| Place | Station | Tonight's low | Tomorrow's high | Nights |", "|---|---|---|---|---|"]
    for place in sorted(obs):
        temps = obs[place][0]
        tz = TZ[place]
        for st, series in temps.items():
            lo_e, hi_e = [], []
            for snap in snaps:
                if snap["place"] != place or "khan" not in snap["sources"]:
                    continue
                q = sa.quantities(snap).get("khan", {})
                d = date.fromisoformat(snap["date"])
                if "tonight_low" in q:
                    a, b = sa.window(tz, d, 19, 1, 7)
                    t = sa.extreme(series, a, b, min)
                    if t is not None:
                        lo_e.append(q["tonight_low"] - t)
                if "tomorrow_high" in q:
                    a, b = sa.window(tz, d + timedelta(days=1), 7, 0, 19)
                    t = sa.extreme(series, a, b, max)
                    if t is not None:
                        hi_e.append(q["tomorrow_high"] - (OLD_HIGH_EXTRA if snap["date"] < CHANGE_DAY else 0) - t)
            f = lambda e: f"{sum(e) / len(e):+.2f}°" if e else ""
            out.append(f"| {place} | {sa.ECCC.get(st, st)} | {f(lo_e)} | {f(hi_e)} | {len(lo_e)} |")
    out.append("")
    print("\n".join(out))
    print()
    print(recorded_section(snaps, obs, start, end))


if __name__ == "__main__":
    main()
