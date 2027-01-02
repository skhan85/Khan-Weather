#!/usr/bin/env python3
"""Is a faint, brand-new radar echo in snow air really flurries?

1 Jan 2027, 7:43 pm in Milton: the card said "Flurries" from the lightest ECCC echo (0.1-0.24 cm/h,
first seen at 7:18), at 1° and 93-99% humidity, with Pearson and Hamilton reporting light snow 25-30 km
away and 5 of 10 models putting snow within the hour. It was dry. On 25 Dec the same kind of echo
brought real flurries, so the echo alone can't be dropped.

This scores such echoes over past winters at US airports, where a radar archive exists:

- Radar: the Iowa Environmental Mesonet NEXRAD base-reflectivity mosaic (n0q, 0.005°, every 5 min).
  The spot's value is the median of the airport and four points 2 km away (as RadarProvider does).
  Coverage = share of pixels within 10 km at or above the echo floor.
- Truth: the airport's METARs from 5 min before to 15 min after the radar frame (the routine report at
  :51-:56). Wet = SN, SG, PL, UP, RA or DZ. "Loose" also counts any report within 30 min either way.
- Models: Open-Meteo's historical forecast archive (first hours of each run), share of models with at
  least 0.2 mm in the hour (Forecast.modelWetShareNow), and the same at 0.1 mm.
- Candidates: frame :50 each hour, wet-bulb at or below 1.3° (the app types it snow), humidity >= 55%
  (below that the app drops the echo as virga), a faint echo now (10-20 dBZ by default, about
  0.1-0.25 cm/h in ECCC's snow rate) and none 30 min earlier (the :20 frame).

Prints precision (share of faint new echoes that really were wet) split by the models' wet share,
humidity and coverage, and what three ways of showing it would get right: state "Flurries" as fact
(today), say "Flurries possible", or drop it. Named cases at Milton (no METAR there; the truth is
what Saad saw) are printed from the same archive, though the nearest NEXRAD (Buffalo) is ~110 km away.

  FE_STAGE=obs python3 score_faint_echo.py      # METARs + models + radar frames (cached, resumable)
  python3 score_faint_echo.py                   # score
"""
import csv, io, json, math, os, statistics, sys, time, urllib.error, urllib.parse, urllib.request
from collections import defaultdict
import random
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor, as_completed
from datetime import date, datetime, timedelta

CACHE = "verify-cache"
RADAR_DIR = os.path.join(CACHE, "fe-radar")
SPANS = [(date(2024, 12, 1), date(2025, 2, 28)),
         (date(2025, 12, 1), date(2026, 2, 28)),
         (date(2026, 11, 15), date(2027, 1, 2))]
if os.environ.get("FE_SPANS"):
    SPANS = [tuple(date.fromisoformat(x) for x in s.split(":")) for s in os.environ["FE_SPANS"].split(",")]
AIRPORTS = ["KBUF", "KROC", "KSYR", "KERI", "KCLE", "KDTW", "KGRR", "KORD", "KMKE", "KMSP", "KGRB",
            "KDSM", "KPIT", "KALB", "KBTV", "KBOS", "KBDL", "KPWM", "KCMH", "KIND", "KFAR", "KMQT"]
if os.environ.get("FE_AIRPORTS"):
    AIRPORTS = os.environ["FE_AIRPORTS"].split(",")
MODELS = ["gem_seamless", "gem_hrdps_continental", "gfs_seamless", "gfs_hrrr", "ncep_nbm_conus",
          "ecmwf_ifs025", "ecmwf_ifs", "icon_seamless", "ukmo_seamless", "ecmwf_aifs025_single"]
WET_CODES = ("SN", "SG", "PL", "UP", "RA", "DZ", "GS")
ECHO_DBZ = float(os.environ.get("FE_ECHO_DBZ", "10"))     # ~0.1 cm/h: the lightest level shown
FAINT_TOP = float(os.environ.get("FE_FAINT_TOP", "20"))   # ~0.25 cm/h
FETCH_MINUTES = float(os.environ.get("FE_FETCH_MINUTES", "280"))
THREADS = int(os.environ.get("FE_THREADS", "8"))
T0 = time.time()

