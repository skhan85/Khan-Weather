#!/usr/bin/env python3
"""Score the evening forecasts in the app log (tools/log_apps.py) against weather stations, the
same way for every app, so Khan Weather can be compared with Google, AccuWeather and the rest.

For each place and evening D, each app is scored on what it showed at that moment:

- Tonight's low       today's row low     vs the coldest hourly reading 7 pm D to 7 am D+1
- Tomorrow's high     tomorrow's row high vs the warmest hourly reading 7 am to 7 pm D+1
- Tomorrow night's low                    vs the coldest hourly reading 7 pm D+1 to 7 am D+2
    (Google's and AccuWeather's tomorrow low is that night; for Khan Weather it's the low the app
    will show tomorrow evening, from the same forecast, since its rows' lows are calendar days)
- Tomorrow's rain     tomorrow's chance   vs whether the nearest airport reported rain, snow or
    drizzle at any time on day D+1 (Brier score: lower is better; 0.25 is a coin flip)

Truth: Environment Canada hourly readings at the stations near the Ontario places (Milton's five
from tools/score_forward.py), airport METARs (Iowa Environmental Mesonet) elsewhere. Every station
of a place counts as its own pair. Hourly readings miss the peak between hours a little, the same
for every app. The table with "vs Khan" compares each app with Khan Weather on the same days only.

  python3 score_apps.py app-forecast-log.jsonl [--hand accuweather-twn-log.csv] [--self-test]

--hand adds Saad's hand log of AccuWeather and The Weather Network (Milton, from Dec 5 2026):
evening-before rows count as tomorrow's high and tomorrow night's low; same-morning rows are left out.
"""
import csv
import io
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import date, datetime, time as dtime, timedelta, timezone
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from log_apps import PLACES  # noqa: E402

CACHE = os.environ.get("APP_SCORE_CACHE", "verify-cache")
ECCC = {"6158731": "Pearson", "6153193": "Hamilton A", "6153301": "Hamilton RBG", "6143092": "Guelph",
        "6151061": "Burlington Piers", "6158359": "Toronto City Centre"}
# Temperature stations per place (ECCC climate ids or ICAO), and the airport whose METARs say
# whether it rained or snowed. Lakeshore stations (Burlington Piers, Toronto City Centre on the
# island) count only for Oakville, which is on the lake: on winter nights they ran 1-2.7° milder
# than inland Milton and Mississauga (tools/score_app_fixes.py, Dec 2026), so they made every
# app's lows look cold there.
TRUTH = {
    "milton": (["6158731", "6153193", "6153301", "6143092"], "CYYZ"),
    "oakville": (["6151061", "6158731", "6153301", "6158359"], "CYYZ"),
    "mississauga": (["6158731"], "CYYZ"),
    "hillsboro": (["KHIO"], "KHIO"),
    "north-plains": (["KHIO"], "KHIO"),
    "altamonte-springs": (["KSFB", "KORL"], "KSFB"),
    "london": (["EGLC", "EGLL"], "EGLL"),
    "lahore": (["OPLA"], "OPLA"),
}
NAMES = {"khan": "Khan Weather", "google": "Google", "accuweather": "AccuWeather", "apple": "Apple",
         "twc": "The Weather Channel", "twn": "The Weather Network",
         "accuweather_hand": "AccuWeather (hand log)", "twn_hand": "The Weather Network (hand log)"}
WET = re.compile(r"(?:^|\s)[-+]?(?:SH|TS|FZ|BL|DR)*(?:RA|SN|DZ|PL|GR|GS|SG|IC|UP)")


def fetch(url, name, kind="json"):
    os.makedirs(CACHE, exist_ok=True)
    path = os.path.join(CACHE, name)
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f) if kind == "json" else f.read()
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-verify"})
            with urllib.request.urlopen(req, timeout=120) as r:
                body = r.read().decode()
            with open(path, "w") as f:
                f.write(body)
            return json.loads(body) if kind == "json" else body
        except Exception as e:
            print("  retry", attempt, name, e, file=sys.stderr)
            time.sleep(8 * (attempt + 1))
    return None


