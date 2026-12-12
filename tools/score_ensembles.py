#!/usr/bin/env python3
"""Score the ensemble log (tools/log_ensembles.py) against what airports reported.

For each saved snapshot, airport and hour: was it wet (the METAR reported DZ, RA, SN, SG, PL, GR,
GS, UP or a shower/thunderstorm with rain)? Each chance is scored with the Brier score (lower is
better), by lead time and region:

  best_match       Open-Meteo's chance, what the app starts from
  app_today        the app's hourly chance (ModelBlend.hourlyChance): half best-match, half the
                   share of blend models wet
  fixed_recipe     what the app would ship: FIXED ensembles' mean wet share, w(lead) of it mixed
                   with app_today
  blend_share      share of the region's blend models with >= 0.2 mm
  ens:<model>      share of that ensemble's members wet
  ens_pool         all ensembles' members pooled (each ensemble counted once, equally)
  mix_<w>          w x ens_pool + (1 - w) x best_match, w fitted on the other regions

Daily (any wet hour in the UTC day, days 1-4) is scored the same way with each chance's peak hour,
and a reliability table shows how often it rained when each chance said 0-9 %, 10-19 % and so on.

Run by .github/workflows/score-ensembles.yml.

  python3 score_ensembles.py LOG_DIR
"""
import csv, gzip, io, json, os, sys
from collections import defaultdict
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import score_regions as sr  # noqa: E402

WET = ("DZ", "RA", "SN", "SG", "PL", "GR", "GS", "UP", "IC")
FIXED = ["icon_seamless", "ukmo_global_ensemble_20km", "ecmwf_ifs025", "gem_global"]


def fixed_weight(lead):
    return 0.7 if lead < 48 else 0.8 if lead < 72 else 0.9


BUCKETS = [(0, 12), (12, 24), (24, 48), (48, 72), (72, 120)]
WEIGHTS = [i / 10 for i in range(11)]


def wet_hours(icao, start, end):
    """{unix hour: wet?} from METAR present weather (any report in the hour)."""
    q = {"station": icao, "data": "wxcodes", "year1": start.year, "month1": start.month, "day1": start.day,
         "year2": end.year, "month2": end.month, "day2": end.day, "tz": "Etc/UTC", "format": "onlycomma",
         "missing": "empty", "report_type": [3, 4]}
    url = "https://mesonet.agron.iastate.edu/cgi-bin/request/asos.py?" + sr.urllib.parse.urlencode(q, doseq=True)
    body = sr.fetch(url, f"iem-wx-{icao}-{start:%Y%m%d}-{end:%Y%m%d}.csv", kind="text")
    out = {}
    for row in csv.DictReader(io.StringIO(body or "")):
        try:
            ts = datetime.strptime(row["valid"], "%Y-%m-%d %H:%M").replace(tzinfo=timezone.utc)
        except (ValueError, KeyError):
            continue
        h = int(ts.replace(minute=0).timestamp())
        wx = row.get("wxcodes") or ""
        wet = any(c in wx for c in WET) and "VC" not in wx.split()[0] if wx else False
        out[h] = out.get(h, False) or wet
    return out