# Named cases at Milton (43.52 N, 79.88 W): UTC time of the card, and what it was doing.
MILTON = (43.518, -79.882)
NAMED = [("7 Dec 4:05 pm, real flurries", datetime(2026, 12, 7, 21, 5), True),
         ("25 Dec 7:41 am, dry (false Flurries)", datetime(2026, 12, 25, 12, 41), False),
         ("25 Dec 10:50 am, real flurries", datetime(2026, 12, 25, 15, 50), True),
         ("1 Jan 7:43 pm, dry (false Flurries)", datetime(2027, 1, 2, 0, 43), False)]


def out_of_time():
    return (time.time() - T0) / 60 > FETCH_MINUTES


def fetch(url, path, binary=False, timeout=60, tries=4):
    if path and os.path.exists(path):
        with open(path, "rb" if binary else "r") as f:
            body = f.read()
        return body
    for attempt in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-verify"})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                body = r.read()
            if not binary:
                body = body.decode()
            if path:
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "wb" if binary else "w") as f:
                    f.write(body)
            return body
        except urllib.error.HTTPError as e:
            if e.code in (400, 404):
                return None
            print("  HTTP", e.code, url[-100:], file=sys.stderr, flush=True)
            time.sleep(60 * (attempt + 1) if e.code == 429 else 5 * (attempt + 1))
        except Exception as e:
            print("  retry", attempt, url[-80:], e, file=sys.stderr, flush=True)
            time.sleep(5 * (attempt + 1))
    return None


def iem_id(icao):
    return icao[1:] if icao.startswith("K") and len(icao) == 4 else icao


def wet_bulb(t, rh):
    rh = min(100.0, max(1.0, rh))
    return (t * math.atan(0.151977 * math.sqrt(rh + 8.313659)) + math.atan(t + rh) - math.atan(rh - 1.676331)
            + 0.00391838 * rh ** 1.5 * math.atan(0.023101 * rh) - 4.686035)


def metars(icao, a, b):
    """[(time, t, rh, wx, cloudy)], lat, lon."""
    q = {"station": iem_id(icao), "data": ["tmpc", "relh", "skyc1", "skyc2", "skyc3", "wxcodes"],
         "year1": a.year, "month1": a.month, "day1": a.day,
         "year2": (b + timedelta(days=1)).year, "month2": (b + timedelta(days=1)).month,
         "day2": (b + timedelta(days=1)).day, "tz": "Etc/UTC",
         "format": "onlycomma", "latlon": "yes", "missing": "empty", "report_type": [3, 4]}
    url = "https://mesonet.agron.iastate.edu/cgi-bin/request/asos.py?" + urllib.parse.urlencode(q, doseq=True)
    body = fetch(url, os.path.join(CACHE, f"fe-iem-{icao}-{a}-{b}.csv"))
    rows, lat, lon = [], None, None
    if not body:
        return rows, lat, lon
    for row in csv.DictReader(io.StringIO(body)):
        try:
            ts = datetime.strptime(row["valid"], "%Y-%m-%d %H:%M")
            lat, lon = float(row["lat"]), float(row["lon"])
        except (ValueError, KeyError):
            continue
        t = float(row["tmpc"]) if row.get("tmpc") else None
        rh = float(row["relh"]) if row.get("relh") else None
        wx = (row.get("wxcodes") or "").upper()
        covers = {(row.get(k) or "").upper() for k in ("skyc1", "skyc2", "skyc3")}
        rows.append((ts, t, rh, wx, bool(covers & {"BKN", "OVC", "VV"})))
    return rows, lat, lon


def months(a, b):
    m = a.replace(day=1)
    while m <= b:
        e = (m.replace(day=28) + timedelta(days=4)).replace(day=1) - timedelta(days=1)
        yield max(m, a), min(e, b)
        m = e + timedelta(days=1)


def model_precip(tag, lat, lon):
    """{hour 'YYYY-MM-DDTHH:00': {model: mm}}."""
    out = defaultdict(dict)
    spans = [s for a, b in SPANS for s in months(a, b)]

    def load(span):
        a, b = span
        q = {"latitude": round(lat, 3), "longitude": round(lon, 3), "hourly": "precipitation",
             "models": ",".join(MODELS), "timezone": "GMT", "start_date": a.isoformat(), "end_date": b.isoformat()}
        url = "https://historical-forecast-api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q)
        time.sleep(1.0)
        body = fetch(url, os.path.join(CACHE, f"fe-hf-{tag}-{a}-{b}.json"), timeout=30)
        return json.loads(body) if body else None

    with ThreadPoolExecutor(3) as pool:
        for d in pool.map(load, spans):
            if not d:
                continue
            h = d.get("hourly", {})
            for m in MODELS:
                for t, v in zip(h.get("time", []), h.get(f"precipitation_{m}") or []):
                    if v is not None:
                        out[t][m] = v
    return out


