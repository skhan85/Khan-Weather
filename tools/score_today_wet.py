#!/usr/bin/env python3
"""Can airports and stations nearby say that it rained or snowed here earlier today?

25 Dec 2026 in Milton: flurries in the morning, no model had any snow, and by 6 pm today's row
in the daily list was a dry cloud. The app can read the last 24 h of METARs (and ECCC stations
in Canada) around the spot. This scores, at clusters of airports around the world (each airport
in turn is "here", the others in its cluster are its neighbours, 8-50 km away), how often a rule
on the neighbours' reports for a local calendar day is right that "here" was wet that day.

- Observations: hourly METARs (IEM archive, tools/score_drizzle.py). Wet hour = RA, DZ, SN, SG,
  PL or UP in present weather; snow hour = SN/SG/PL without RA/DZ.
- Day = the target's local calendar day (UTC + longitude / 15).

Prints, per rule: how often it fires, precision (target really had a wet hour that day; for the
snow rules, a snow hour), and precision for the days the target's own METAR shows the most of
the day dry (>= 20 dry hours), a stand-in for days the models call dry.

  python3 score_today_wet.py
"""
import os, sys
from collections import defaultdict
from datetime import datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import score_drizzle as sd  # noqa: E402

CLUSTERS = dict(sd.CLUSTERS)
CLUSTERS.update({
    "Chicago-S": ["KMDW", "KGYY", "KLOT"],
    "Detroit": ["KDTW", "KDET", "KYIP", "KPTK"],
    "Minneapolis": ["KMSP", "KFCM", "KSTP", "KANE"],
    "Denver": ["KDEN", "KAPA", "KBJC"],
    "Portland": ["KPDX", "KHIO", "KTTD", "KVUO"],
    "Orlando": ["KMCO", "KORL", "KSFB", "KISM"],
    "Lahore": ["OPLA", "OPLH"],
    "Stockholm": ["ESSA", "ESSB"],
    "Berlin": ["EDDB", "EDDT"],
    "Munich": ["EDDM", "ETSF"],
})


def snow_codes(wx):
    return any(c in wx for c in ("SN", "SG", "PL")) and not any(c in wx for c in ("RA", "DZ"))


def load(icao):
    """{local day: {"wet": set(hours), "snow": set(hours), "n": hours reported}}, lat, lon."""
    q_hours, lat, lon = sd.metars(icao)
    return q_hours, lat, lon


def main():
    sd.WET_CODES = sd.WET_CODES  # same wet definition as the drizzle score
    days = {}
    pos = {}
    for name, members in CLUSTERS.items():
        for icao in members:
            if icao in days:
                continue
            hours, lat, lon = sd.metars(icao)
            if not hours or lat is None:
                print("  no data", icao, flush=True)
                continue
            pos[icao] = (lat, lon)
            per = defaultdict(lambda: {"wet": set(), "snow": set(), "n": 0})
            off = timedelta(hours=round(lon / 15))
            for k, v in hours.items():
                t = datetime.strptime(k, "%Y-%m-%dT%H:00") + off
                d = per[t.date().isoformat()]
                d["n"] += 1
                if v["wet"]:
                    d["wet"].add(t.hour)
                    if v.get("snow"):
                        d["snow"].add(t.hour)
            days[icao] = per
            print("  loaded", icao, len(per), "days", flush=True)

    # Rules: (label, kind, max km, min neighbours, min wet hours per neighbour, same hour)
    rules = []
    for kind in ("wet", "snow"):
        for dmax in (10, 20, 30, 40, 50):
            for k in (1, 2, 3):
                for h in (1, 2, 3):
                    rules.append((f"{kind} <={dmax}km x{k} nbrs >={h}h", kind, dmax, k, h, False))
                rules.append((f"{kind} <={dmax}km x{k} nbrs same hour", kind, dmax, k, 1, True))
    tally = {r[0]: [0, 0, 0, 0] for r in rules}   # fired, hit, fired on mostly-dry days, hit on those
    base = defaultdict(lambda: [0, 0])
    for name, members in CLUSTERS.items():
        for t in members:
            if t not in days:
                continue
            nbrs = [(n, sd.km(pos[t], pos[n])) for n in members if n != t and n in days]
            for day, mine in days[t].items():
                if mine["n"] < 18:
                    continue
                for kind in ("wet", "snow"):
                    base[kind][0] += 1
                    base[kind][1] += bool(mine[kind])
                mostly_dry = mine["n"] - len(mine["wet"]) >= 20
                for label, kind, dmax, k, h, same in rules:
                    near = [days[n].get(day) for n, d in nbrs if d <= dmax]
                    near = [x for x in near if x and x["n"] >= 18]
                    if same:
                        counts = defaultdict(int)
                        for x in near:
                            for hr in x[kind]:
                                counts[hr] += 1
                        fired = any(c >= k for c in counts.values())
                    else:
                        fired = sum(1 for x in near if len(x[kind]) >= h) >= k
                    if not fired:
                        continue
                    hit = bool(mine[kind])
                    row = tally[label]
                    row[0] += 1
                    row[1] += hit
                    if mostly_dry:
                        row[2] += 1
                        row[3] += hit
    for kind in ("wet", "snow"):
        n, w = base[kind]
        print(f"base rate {kind} day: {w}/{n} = {w / max(n, 1):.1%}")
    print(f"{'rule':38} {'fires':>7} {'precision':>9} {'dry-ish fires':>13} {'precision':>9}")
    for label, *_ in rules:
        f, h, fd, hd = tally[label]
        if f < 20:
            continue
        print(f"{label:38} {f:7d} {h / f:9.1%} {fd:13d} {(hd / fd if fd else 0):9.1%}")


if __name__ == "__main__":
    main()