def main():
    log = sys.argv[1]
    snaps = []
    for name in sorted(os.listdir(log)):
        if name.endswith(".json.gz"):
            with gzip.open(os.path.join(log, name), "rt") as f:
                snaps.append(json.load(f))
    places = json.load(open(os.path.join(log, "stations.json")))
    if not snaps:
        print("no snapshots")
        return
    first = datetime.fromtimestamp(min(s["fetched"] for s in snaps), timezone.utc) - timedelta(days=1)
    last = datetime.fromtimestamp(max(s["fetched"] for s in snaps), timezone.utc) + timedelta(days=6)
    last = min(last, datetime.now(timezone.utc))
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(6) as ex:
        truth = dict(zip(places, ex.map(lambda k: wet_hours(k, first.date(), last.date()), places)))
    print(f"reports at {sum(1 for v in truth.values() if v)} of {len(places)} airports", flush=True)
    rows = []     # (region, icao, lead, wet, {name: p})
    rows_full = []
    rows_day0 = {}
    for si, s in enumerate(snaps):
        for icao, rec in s["stations"].items():
            if icao not in places:
                continue
            rid = sr.region_of(*places[icao])
            t0 = rec["t0"]
            rows_day0[(si, icao)] = t0 - t0 % 86400
            for i in range(len(rec.get("bm_pop", []))):
                h = t0 + 3600 * i
                if h not in truth[icao] or rec["bm_pop"][i] is None:
                    continue
                p = {"best_match": rec["bm_pop"][i] / 100}
                bl = [v[i] for v in rec.get("blend", {}).values() if i < len(v) and v[i] is not None]
                if len(bl) >= 3:
                    p["blend_share"] = sum(x >= 0.2 for x in bl) / len(bl)
                    p["app_today"] = 0.5 * p["best_match"] + 0.5 * p["blend_share"]   # ModelBlend.hourlyChance
                fx = [rec.get("ens", {}).get(m, {}).get("wet", []) for m in FIXED]
                fx = [v[i] / 100 for v in fx if i < len(v) and v[i] is not None]
                if len(fx) * 2 >= len(FIXED):
                    w = fixed_weight(i)
                    p["fixed_recipe"] = w * sum(fx) / len(fx) + (1 - w) * p.get("app_today", p["best_match"])
                ens = []
                for m, e in rec.get("ens", {}).items():
                    if i < len(e["wet"]) and e["wet"][i] is not None:
                        p["ens:" + m] = e["wet"][i] / 100
                        ens.append(e["wet"][i] / 100)
                if len(ens) >= 2:
                    p["ens_pool"] = sum(ens) / len(ens)
                rows.append((rid, icao, i, truth[icao][h], p))
                rows_full.append((rid, icao, i, truth[icao][h], p, si, h))
    print(f"{len(snaps)} snapshots, {len(rows)} scored hours, base rate wet "
          f"{sum(r[3] for r in rows) / max(1, len(rows)):.3f}\n")

    def brier(sel, name):
        xs = [(r[4][name] - r[3]) ** 2 for r in sel if name in r[4]]
        return (sum(xs) / len(xs), len(xs)) if xs else (None, 0)

    names = sorted({k for r in rows for k in r[4]})
    regions = sorted({r[0] for r in rows})
    report = {}
    for a, b in BUCKETS:
        sel = [r for r in rows if a <= r[2] < b]
        print(f"=== hours {a}-{b - 1} (Brier)")
        for name in names:
            v, n = brier(sel, name)
            if v is not None:
                print(f"  {name:36s} {v:.4f}  n={n}")
                report.setdefault(f"{a}-{b}", {})[name] = v
        # mix fitted on the other regions, scored on each region
        tot = defaultdict(float)
        cnt = 0
        for rid in regions:
            train = [r for r in sel if r[0] != rid and "ens_pool" in r[4]]
            test = [r for r in sel if r[0] == rid and "ens_pool" in r[4]]
            if not train or not test:
                continue
            def b_of(rs, w):
                return sum((w * r[4]["ens_pool"] + (1 - w) * r[4]["best_match"] - r[3]) ** 2 for r in rs)
            w = min(WEIGHTS, key=lambda w: b_of(train, w))
            tot["mix_heldout"] += b_of(test, w)
            tot["best_match"] += sum((r[4]["best_match"] - r[3]) ** 2 for r in test)
            tot["app_today"] += sum((r[4].get("app_today", r[4]["best_match"]) - r[3]) ** 2 for r in test)
            cnt += len(test)
            print(f"    {rid:10s} mix weight on ensembles {w}  "
                  f"held-out {b_of(test, w) / len(test):.4f} vs best_match "
                  f"{sum((r[4]['best_match'] - r[3]) ** 2 for r in test) / len(test):.4f}")
        if cnt:
            print("  held out by region: " + "  ".join(f"{k} {v / cnt:.4f}" for k, v in tot.items()))
            report.setdefault(f"{a}-{b}", {})["heldout"] = {k: v / cnt for k, v in tot.items()}
        print()
    # Daily: was any hour of the UTC day wet? Each chance's peak hour over the day (the app's
    # daily chance leans on its hourly peak). Only days with reports in 18+ hours count.
    days = defaultdict(lambda: [None, {}])   # (snap, icao, day) -> [wet, {name: peak}]
    hours_seen = defaultdict(int)
    for (rid, icao, i, wet, p, snap, h) in rows_full:
        d0 = rows_day0[(snap, icao)]
        day = (h - d0) // 86400
        if day < 1 or day > 4:
            continue
        k = (rid, snap, icao, day)
        e = days[k]
        e[0] = bool(e[0]) or wet
        hours_seen[k] += 1
        for name, v in p.items():
            e[1][name] = max(e[1].get(name, 0.0), v)
    print("=== daily (any wet hour in the UTC day; Brier on each chance's peak hour)")
    for day in range(1, 5):
        sel = [(k, e) for k, e in days.items() if k[3] == day and hours_seen[k] >= 18]
        if not sel:
            continue
        line = f"  day {day} n={len(sel)} wet {sum(e[0] for _, e in sel) / len(sel):.2f}:"
        for name in ["best_match", "app_today", "fixed_recipe", "blend_share", "ens_pool"]:
            xs = [(e[1][name] - e[0]) ** 2 for _, e in sel if name in e[1]]
            if xs:
                line += f" {name} {sum(xs) / len(xs):.4f}"
                report.setdefault(f"day{day}", {})[name] = sum(xs) / len(xs)
        print(line)
    print()
    # Reliability: when a chance said p, how often was it wet? (hours 0-48)
    print("=== reliability, hours 0-47 (said -> happened, n)")
    for name in ["best_match", "app_today", "fixed_recipe", "ens_pool"]:
        bins = defaultdict(lambda: [0, 0])
        for r in rows:
            if r[2] < 48 and name in r[4]:
                b = min(9, int(r[4][name] * 10))
                bins[b][0] += 1
                bins[b][1] += r[3]
        print(f"  {name:12s} " + "  ".join(f"{10*b}-{10*b+9}%: {100*w/n:.0f}% ({n})" for b, (n, w) in sorted(bins.items())))
    print()
    print("=== fixed recipe by region (Brier: best_match / app_today / fixed_recipe)")
    for a, b in BUCKETS:
        parts = []
        for rid in regions:
            sel = [r for r in rows if a <= r[2] < b and r[0] == rid and "fixed_recipe" in r[4] and "app_today" in r[4]]
            if sel:
                parts.append(rid + " " + "/".join(f"{sum((r[4][n] - r[3]) ** 2 for r in sel) / len(sel):.4f}"
                                                  for n in ("best_match", "app_today", "fixed_recipe")))
        print(f"  hours {a}-{b - 1}: " + " | ".join(parts))
    print()
    # The recipe the app would ship: the k ensembles that scored best on the OTHER regions, their
    # wet shares averaged, mixed w : 1 - w with today's app chance (w fitted on the other
    # regions), scored on each region in turn. Daily as the app makes it: half the best-match
    # daily chance (its peak hour) and half the peak of the hourly chance.
    ens_names = sorted({n[4:] for n in names if n.startswith("ens:")})

    def base(p):
        return p.get("app_today", p["best_match"])

    def pool_of(p, chosen):
        xs = [p["ens:" + m] for m in chosen if "ens:" + m in p]
        return sum(xs) / len(xs) if len(xs) * 2 >= len(chosen) else None

    for k in (3, 4, len(ens_names)):
        print(f"=== recipe: top {k} ensembles (picked on the other regions) mixed with today's chance")
        daily = defaultdict(lambda: [False, 0.0, 0.0, 0.0, 0])   # key -> [wet, max bm, max today, max new, hours]
        for a, b in BUCKETS:
            sel = [r for r in rows_full if a <= r[2] < b]
            line_tot = defaultdict(float)
            n_tot = 0
            out = []
            for rid in regions:
                train = [r for r in sel if r[0] != rid]
                test = [r for r in sel if r[0] == rid]
                if not train or not test:
                    continue
                score = {m: brier(train, "ens:" + m)[0] for m in ens_names}
                chosen = sorted((m for m in ens_names if score[m] is not None), key=score.get)[:k]
                tr = [(base(r[4]), pool_of(r[4], chosen), r[3]) for r in train]
                tr = [t for t in tr if t[1] is not None]
                w = min(WEIGHTS, key=lambda w: sum((w * e + (1 - w) * b0 - y) ** 2 for b0, e, y in tr))
                bt = bb = bn = 0.0
                for r in test:
                    e = pool_of(r[4], chosen)
                    new = base(r[4]) if e is None else w * e + (1 - w) * base(r[4])
                    bt += (base(r[4]) - r[3]) ** 2
                    bb += (r[4]["best_match"] - r[3]) ** 2
                    bn += (new - r[3]) ** 2
                    h = r[6]
                    day = (h - rows_day0[(r[5], r[1])]) // 86400
                    if 1 <= day <= 4:
                        d = daily[(rid, r[5], r[1], day)]
                        d[0] = d[0] or r[3]
                        d[1] = max(d[1], r[4]["best_match"])
                        d[2] = max(d[2], base(r[4]))
                        d[3] = max(d[3], new)
                        d[4] += 1
                n = len(test)
                out.append(f"{rid} {bb / n:.4f}/{bt / n:.4f}/{bn / n:.4f} w{w}")
                line_tot["best_match"] += bb
                line_tot["today"] += bt
                line_tot["recipe"] += bn
                n_tot += n
                report.setdefault(f"recipe{k}-{a}-{b}", {})[rid] = {"best_match": bb / n, "today": bt / n,
                                                                  "recipe": bn / n, "w": w, "chosen": chosen}
            print(f"  hours {a}-{b - 1}: " + "  ".join(f"{x} {v / n_tot:.4f}" for x, v in line_tot.items()))
            print("    best_match/today/recipe by region: " + " | ".join(out))
        for day in range(1, 5):
            sel = [d for key, d in daily.items() if key[3] == day and d[4] >= 18]
            if not sel:
                continue
            def bs(i):
                return sum((0.5 * d[1] + 0.5 * d[i] - d[0]) ** 2 for d in sel) / len(sel)
            print(f"  daily day {day} n={len(sel)}: best_match {sum((d[1] - d[0]) ** 2 for d in sel) / len(sel):.4f}"
                  f"  today {bs(2):.4f}  recipe {bs(3):.4f}")
            for rid in regions:
                rs = [d for key, d in daily.items() if key[3] == day and d[4] >= 18 and key[0] == rid]
                if rs and day == 1:
                    print(f"    {rid}: today {sum((0.5*d[1]+0.5*d[2]-d[0])**2 for d in rs)/len(rs):.4f}"
                          f" recipe {sum((0.5*d[1]+0.5*d[3]-d[0])**2 for d in rs)/len(rs):.4f} n={len(rs)}")
        print()
    with open("ensemble-report.json", "w") as f:
        json.dump(report, f, indent=1)


if __name__ == "__main__":
    main()