def share(row, mm):
    if not row or len(row) < 3:
        return None
    return sum(1 for v in row.values() if v >= mm) / len(row)


# ---------- radar ----------

_WLD = {}


def world(stamp):
    """(ulx, uly, dx, dy) of the n0q mosaic; read from its .wld, else IEM's usual grid."""
    day = stamp[:8]
    if day in _WLD:
        return _WLD[day]
    y, m, d = stamp[:4], stamp[4:6], stamp[6:8]
    body = fetch(f"https://mesonet.agron.iastate.edu/archive/data/{y}/{m}/{d}/GIS/uscomp/n0q_{stamp}.wld", None,
                 timeout=30, tries=2)
    w = (-126.0, 50.0, 0.005, 0.005)
    if body:
        try:
            v = [float(x) for x in body.split()]
            w = (v[4], v[5], v[0], -v[3])
        except (ValueError, IndexError):
            pass
    _WLD[day] = w
    return w


def sample_points(points):
    """Per point: the five (dlat, dlon) spots for the median and the 10 km disk offsets."""
    out = {}
    for name, (lat, lon) in points.items():
        dlat = 2 / 111.0
        dlon = 2 / (111.0 * math.cos(math.radians(lat)))
        out[name] = (lat, lon, [(0, 0), (dlat, 0), (-dlat, 0), (0, dlon), (0, -dlon)])
    return out


def dbz(v):
    return None if v == 0 else v * 0.5 - 32.5


def read_frame(stamp, points):
    """{name: [median5 dBZ or None, max10 dBZ or None, coverage10]} or None when the frame is missing."""
    path = os.path.join(RADAR_DIR, f"{stamp}.json")
    if os.path.exists(path):
        with open(path) as f:
            d = json.load(f)
        if all(n in d for n in points):
            return d
    else:
        d = {}
    from PIL import Image  # noqa: E402
    y, m, dd = stamp[:4], stamp[4:6], stamp[6:8]
    url = f"https://mesonet.agron.iastate.edu/archive/data/{y}/{m}/{dd}/GIS/uscomp/n0q_{stamp}.png"
    body = fetch(url, None, binary=True, timeout=90)
    if not body:
        d["_missing"] = True
        os.makedirs(RADAR_DIR, exist_ok=True)
        with open(path, "w") as f:
            json.dump(d, f)
        return None
    ulx, uly, dx, dy = world(stamp)
    img = Image.open(io.BytesIO(body))
    img.load()
    W, H = img.size
    px = img.load()
    for name, (lat, lon, spots) in sample_points(points).items():
        vals = []
        for a, b in spots:
            c, r = int((lon + b - ulx) / dx), int((uly - (lat + a)) / dy)
            vals.append(dbz(px[c, r]) if 0 <= c < W and 0 <= r < H else None)
        nums = sorted(v if v is not None else -99 for v in vals)
        med = nums[2] if nums[2] > -99 else None
        rl, rn = int(10 / 111.0 / dy), int(10 / (111.0 * math.cos(math.radians(lat))) / dx)
        c0, r0 = int((lon - ulx) / dx), int((uly - lat) / dy)
        mx, n, hit = None, 0, 0
        for r in range(r0 - rl, r0 + rl + 1):
            for c in range(c0 - rn, c0 + rn + 1):
                if not (0 <= c < W and 0 <= r < H):
                    continue
                if ((r - r0) / rl) ** 2 + ((c - c0) / rn) ** 2 > 1:
                    continue
                v = dbz(px[c, r])
                n += 1
                if v is not None:
                    mx = v if mx is None else max(mx, v)
                    if v >= ECHO_DBZ:
                        hit += 1
        d[name] = [med, mx, round(hit / n, 3) if n else 0]
    os.makedirs(RADAR_DIR, exist_ok=True)
    with open(path, "w") as f:
        json.dump(d, f)
    return d


def cached_frame(stamp):
    path = os.path.join(RADAR_DIR, f"{stamp}.json")
    if not os.path.exists(path):
        return None
    with open(path) as f:
        d = json.load(f)
    return None if d.get("_missing") else d