def eccc(cid, start, end):
    """{unix hour: °C} from ECCC hourly climate data."""
    out, offset = {}, 0
    while True:
        q = {"CLIMATE_IDENTIFIER": cid, "datetime": f"{start}T00:00:00/{end}T23:00:00", "f": "json",
             "limit": 10000, "offset": offset}
        d = fetch("https://api.weather.gc.ca/collections/climate-hourly/items?" + urllib.parse.urlencode(q),
                  f"apps-eccc-{cid}-{start}-{end}-{offset}.json") or {}
        feats = d.get("features", [])
        for f in feats:
            p = f["properties"]
            if p.get("TEMP") is None or not p.get("UTC_DATE"):
                continue
            t = datetime.fromisoformat(p["UTC_DATE"].replace("Z", "")[:19]).replace(tzinfo=timezone.utc)
            out[int(t.timestamp()) // 3600 * 3600] = float(p["TEMP"])
        if len(feats) < 10000:
            return out
        offset += 10000


def metar(icao, start, end):
    """({unix hour: °C}, [unix time of each report with rain, snow or drizzle])."""
    s, e = date.fromisoformat(start), date.fromisoformat(end) + timedelta(days=1)
    q = {"station": icao, "data": ["tmpc", "wxcodes"], "year1": s.year, "month1": s.month, "day1": s.day,
         "year2": e.year, "month2": e.month, "day2": e.day, "tz": "Etc/UTC", "format": "onlycomma",
         "missing": "empty", "report_type": [3, 4]}
    body = fetch("https://mesonet.agron.iastate.edu/cgi-bin/request/asos.py?" + urllib.parse.urlencode(q, doseq=True),
                 f"apps-iem-{icao}-{start}-{end}.csv", kind="text") or ""
    best, wet = {}, []
    for row in csv.DictReader(io.StringIO(body)):
        try:
            ts = datetime.strptime(row["valid"], "%Y-%m-%d %H:%M").replace(tzinfo=timezone.utc)
        except (KeyError, ValueError):
            continue
        wx = row.get("wxcodes") or ""
        if WET.search(wx):   # "VCSH" (showers nearby) doesn't match
            wet.append(ts.timestamp())
        t = row.get("tmpc")
        if not t:
            continue
        try:
            v = float(t)
        except ValueError:
            continue
        hour = (ts + timedelta(minutes=30)).replace(minute=0)
        off = abs((ts - hour).total_seconds())
        if off <= 1200 and -70 < v < 60:
            k = int(hour.timestamp())
            if k not in best or off < best[k][0]:
                best[k] = (off, v)
    return {k: v for k, (_, v) in best.items()}, wet


def window(tz, day, h0, days, h1):
    """Unix bounds from h0:00 on `day` to h1:00 `days` later, local time."""
    a = datetime.combine(day, dtime(h0), tzinfo=tz)
    b = datetime.combine(day + timedelta(days=days), dtime(h1), tzinfo=tz)
    return int(a.timestamp()), int(b.timestamp())


def extreme(series, lo, hi, fn):
    vals = [v for t, v in series.items() if lo <= t <= hi]
    return fn(vals) if len(vals) >= 10 else None


def quantities(snap):
    """{source: {quantity: value}} from one logged evening."""
    out = {}
    for name, s in snap["sources"].items():
        rows = {r["date"]: r for r in s.get("rows", [])}
        d0 = date.fromisoformat(snap["date"])
        today, tomorrow = rows.get(d0.isoformat()), rows.get((d0 + timedelta(days=1)).isoformat())
        q = {}
        if today and today.get("low") is not None:
            q["tonight_low"] = today["low"]
        if tomorrow:
            if tomorrow.get("high") is not None:
                q["tomorrow_high"] = tomorrow["high"]
            if tomorrow.get("pop") is not None:
                q["tomorrow_pop"] = tomorrow["pop"]
            if name != "khan" and tomorrow.get("low") is not None:
                q["tomorrow_night_low"] = tomorrow["low"]
        if name == "khan" and s.get("next_night_low") is not None:
            q["tomorrow_night_low"] = s["next_night_low"]
        out[name] = q
    return out


def hand_snaps(path):
    """Evening-before rows of the hand log as log entries for Milton."""
    snaps = []
    for row in csv.DictReader(open(path)):
        sent = datetime.strptime(row["sent_utc"], "%Y-%m-%dT%H:%MZ").replace(tzinfo=timezone.utc)
        local = sent.astimezone(ZoneInfo("America/Toronto"))
        target = date.fromisoformat(row["for_date"])
        if target != local.date() + timedelta(days=1):
            continue   # same-morning rows have a shorter lead than the evening snapshots
        snap = {"place": "milton", "date": local.date().isoformat(), "fetched": int(sent.timestamp()), "sources": {}}
        for src, h, l in (("accuweather_hand", "accuweather_high", "accuweather_low"), ("twn_hand", "twn_high", "twn_low")):
            if row.get(h) and row.get(l):
                snap["sources"][src] = {"rows": [{"date": row["for_date"], "high": float(row[h]), "low": float(row[l])}]}
        snaps.append(snap)
    return snaps


QUANT = [("tonight_low", "Tonight's low"), ("tomorrow_high", "Tomorrow's high"),
         ("tomorrow_night_low", "Tomorrow night's low")]


def truth_for(snap, temps, wet, tz, now=None):
    d = date.fromisoformat(snap["date"])
    wins = {"tonight_low": (window(tz, d, 19, 1, 7), min),
            "tomorrow_high": (window(tz, d + timedelta(days=1), 7, 0, 19), max),
            "tomorrow_night_low": (window(tz, d + timedelta(days=1), 19, 1, 7), min)}
    now = time.time() if now is None else now
    out = {}
    for q, ((lo, hi), fn) in wins.items():
        if hi > now - 2 * 3600:
            continue
        vals = [v for v in (extreme(s, lo, hi, fn) for s in temps.values()) if v is not None]
        if vals:
            out[q] = vals   # one per station
    lo, hi = window(tz, d + timedelta(days=1), 0, 1, 0)
    if wet is not None and hi < now - 3 * 3600:
        out["tomorrow_pop"] = 1.0 if any(lo <= t < hi for t in wet) else 0.0
    return out


def report(snaps, obs):
    acc = defaultdict(lambda: defaultdict(list))     # quantity -> source -> [errors]
    pair = defaultdict(lambda: defaultdict(list))    # quantity -> source -> [(err, khan err)]
    places = defaultdict(lambda: defaultdict(list))  # place -> source -> [abs temp errors]
    days = set()
    for snap in snaps:
        temps, wet = obs.get(snap["place"], ({}, None))
        tz = ZoneInfo(next(p["tz"] for p in PLACES if p["id"] == snap["place"]))
        truth = truth_for(snap, temps, wet, tz)
        if not truth:
            continue
        days.add((snap["place"], snap["date"]))
        qs = quantities(snap)
        for name, q in qs.items():
            for k, v in q.items():
                if k not in truth:
                    continue
                if k == "tomorrow_pop":
                    e = [(v / 100 - truth[k]) ** 2]
                else:
                    e = [v - t for t in truth[k]]
                    places[snap["place"]][name] += [abs(x) for x in e]
                acc[k][name] += e
                kq = qs.get("khan", {}).get(k)
                if name != "khan" and kq is not None:
                    ke = [(kq / 100 - truth[k]) ** 2] if k == "tomorrow_pop" else [kq - t for t in truth[k]]
                    pair[k][name] += list(zip(e, ke))
    lines = [f"# Apps scored against stations ({len(days)} place-evenings)", ""]
    for k, title in QUANT + [("tomorrow_pop", "Tomorrow's rain or snow (Brier score)")]:
        if k not in acc:
            continue
        lines += [f"## {title}", "", "| App | Pairs | Error | Bias | vs Khan on the same days |", "|---|---|---|---|---|"]
        rows = []
        for name, e in acc[k].items():
            if k == "tomorrow_pop":
                err, bias = sum(e) / len(e), None
            else:
                err, bias = sum(abs(x) for x in e) / len(e), sum(e) / len(e)
            vs = ""
            p = pair[k].get(name)
            if p:
                if k == "tomorrow_pop":
                    a, b = sum(x for x, _ in p) / len(p), sum(y for _, y in p) / len(p)
                    vs = f"{a:.3f} vs {b:.3f} ({len(p)})"
                else:
                    a, b = sum(abs(x) for x, _ in p) / len(p), sum(abs(y) for _, y in p) / len(p)
                    vs = f"{a:.2f}° vs {b:.2f}° ({len(p)})"
            rows.append((err, name, len(e), bias, vs))
        for err, name, n, bias, vs in sorted(rows):
            unit = "" if k == "tomorrow_pop" else "°"
            e = f"{err:.3f}" if k == "tomorrow_pop" else f"{err:.2f}{unit}"
            b = "" if bias is None else f"{bias:+.2f}{unit}"
            lines.append(f"| {NAMES.get(name, name)} | {n} | {e} | {b} | {vs} |")
        lines.append("")
    if places:
        lines += ["## Temperature error by place (all three temperatures)", "",
                  "| Place | " + " | ".join(NAMES.get(n, n) for n in sorted({n for p in places.values() for n in p})) + " |"]
        names = sorted({n for p in places.values() for n in p})
        lines.append("|---" * (len(names) + 1) + "|")
        for place, by in places.items():
            cells = [f"{sum(by[n]) / len(by[n]):.2f}° ({len(by[n])})" if by.get(n) else "" for n in names]
            lines.append(f"| {place} | " + " | ".join(cells) + " |")
    return "\n".join(lines)


def self_test(path):
    snaps = [json.loads(l) for l in open(path) if l.strip()]
    assert snaps, "empty log"
    q = quantities(snaps[0])
    assert "khan" in q and "tonight_low" in q["khan"] and "tomorrow_high" in q["khan"], q
    tz = ZoneInfo("America/Toronto")
    d = date.fromisoformat(snaps[0]["date"])
    lo, hi = window(tz, d, 19, 1, 7)
    fake = {t: 1.0 + (t - lo) / 3600 for t in range(lo, hi + 1, 3600)}
    t = truth_for(snaps[0], {"x": fake}, [], tz, now=hi + 3 * 86400)
    assert t["tonight_low"] == [1.0], t
    assert WET.search("-RA BR") and WET.search("SHSN") and not WET.search("BR HZ")
    print("self-test ok:", json.dumps(q))


def main():
    path = sys.argv[1]
    if "--self-test" in sys.argv:
        return self_test(path)
    snaps = [json.loads(l) for l in open(path) if l.strip()] if os.path.exists(path) else []
    if "--hand" in sys.argv:
        snaps += hand_snaps(sys.argv[sys.argv.index("--hand") + 1])
    if not snaps:
        print("no forecasts logged yet")
        return
    start = min(s["date"] for s in snaps)
    end = min(date.today(), max(date.fromisoformat(s["date"]) for s in snaps) + timedelta(days=2)).isoformat()
    obs = {}
    for place in sorted({s["place"] for s in snaps}):
        stations, airport = TRUTH[place]
        temps = {}
        for st in stations:
            temps[st] = eccc(st, start, end) if st in ECCC else metar(st, start, end)[0]
            print(f"{place}: {ECCC.get(st, st)} {len(temps[st])} hours", file=sys.stderr)
        obs[place] = (temps, metar(airport, start, end)[1])
    print(report(snaps, obs))


if __name__ == "__main__":
    main()