def frames(stamps, points, label):
    todo = [s for s in sorted(set(stamps)) if not os.path.exists(os.path.join(RADAR_DIR, f"{s}.json"))]
    # Random order, so a run cut short by the time limit still scores an even sample of the winters.
    random.Random(7).shuffle(todo)
    print(f"{label}: {len(set(stamps))} frames, {len(todo)} to fetch", flush=True)
    done = 0
    with ProcessPoolExecutor(THREADS) as pool:
        futs = {}
        it = iter(todo)
        for s in it:
            futs[pool.submit(read_frame, s, points)] = s
            if len(futs) >= THREADS * 2:
                break
        while futs:
            for f in as_completed(list(futs)):
                futs.pop(f)
                try:
                    f.result()
                except Exception as e:
                    print("  frame failed", e, file=sys.stderr, flush=True)
                done += 1
                if done % 200 == 0:
                    print(f"  {label}: {done}/{len(todo)} ({(time.time() - T0) / 60:.0f} min)", flush=True)
                if not out_of_time():
                    nxt = next(it, None)
                    if nxt:
                        futs[pool.submit(read_frame, nxt, points)] = nxt
                break
    if out_of_time():
        print(f"  {label}: stopped at the time limit; re-run to carry on", flush=True)


def stamp_of(dt):
    return dt.strftime("%Y%m%d%H%M")


# ---------- main ----------

def load_all():
    obs, pos = {}, {}
    for icao in AIRPORTS:
        rows = []
        for a, b in SPANS:
            r, lat, lon = metars(icao, a, b)
            rows += r
            if lat is not None:
                pos[icao] = (lat, lon)
        obs[icao] = sorted(rows)
    return obs, pos


def candidates(obs):
    """{icao: {frame time: (t, rh, tw, cloudy, wet_strict, wet_loose)}} for snow-air hours."""
    out = {}
    for icao, rows in obs.items():
        byhour = defaultdict(list)
        for r in rows:
            byhour[r[0].replace(minute=0)].append(r)
            byhour[(r[0] - timedelta(hours=1)).replace(minute=0)].append(r)
        c = {}
        for h, rs in byhour.items():
            f = h + timedelta(minutes=50)
            strict = [r for r in rs if timedelta(minutes=-5) <= r[0] - f <= timedelta(minutes=15)]
            loose = [r for r in rs if abs(r[0] - f) <= timedelta(minutes=30)]
            main = [r for r in strict if r[1] is not None and r[2] is not None]
            if not main:
                continue
            ts, t, rh, wx, cloudy = min(main, key=lambda r: abs(r[0] - f))
            tw = wet_bulb(t, rh)
            if tw > 1.3 or t > 3 or rh < 55:
                continue
            wet_s = any(any(k in r[3] for k in WET_CODES) for r in strict)
            wet_l = any(any(k in r[3] for k in WET_CODES) for r in loose)
            c[f] = (t, rh, tw, cloudy, wet_s, wet_l)
        out[icao] = c
    return out


def stage_obs():
    obs, pos = load_all()
    print("airports:", {k: len(v) for k, v in obs.items()}, flush=True)
    for icao, (lat, lon) in pos.items():
        model_precip(icao, lat, lon)
    model_precip("MILTON", *MILTON)
    cand = candidates(obs)
    points = dict(pos)
    points["MILTON"] = MILTON
    # Named cases: every 5 min for the 40 min before.
    named = []
    for _, t, _ in NAMED:
        base = t.replace(minute=t.minute - t.minute % 5)
        named += [stamp_of(base - timedelta(minutes=5 * k)) for k in range(9)]
    frames(named, points, "named")
    now = [stamp_of(f) for c in cand.values() for f in c]

    def earlier():
        # The :20 and :35 frames, only where a candidate has a faint echo at :50 (those are the cases).
        out = []
        for icao, c in cand.items():
            for f in c:
                d = cached_frame(stamp_of(f))
                if d and d.get(icao) and d[icao][0] is not None and ECHO_DBZ <= d[icao][0] < FAINT_TOP:
                    out += [stamp_of(f - timedelta(minutes=m)) for m in (30, 15)]
        return out

    # Earlier frames for the :50 frames already read first, so every run ends with scorable cases.
    frames(earlier(), points, "frames :20/:35 (so far)")
    frames(now, points, "frames :50")
    frames(earlier(), points, "frames :20/:35")


class Cell:
    def __init__(self):
        self.n = self.wet = self.loose = 0

    def add(self, wet, loose):
        self.n += 1
        self.wet += wet
        self.loose += loose

    def row(self, label):
        if not self.n:
            return f"  {label:<44} {0:>5}"
        return (f"  {label:<44} {self.n:>5}  {100 * self.wet / self.n:5.1f}%  {100 * self.loose / self.n:5.1f}%")


def score():
    obs, pos = load_all()
    cand = candidates(obs)
    models = {icao: model_precip(icao, *pos[icao]) for icao in pos}
    tables = defaultdict(Cell)
    cases = []
    for icao, c in cand.items():
        for f, (t, rh, tw, cloudy, wet_s, wet_l) in c.items():
            now = cached_frame(stamp_of(f))
            if not now or icao not in now:
                continue
            med, mx, cov = now[icao]
            row = models.get(icao, {}).get(f.replace(minute=0).strftime("%Y-%m-%dT%H:00"))
            sh2, sh1 = share(row, 0.2), share(row, 0.1)
            echo = med is not None and med >= ECHO_DBZ
            if not echo:
                tables["no echo at the spot (context)"].add(wet_s, wet_l)
                continue
            p = {m: cached_frame(stamp_of(f - timedelta(minutes=m))) for m in (30, 15)}
            prior = {m: (d[icao][0] if d and icao in d else "x") for m, d in p.items()}
            if prior[30] == "x":
                continue
            new30 = prior[30] is None or prior[30] < ECHO_DBZ
            faint = med < FAINT_TOP
            band = "faint" if faint else ("light" if med < 30 else "stronger")
            tables[f"{band} echo, {'new in 30 min' if new30 else 'there 30 min ago'}"].add(wet_s, wet_l)
            sb = "n/a" if sh2 is None else ("none" if sh2 == 0 else ("< half" if sh2 < 0.5 else ">= half"))
            tables[f"{band} echo, {'new' if new30 else 'old'}, models {sb} wet"].add(wet_s, wet_l)
            if band == "faint":
                tables[f"faint any age, models {sb} wet, RH {'>= 90' if rh >= 90 else '< 90'}"].add(wet_s, wet_l)
            if not (faint and new30):
                continue
            cases.append(dict(icao=icao, f=f, t=t, rh=rh, tw=tw, cloudy=cloudy, wet=wet_s, loose=wet_l,
                              med=med, mx=mx, cov=cov, sh2=sh2, sh1=sh1, prior=prior))
    print(f"Radar floor {ECHO_DBZ:g} dBZ, faint below {FAINT_TOP:g} dBZ; snow air (wet-bulb <= 1.3, RH >= 55).")
    print(f"Airports: {', '.join(sorted(pos))}. Spans: {', '.join(f'{a}..{b}' for a, b in SPANS)}.\n")
    hdr = f"  {'':<44} {'hours':>5}  {'wet':>6}  {'loose':>6}"
    print("All snow-air hours by echo at :50 (wet = METAR precip -5..+15 min; loose = +-30 min)")
    print(hdr)
    for k in sorted(tables):
        print(tables[k].row(k))

    def split(title, key, order=None):
        t = defaultdict(Cell)
        for c in cases:
            t[key(c)].add(c["wet"], c["loose"])
        print(f"\n{title}")
        print(hdr)
        for k in (order or sorted(t)):
            if k in t:
                print(t[k].row(str(k)))

    def sh_bin(v):
        if v is None:
            return "models n/a"
        return "models none wet" if v == 0 else ("models < half wet" if v < 0.5 else "models >= half wet")

    split("Faint new echoes by the models' wet share this hour (>= 0.2 mm)", lambda c: sh_bin(c["sh2"]),
          ["models none wet", "models < half wet", "models >= half wet", "models n/a"])
    split("... by the models' wet share at >= 0.1 mm", lambda c: sh_bin(c["sh1"]),
          ["models none wet", "models < half wet", "models >= half wet", "models n/a"])
    split("... by humidity", lambda c: "RH < 80" if c["rh"] < 80 else ("RH 80-89" if c["rh"] < 90 else "RH >= 90"),
          ["RH < 80", "RH 80-89", "RH >= 90"])
    split("... by echo strength", lambda c: f"{int(c['med'] // 2 * 2)}-{int(c['med'] // 2 * 2) + 2} dBZ")
    split("... by coverage within 10 km", lambda c: "< 10%" if c["cov"] < 0.1 else ("10-30%" if c["cov"] < 0.3 else ">= 30%"),
          ["< 10%", "10-30%", ">= 30%"])
    split("... by how long it's held", lambda c: ("new in 15 min" if c["prior"][15] in (None, "x") or (c["prior"][15] or 0) < ECHO_DBZ
                                                  else "held 15-30 min"),
          ["new in 15 min", "held 15-30 min"])
    split("... models x humidity", lambda c: f"{sh_bin(c['sh2'])}, {'RH >= 90' if c['rh'] >= 90 else 'RH < 90'}")
    split("... models x coverage", lambda c: f"{sh_bin(c['sh2'])}, cov {'>= 30%' if c['cov'] >= 0.3 else '< 30%'}")
    split("... by airport", lambda c: c["icao"])

    # Options, for the two model splits.
    print("\nWhat each way of showing it gets (faint new echoes, strict truth)")
    print(f"  {'group':<26} {'n':>5} {'snowed':>7}   fact: false Flurries   possible: hedged   drop: missed flurries")
    for label, pred in [("models < half wet", lambda c: c["sh2"] is not None and c["sh2"] < 0.5),
                        ("models >= half wet", lambda c: c["sh2"] is not None and c["sh2"] >= 0.5),
                        ("models none wet", lambda c: c["sh2"] == 0),
                        ("all", lambda c: True)]:
        g = [c for c in cases if pred(c)]
        if not g:
            continue
        w = sum(c["wet"] for c in g)
        print(f"  {label:<26} {len(g):>5} {100 * w / len(g):6.1f}%   {len(g) - w:>5} of {len(g):<5}"
              f"        {len(g):>5}          {w:>5} of {len(g)}")

    # Candidate rules: keep "Flurries" only when ...
    print("\nRules: keep 'Flurries' from a faint new echo only when ... (others: say 'Flurries possible' or drop)")
    rules = [
        ("today (always)", lambda c: True),
        ("models >= half wet", lambda c: (c["sh2"] or 0) >= 0.5),
        ("any model wet", lambda c: (c["sh2"] or 0) > 0),
        ("models >= half wet at 0.1 mm", lambda c: (c["sh1"] or 0) >= 0.5),
        ("models >= half or coverage >= 30%", lambda c: (c["sh2"] or 0) >= 0.5 or c["cov"] >= 0.3),
        ("models >= half or held 15+ min", lambda c: (c["sh2"] or 0) >= 0.5 or c["prior"][15] not in (None, "x") and c["prior"][15] >= ECHO_DBZ),
        ("echo >= 15 dBZ", lambda c: c["med"] >= 15),
    ]
    tot_w = sum(c["wet"] for c in cases)
    print(f"  {'rule':<40} {'kept':>5} {'right':>6} {'flurries kept':>14}")
    for name, rule in rules:
        k = [c for c in cases if rule(c)]
        w = sum(c["wet"] for c in k)
        print(f"  {name:<40} {len(k):>5} {100 * w / max(1, len(k)):5.1f}% {100 * w / max(1, tot_w):9.1f}% of {tot_w}")

    print("\nNamed cases at Milton (NEXRAD mosaic; Buffalo radar ~110 km away, beam ~1.5-2 km up)")
    mil = model_precip("MILTON", *MILTON)
    for label, t, truth in NAMED:
        base = t.replace(minute=t.minute - t.minute % 5)
        seq = []
        for k in range(8, -1, -1):
            d = cached_frame(stamp_of(base - timedelta(minutes=5 * k)))
            v = d.get("MILTON") if d else None
            seq.append("--" if not v else ("." if v[0] is None else f"{v[0]:.0f}"))
        row = mil.get(t.replace(minute=0).strftime("%Y-%m-%dT%H:00"))
        print(f"  {label:<38} dBZ -40..0 min: {' '.join(seq)}  models wet {share(row, 0.2)} (0.1 mm: {share(row, 0.1)})"
              f"  {'snowed' if truth else 'dry'}")

    with open("faint-echo-cases.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["icao", "frame_utc", "t", "rh", "wetbulb", "cloudy", "wet", "wet_loose", "dbz", "max10", "cov10",
                    "share02", "share01", "prior30", "prior15", "prior5"])
        for c in cases:
            w.writerow([c["icao"], c["f"].isoformat(), c["t"], c["rh"], round(c["tw"], 2), c["cloudy"], c["wet"],
                        c["loose"], c["med"], c["mx"], c["cov"], c["sh2"], c["sh1"],
                        c["prior"][30], c["prior"][15], ""])


if __name__ == "__main__":
    if os.environ.get("FE_STAGE") == "obs":
        stage_obs()
    else:
        score()
