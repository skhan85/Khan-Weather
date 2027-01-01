#!/usr/bin/env python3
"""Khan Weather's per-place learning: score the forecast against what happened at each place the
family uses, and correct that place's own, proven errors.

Runs on the relay (Saad's VPS), hourly from cron:

    7 * * * *  cd ~/khan-weather-relay/learn && python3 learner.py run >> run.log 2>&1

and the relay answers the app's GET /v1/learned?lat=..&lon=.. with `lookup(lat, lon)`, which also
registers the place (0.1° cell, about 10 km), so every place anyone in the family opens is learned.

Each hour, for every place opened in the last 30 days:
  * Truth for temperature: an official station within 10 km (ECCC SWOB in Canada, else an airport
    METAR), or failing that the middle of at least 3 Netatmo stations within 5 km (via the relay).
    Nothing farther: a station 25 km away has its own biases (tools/score_bias.py showed a bias
    learned at one station makes others worse), so a place without local truth learns nothing.
  * Truth for rain: the ECCC radar over the place (three frames in the hour, Canada), plus rain or
    drizzle reported by a station within 15 km (radar misses drizzle), plus home rain gauges. Family
    reports from the app override those when they carry enough weight (reports.hour_truth: one
    vote per reporter, weighed by track record and by the relay's second look at the spot).
  * Every 3 hours: the forecast for the next 5 days, the same way the app blends it (the region
    weights in blend-regions.json, fetched from the repo), plus Open-Meteo's chance of rain.

Learning, per place, from the last 45 days (recent days count more, half-weight after ~7 days):
  * Temperature: the blend's average error by 3-hour block of the day (8 numbers, the shape the app
    already reads), shrunk toward zero while there's little data, capped at ±3°.
  * Rain: how often it really rained here when the chance said p (one multiplier on the chance).
  * Timing: whether rain here tends to come early or late (reported only; storms differ too much
    for one shift to hold).
  * Models (track record): each model's own temperature error here, for the next day and for days
    2-5, turns into a multiplier on its blend weight (a model that has been closer here gets more
    say). The same for rain: how often each model's wet/dry call was right here reweights the share
    of models calling rain in the chance. Bias and the chance multiplier are then measured on the
    reweighted blend, the one the app will show.
  * Calm, clear nights: a second set of 3-hour biases for hours with little cloud and light wind,
    where a valley or a field can run degrees colder than the models; the rest of the hours keep
    their own set. Used only when it beats the single set.
Each correction is switched on only when it proves itself on the last 14 days, fitted each time on
data from before the forecast was made (as the app would have had it): at least 3% smaller error.
So it can't make a place worse for long, and nothing is tuned to Milton: each place earns its own.

Standard library only. Data lives next to this file (DATA_DIR): places.json, fc/, obs/, learned/.
"""
import concurrent.futures, json, math, os, statistics, sys, threading, time, urllib.parse, urllib.request
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
_PARENT = os.path.dirname(HERE)
if _PARENT not in sys.path:
    sys.path.insert(0, _PARENT)
try:
    import http_pool
except ImportError:
    http_pool = None
DATA = os.environ.get("LEARN_DATA_DIR", os.path.join(HERE, "data"))
RELAY = os.environ.get("LEARN_RELAY", "http://172.18.0.1:8787")
REGIONS_URL = ("https://raw.githubusercontent.com/skhan85/Khan-Weather/main/"
               "Packages/WeatherCore/blend-regions.json")
UA = {"User-Agent": "KhanWeather-learner/1 (github.com/skhan85/Khan-Weather)"}

ACTIVE_DAYS = 30          # a place not opened for this long stops being learned
MAX_PLACES = 30           # KHAN_LEARNER_PWS_V1: pinned + most recently opened; each costs ~1 Netatmo call/h of 60
KEEP_DAYS = 45            # history used
CHECK_DAYS = 14           # held-out window that must show a gain
MIN_DAYS = 10             # history needed before anything is switched on
GAIN = 0.97               # learned error must be at most this share of the raw error
ROLLBACK_RATIO = 1.02     # roll back an active correction if held-out error exceeds raw by >=2%
ROLLBACK_COOLDOWN_S = 48 * 3600  # keep rolled-back correction off for 48h to avoid flapping
ROLLBACK_KINDS = ("temperature", "rain", "models", "models_rain")
HALF_LIFE_DAYS = 7
TEMP_SHRINK_HOURS = 24    # per 3-hour block; ~8 days of data gives half the measured bias
TEMP_CAP = 3.0
POP_PRIOR = 8.0           # wet hours of prior belief that the chance is right
MODEL_SOFT = 1.0          # °C² added to each model's squared error before comparing (one reading wobbles)
MODEL_SHRINK_HOURS = 24   # hours of data for half the measured skill difference
MODEL_RANGE = (0.4, 2.5)  # a model's learned weight multiplier stays inside this
MODEL_SHORT_H = 24        # lead hours split: the next day, and days 2-5
RAIN_MODEL_SOFT = 0.05    # added to each model's wet/dry miss rate before comparing
RAIN_MODEL_SHRINK_HOURS = 72
CALM_CLOUD = 30.0         # % cloud cover under which an hour counts as clear (ModelBlend.calmCloud)
CALM_WIND = 10.0          # km/h wind under which an hour counts as calm (ModelBlend.calmWind)
MIN_CALM_CHECKED = 30     # calm hours needed in the check before the calm set can switch on
POP_RANGE = (0.5, 1.6)
LOCAL_KM = 10
NETATMO_KM = 5
NETATMO_TIGHT_KM = 4
NETATMO_WIDE_KM = 8
NEIGHBOUR_KM = 25
RAIN_REPORT_KM = 25
WET_MM = 0.2              # ModelBlend.wetHourMm
FC_EVERY_H = 3
FC_DAYS = 6
MODEL_IDS = {
    "canada": "gem_seamless", "canadaHighRes": "gem_hrdps_continental", "us": "gfs_seamless",
    "usHighRes": "gfs_hrrr", "europe": "ecmwf_ifs025", "uk": "ukmo_seamless", "germany": "icon_seamless",
    "europeAI": "ecmwf_aifs025_single", "usBlend": "ncep_nbm_conus", "europeHighRes": "ecmwf_ifs",
    "france": "meteofrance_seamless", "netherlands": "knmi_seamless", "denmark": "dmi_seamless",
    "norway": "metno_seamless", "japan": "jma_seamless", "swiss": "meteoswiss_icon_seamless",
    "usAI": "ncep_aigfs025", "china": "cma_grapes_global", "japanGlobal": "jma_gsm",
}

_PLACES_LOCK = threading.Lock()
_PLACES_CACHE = {"dir": None, "mtime": None, "data": None}


# ---------------------------------------------------------------- small helpers
def log(*a):
    print(datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%SZ"), *a, flush=True)


def get_json(url, timeout=20):
    if http_pool is not None:
        st, data = http_pool.get_json(url, headers=UA, timeout=timeout)
        if st == 204:
            return []
        if st != 200 or data is None:
            raise RuntimeError(f"HTTP {st}")
        return data
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        if r.status == 204:
            return []
        return json.loads(r.read().decode())


def km(a_lat, a_lon, b_lat, b_lon):
    la1, lo1, la2, lo2 = map(math.radians, (a_lat, a_lon, b_lat, b_lon))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 2 * 6371.0 * math.asin(min(1.0, math.sqrt(h)))


def cell_of(lat, lon):
    """Same as the app's ModelBlend.spotKey: tenths of a degree."""
    return f"{int(round(lat * 10))},{int(round(lon * 10))}"


def cell_centre(cell):
    a, b = cell.split(",")
    return int(a) / 10, int(b) / 10


def path(*parts):
    p = os.path.join(DATA, *parts)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    return p


def load(p, default):
    try:
        with open(p) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def save(p, obj):
    tmp = p + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, separators=(",", ":"))
    os.replace(tmp, p)


def append_jsonl(p, row):
    with open(p, "a") as f:
        f.write(json.dumps(row, separators=(",", ":")) + "\n")


def read_jsonl(p, since):
    out = []
    try:
        with open(p) as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if r.get("t", 0) >= since:
                    out.append(r)
    except OSError:
        pass
    return out


def trim_jsonl(p, since):
    rows = read_jsonl(p, since)
    tmp = p + ".tmp"
    with open(tmp, "w") as f:
        for r in rows:
            f.write(json.dumps(r, separators=(",", ":")) + "\n")
    os.replace(tmp, p)


def in_canada(lat, lon):
    return (lat >= 49.0 and -141.0 <= lon <= -52.0) or (41.6 <= lat < 49.0 and -95.2 <= lon <= -52.0)


def in_eccc_radar(lat, lon):
    return 24.0 <= lat <= 70.0 and -168.0 <= lon <= -50.0


# ---------------------------------------------------------------- the relay's side
def lookup(lat, lon, register=True, now=None):
    """What /v1/learned returns. Registers the place's cell so the hourly run learns it."""
    now = now or time.time()
    cell = cell_of(lat, lon)
    if register:
        with _PLACES_LOCK:
            p_file = path("places.json")
            try:
                mtime = os.stat(p_file).st_mtime_ns
            except OSError:
                mtime = None
            if _PLACES_CACHE["dir"] != DATA or _PLACES_CACHE["data"] is None or _PLACES_CACHE["mtime"] != mtime:
                _PLACES_CACHE["dir"] = DATA
                _PLACES_CACHE["data"] = load(p_file, {})
                _PLACES_CACHE["mtime"] = mtime
            places = _PLACES_CACHE["data"]
            p = places.get(cell)
            # Write at most every 10 minutes per cell, so a busy relay isn't rewriting the file.
            if not p or now - p.get("last_seen", 0) > 600:
                disk = load(p_file, {})
                for dc, dp in disk.items():
                    if dc not in places:
                        places[dc] = dp
                    else:
                        if dp.get("pinned") and not places[dc].get("pinned"):
                            places[dc]["pinned"] = True
                        if dp.get("name") and not places[dc].get("name"):
                            places[dc]["name"] = dp["name"]
                p = places.get(cell)
                places[cell] = dict(p or {}, first_seen=(p or {}).get("first_seen", now), last_seen=now)
                try:
                    save(p_file, places)
                    _PLACES_CACHE["mtime"] = os.stat(p_file).st_mtime_ns
                except OSError:
                    pass
    learned = load(path("learned", cell.replace(",", "_") + ".json"), None)
    if not learned:
        return {"cell": cell, "status": "learning", "temperature": {"enabled": False},
                "rain": {"enabled": False}, "days": 0}
    return learned


# ---------------------------------------------------------------- observations
def metars(lat, lon):
    d = 0.3
    bbox = f"{lat - d:.3f},{lon - d * 1.5:.3f},{lat + d:.3f},{lon + d * 1.5:.3f}"
    try:
        rows = get_json(f"https://aviationweather.gov/api/data/metar?bbox={bbox}&format=json")
    except Exception as e:
        log("  metar failed", e)
        return []
    out = []
    for m in rows or []:
        if m.get("lat") is None or m.get("lon") is None or m.get("obsTime") is None:
            continue
        out.append({"name": m.get("icaoId") or m.get("name"), "km": km(lat, lon, m["lat"], m["lon"]),
                    "lat": float(m["lat"]), "lon": float(m["lon"]),
                    "t": m["obsTime"], "temp": m.get("temp"), "wx": (m.get("wxString") or "").upper()})
    return out


def swob(lat, lon, now):
    if not in_canada(lat, lon):
        return []
    since = datetime.fromtimestamp(now - 5400, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    q = {"f": "json", "bbox": f"{lon - 0.15:.3f},{lat - 0.1:.3f},{lon + 0.15:.3f},{lat + 0.1:.3f}",
         "datetime": since + "/..", "_is-minutely_obs-value": "false", "sortby": "-obs_date_tm", "limit": "80"}
    try:
        d = get_json("https://api.weather.gc.ca/collections/swob-realtime/items?" + urllib.parse.urlencode(q))
    except Exception as e:
        log("  swob failed", e)
        return []
    newest = {}
    for f in d.get("features", []):
        p, g = f.get("properties", {}), f.get("geometry", {}).get("coordinates")
        if not g or p.get("air_temp") in (None, "") or "TEST" in str(p.get("stn_nam-value", "")).upper():
            continue
        try:
            t = datetime.fromisoformat(p["obs_date_tm"].replace("Z", "+00:00")).timestamp()
            temp = float(p["air_temp"])
        except (KeyError, ValueError):
            continue
        rain = p.get("pcpn_amt_pst1hr", p.get("rnfl_amt_pst1hr"))
        key = p.get("msc_id-value") or p.get("stn_nam-value")
        if key in newest and newest[key]["t"] >= t:
            continue
        try:
            rain = float(rain) if rain not in (None, "") else None
        except ValueError:
            rain = None
        newest[key] = {"name": p.get("stn_nam-value"), "km": km(lat, lon, g[1], g[0]),
                       "lat": float(g[1]), "lon": float(g[0]), "t": t,
                       "temp": temp, "rain1h": rain}
    try:
        parent = os.path.dirname(HERE)
        if parent not in sys.path:
            sys.path.insert(0, parent)
        import official_obs
        for p in official_obs.fetch_canada_partner_obs(lat, lon, now=now, max_km=12.0, max_age=5400):
            key = p.get("name")
            if key and (key not in newest or newest[key]["t"] < p["observed"]):
                newest[key] = {
                    "name": p["name"], "km": km(lat, lon, p["lat"], p["lon"]),
                    "lat": p["lat"], "lon": p["lon"], "t": p["observed"],
                    "temp": p["temperature"], "rain1h": p.get("rain_mm"),
                }
    except Exception as e:
        log("  swob partners failed", e)
    return list(newest.values())


def relay_official(lat, lon):
    """Query relay's global/EU/US/DE/JP official station observations (eu_obs)."""
    parent = os.path.dirname(HERE)
    if parent not in sys.path:
        sys.path.insert(0, parent)
    try:
        import eu_obs
        st = (eu_obs.get_obs(lat, lon, include_us_de=True) or {}).get("station")
        if not st or st.get("temperature") is None or st.get("observed") is None:
            return []
        return [{
            "name": f"{st.get('provider', 'obs')} {st.get('name', 'station')}",
            "km": float(st.get("distance_km") or 0.0),
            "lat": float(st["lat"]) if st.get("lat") is not None else None,
            "lon": float(st["lon"]) if st.get("lon") is not None else None,
            "t": float(st["observed"]),
            "temp": float(st["temperature"]),
            "rain1h": st.get("rain_mm"),
        }]
    except Exception as e:
        log("  relay_official failed", e)
        return []


def pws_stations(lat, lon):
    try:
        d = get_json(f"{RELAY}/v1/netatmo?lat={lat:.4f}&lon={lon:.4f}", timeout=15)
    except Exception as e:
        log("  netatmo failed", e)
        return []
    out = []
    for s in d.get("stations", []):
        if s.get("lat") is None:
            continue
        out.append({"km": km(lat, lon, s["lat"], s["lon"]), "t": s.get("observed") or 0,
                    "lat": float(s["lat"]), "lon": float(s["lon"]), "src": s.get("source") or "pws",
                    "temp": s.get("temperature"), "rain1h": s.get("rain_60min")})
    return merge_same_point(out)


def merge_same_point(stations):
    """KHAN_LEARNER_PWS_V1: stations at an identical spot (e.g. two WeatherXM devices on one hex point)
    are one witness, not two: average their temperature (and rain), keep the newest time."""
    groups, order = {}, []
    for s in stations:
        if s.get("lat") is None or s.get("lon") is None:
            order.append([s])
            continue
        k = (round(s["lat"], 4), round(s["lon"], 4))
        if k not in groups:
            groups[k] = []
            order.append(groups[k])
        groups[k].append(s)
    out = []
    for g in order:
        if len(g) == 1:
            out.append(g[0])
            continue
        m = dict(g[0])
        temps = [x["temp"] for x in g if x.get("temp") is not None]
        rains = [x["rain1h"] for x in g if x.get("rain1h") is not None]
        m["temp"] = round(sum(temps) / len(temps), 2) if temps else None
        m["rain1h"] = round(sum(rains) / len(rains), 2) if rains else None
        m["t"] = max(x.get("t") or 0 for x in g)
        out.append(m)
    return out


netatmo = pws_stations


def _radar_frame_layer(lat, lon, t_str, layer):
    q = {"service": "WMS", "version": "1.3.0", "request": "GetFeatureInfo", "layers": layer,
         "query_layers": layer, "crs": "EPSG:4326",
         "bbox": f"{lat - 0.01:.4f},{lon - 0.01:.4f},{lat + 0.01:.4f},{lon + 0.01:.4f}",
         "width": 3, "height": 3, "i": 1, "j": 1, "info_format": "application/json", "time": t_str}
    d = get_json("https://geo.weather.gc.ca/geomet?" + urllib.parse.urlencode(q), timeout=15)
    feats = d.get("features") or []
    v = (feats[0].get("properties", {}).get("value") if feats else 0) or 0
    return float(v)


def radar_mean_rate(lat, lon, hour_end):
    """Mean of three ECCC radar frames in the hour before `hour_end` (rain mm/h or snow cm/h), or None.
    Like a model's hourly precipitation, which is what fell in the hour up to its time."""
    minutes = (48, 30, 12)   # KHAN_LEARN_RADAR6MIN_V1: ECCC 1 km radar frames are every 6 min (:00, :06, ...)
    layers = ("RADAR_1KM_RRAI", "RADAR_1KM_RSNO")
    times = {m: datetime.fromtimestamp(hour_end - m * 60, timezone.utc).strftime("%Y-%m-%dT%H:%M:00Z") for m in minutes}
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            futs = {(m, layer): pool.submit(_radar_frame_layer, lat, lon, times[m], layer)
                    for m in minutes for layer in layers}
            vals = []
            for m in minutes:
                # the two layers are the same echo read two ways
                vals.append(max(futs[(m, layer)].result() for layer in layers))
        return sum(vals) / len(vals)
    except Exception:
        return None


WET_CODES = ("DZ", "RA", "SN", "SG", "PL", "UP")


def _pws_cluster(nets, max_km, near_top, members=None):
    """Temperatures of >=3 agreeing home stations within max_km (any network). KHAN_LEARNER_PWS_V1:
    `members`, if given, is filled with the stations used (for the per-network count in the log)."""
    homes = [x for x in nets if x["temp"] is not None and x["km"] <= max_km and near_top(x)]
    if len(homes) >= 4:
        mid = statistics.median(x["temp"] for x in homes)
        agreeing = [x for x in homes if abs(x["temp"] - mid) <= 2.5]
        if len(agreeing) >= 3:
            homes = agreeing
    if len(homes) < 3:
        return []
    if members is not None:
        members[:] = homes
    return [x["temp"] for x in homes]


def _net_counts(members):
    c = {}
    for x in members:
        c[x.get("src", "pws")] = c.get(x.get("src", "pws"), 0) + 1
    return dict(sorted(c.items()))


def _neighbour_temp_shift(lat, lon, slat, slon):
    """Carry temperature from a 10-25 km airport/official station using the model's spatial delta."""
    url = (
        f"https://api.open-meteo.com/v1/forecast?latitude={lat:.4f},{slat:.4f}"
        f"&longitude={lon:.4f},{slon:.4f}&current=temperature_2m&timezone=UTC"
    )
    for attempt in range(2):
        try:
            res = get_json(url, timeout=8)
            if isinstance(res, list) and len(res) >= 2:
                t_m = (res[0].get("current") or {}).get("temperature_2m")
                s_m = (res[1].get("current") or {}).get("temperature_2m")
                if t_m is not None and s_m is not None and abs(float(t_m) - float(s_m)) <= 6.0:
                    return float(t_m) - float(s_m)
            return None
        except Exception:
            if attempt == 0:
                time.sleep(0.5)
    return None


def relay_nowcast_rate(lat, lon, hour_start):
    """Outside ECCC radar, only use real radar observation sources (e.g. DWD BrightSky), never future model minutely."""
    try:
        d = get_json(f"{RELAY}/v1/nowcast?lat={lat:.4f}&lon={lon:.4f}&cold=1", timeout=8)
        if not d or d.get("source") not in ("ECCC Radar 1km", "DWD Radar 1km"):
            return None
        slots = d.get("slots") or []
        if not slots:
            return None
        vals = [
            float(s.get("precip_mmh") or 0.0)
            for s in slots
            if abs(float(s.get("epoch") or 0) - hour_start) <= 1800
        ]
        return (sum(vals) / len(vals)) if vals else None
    except Exception:
        return None


def observe(lat, lon, hour_start, now):
    """One hour's truth at a place: {temp, temp_src, wet, wet_src}. Fields are None when unknown."""
    row = {"t": hour_start, "temp": None, "temp_src": None, "wet": None, "wet_src": None}
    near_top = lambda x: abs(x["t"] - hour_start) <= 40 * 60    # noqa: E731
    use_radar = in_eccc_radar(lat, lon)
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        f_mets = pool.submit(metars, lat, lon)
        f_sws = pool.submit(swob, lat, lon, now)
        f_ext = pool.submit(relay_official, lat, lon)
        f_nets = pool.submit(netatmo, lat, lon)
        f_rate = pool.submit(radar_mean_rate if use_radar else relay_nowcast_rate, lat, lon, hour_start)
        mets = f_mets.result()
        sws = f_sws.result()
        ext = f_ext.result()
        nets = f_nets.result()
        rate = f_rate.result() if f_rate else None

    official = [x for x in sws + ext + mets if x["temp"] is not None and x["km"] <= LOCAL_KM and near_top(x)]
    best_official = min(official, key=lambda x: x["km"]) if official else None
    used = []    # KHAN_LEARNER_PWS_V1
    tight_homes = _pws_cluster(nets, NETATMO_TIGHT_KM, near_top, used)
    if best_official and (best_official["km"] <= NETATMO_TIGHT_KM or not tight_homes):
        row["temp"], row["temp_src"] = round(best_official["temp"], 1), f"station {best_official['name']} {best_official['km']:.0f} km"
    elif tight_homes:
        row["temp"], row["temp_src"] = round(statistics.median(tight_homes), 1), f"{len(tight_homes)} PWS stations"
        row["temp_nets"] = _net_counts(used)
    else:
        homes = _pws_cluster(nets, NETATMO_KM, near_top, used) or _pws_cluster(nets, NETATMO_WIDE_KM, near_top, used)
        if homes:
            row["temp"], row["temp_src"] = round(statistics.median(homes), 1), f"{len(homes)} PWS stations"
            row["temp_nets"] = _net_counts(used)
        else:
            far = [
                x for x in sws + ext + mets
                if x["temp"] is not None and LOCAL_KM < x["km"] <= NEIGHBOUR_KM
                and x.get("lat") is not None and x.get("lon") is not None and near_top(x)
            ]
            if far:
                best = min(far, key=lambda x: x["km"])
                shift = _neighbour_temp_shift(lat, lon, best["lat"], best["lon"])
                if shift is not None:
                    row["temp"] = round(best["temp"] + shift, 1)
                    row["temp_src"] = f"neighbour {best['name']} {best['km']:.0f} km"

    reasons, dry_evidence = [], False
    if rate is not None:
        if rate >= WET_MM:
            reasons.append(f"radar {rate:.1f} mm/h")
        elif rate < 0.1:
            dry_evidence = True
    recent = [x for x in mets if x["km"] <= RAIN_REPORT_KM and hour_start - 3600 <= x["t"] <= hour_start + 600]
    wet_metar = [x for x in recent if any(c in x["wx"] for c in WET_CODES)]
    if wet_metar:
        reasons.append(f"{wet_metar[0]['name']} reports {wet_metar[0]['wx']}")
    elif recent and rate is None:
        dry_evidence = True
    gauges = [x for x in sws + ext if x.get("rain1h") is not None and x["km"] <= LOCAL_KM] + \
             [x for x in nets if x.get("rain1h") is not None and x["km"] <= NETATMO_KM]
    if any(x["rain1h"] >= WET_MM for x in gauges):
        reasons.append("rain gauge")
    elif gauges and rate is None and not reasons:
        dry_evidence = True
    if reasons:
        row["wet"], row["wet_src"] = 1, "; ".join(reasons)
    elif dry_evidence:
        row["wet"], row["wet_src"] = 0, "radar dry" if rate is not None else "station dry"
    # KHAN_REPORTS_V1: someone outside said what it was doing (the app's "What's it doing now?" button, reports.py).
    try:
        import reports
        said = reports.hour_truth(lat, lon, hour_start, now)
    except Exception:
        said = None
    if said is not None:
        row["wet"], row["wet_src"] = said
    return row


# ---------------------------------------------------------------- forecasts
_regions = {"t": 0, "d": None}


def _local_regions_path():
    p = "/home/ubuntu/git/Khan-Weather/Packages/WeatherCore/blend-regions.json"
    return p if os.path.exists(p) else None


def regions():
    if _regions["d"] is None or time.time() - _regions["t"] > 86400:
        lp = _local_regions_path()
        if lp:
            _regions["d"] = load(lp, None)
        if _regions["d"] is None:
            try:
                _regions["d"] = get_json(REGIONS_URL)
                save(path("blend-regions.json"), _regions["d"])
            except Exception as e:
                log("  regions fetch failed", e)
                _regions["d"] = _regions["d"] or load(path("blend-regions.json"), None)
        _regions["t"] = time.time()
    return _regions["d"]


SYNOPTIC_MODELS = {"europeAI", "europe", "germany", "canada", "us", "uk"}


def _relay_weights(lat, lon):
    try:
        d = get_json(f"{RELAY}/v1/weights?lat={lat:.2f}&lon={lon:.2f}", timeout=8)
        return d or {}
    except Exception:
        return {}


def region_for(lat, lon):
    d = regions()
    for r in d["regions"]:
        for la0, la1, lo0, lo1 in r["boxes"]:
            if la0 <= lat <= la1 and lo0 <= lon <= lo1:
                return r
    return d["global"]


def weight(by_day, model, lead, short_range=None):
    """ModelBlend.tablePrior: shortRange (<12h) interpolated to byDay[0] at 12h, then day rows."""
    centres = (1.5, 4.0, 8.5)
    if short_range and len(short_range) == len(centres) and by_day and lead < 12:
        xs = list(centres) + [12.0]
        ys = [sr.get(model, 0.0) for sr in short_range] + [by_day[0].get(model, 0.0)]
        if lead <= xs[0]:
            return ys[0]
        for k in range(1, len(xs)):
            if lead <= xs[k]:
                f = (lead - xs[k - 1]) / (xs[k] - xs[k - 1])
                return ys[k - 1] * (1 - f) + ys[k] * f
        return ys[-1]
    x = min(max((lead - 12) / 24, 0), len(by_day) - 1)
    i = int(x)
    j = min(i + 1, len(by_day) - 1)
    f = x - i
    return by_day[i].get(model, 0) * (1 - f) + by_day[j].get(model, 0) * f


def _regional_map_for_lead(rw_resp, lead):
    reg_base = rw_resp.get("weights") or None
    reg_d1 = rw_resp.get("weights_d1") or None
    reg_d3 = rw_resp.get("weights_d3") or None
    if reg_d1 and reg_d3:
        t = min(1.0, max(0.0, (lead - 24.0) / 48.0))
        merged = {}
        for m in set(reg_d1) | set(reg_d3):
            w1 = reg_d1.get(m, reg_d3.get(m, 0.0))
            w3 = reg_d3.get(m, 0.0)
            v = w1 * (1 - t) + w3 * t
            if v > 0:
                merged[m] = v
        return merged or reg_base
    if reg_d1 and lead <= 36:
        return reg_d1
    return reg_base


def forecast(lat, lon, now):
    reg = region_for(lat, lon)
    names = [m for m in reg["models"] if m in MODEL_IDS]
    name_set = set(names)
    ids = [MODEL_IDS[m] for m in names]
    rw_resp = _relay_weights(lat, lon)
    q = {"latitude": f"{lat:.2f}", "longitude": f"{lon:.2f}", "timezone": "GMT", "forecast_days": FC_DAYS,
         "hourly": "temperature_2m,precipitation,precipitation_probability,cloud_cover,wind_speed_10m",
         "models": ",".join(["best_match"] + ids)}
    d = get_json("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q), timeout=30)
    h = d["hourly"]
    times = [datetime.fromisoformat(t).replace(tzinfo=timezone.utc).timestamp() for t in h["time"]]
    hours = {}
    for k, t in enumerate(times):
        lead = (t - now) / 3600
        if lead < 1:
            continue
        reg_map = _regional_map_for_lead(rw_resp, lead)
        if reg_map:
            has_non_syn = any(m not in SYNOPTIC_MODELS for m in reg_map)
            eligible = name_set if has_non_syn else (SYNOPTIC_MODELS & name_set)
            reg_tot = sum(v for m, v in reg_map.items() if m in eligible)
        else:
            eligible = set()
            reg_tot = 0.0
        num = den = 0.0
        wet = n = 0
        models = {}
        cw = cn = ww = wn = 0.0
        for name, mid in zip(names, ids):
            tv = (h.get(f"temperature_2m_{mid}") or [None] * len(times))[k]
            pv = (h.get(f"precipitation_{mid}") or [None] * len(times))[k]
            cv = (h.get(f"cloud_cover_{mid}") or [None] * len(times))[k]
            wv = (h.get(f"wind_speed_10m_{mid}") or [None] * len(times))[k]
            w = None
            if tv is not None:
                # KHAN_LEARN_WINTER_V1: the app swaps in a region's winter weights Dec-Feb (BlendRegion.at).
                by_day = reg["byDay"]
                if reg.get("winterByDay") and time.gmtime(now).tm_mon in (12, 1, 2):
                    by_day = reg["winterByDay"]
                prior = weight(by_day, name, lead, reg.get("shortRange"))
                if reg_tot > 0:
                    if name in eligible and reg_map.get(name, 0.0) > 0:
                        w = 0.5 * prior + 0.5 * (reg_map[name] / reg_tot)
                    else:
                        w = 0.5 * prior
                else:
                    w = prior
                num += w * tv
                den += w
                if cv is not None:
                    cw += w * cv
                    cn += w
                if wv is not None:
                    ww += w * wv
                    wn += w
            if pv is not None:
                n += 1
                wet += pv >= WET_MM
            if tv is not None or pv is not None:
                # [temperature, blend weight, precipitation] for the track record (learn_models)
                models[name] = [None if tv is None else round(tv, 2), None if w is None else round(w, 4),
                                None if pv is None else round(pv, 2)]
        if den <= 0:
            continue
        pop = (h.get("precipitation_probability_best_match") or [None] * len(times))[k]
        hours[str(int(t))] = [round(num / den, 2), round(wet / n, 2) if n >= 3 else None,
                              None if pop is None else round(pop / 100, 2), models,
                              round(cw / cn, 1) if cn > 0 else None, round(ww / wn, 1) if wn > 0 else None]
    return {"t": now, "region": reg["id"], "hours": hours}


# ---------------------------------------------------------------- learning
def decay(age_s):
    return 0.5 ** (age_s / 86400 / HALF_LIFE_DAYS)


def bin_of(t):
    return int((t % 86400) // 10800)


def pairs(fcs, obs):
    """[(issued, valid, lead_h, temp_err, p_wetshare, p_pop, wet, models, obs_temp, cloud, wind)]
    where there's a truth. models is {name: [temp, weight, precip]} (None in rows logged before the
    track record), cloud and wind the blend's at the valid hour (None likewise)."""
    by_t = {r["t"]: r for r in obs}
    out = []
    for f in fcs:
        for vs, row in f["hours"].items():
            temp, share, pop = row[0], row[1], row[2]
            models = row[3] if len(row) > 3 else None
            cloud = row[4] if len(row) > 4 else None
            wind = row[5] if len(row) > 5 else None
            v = int(vs)
            o = by_t.get(v)
            if not o:
                continue
            err = None if o["temp"] is None else temp - o["temp"]
            out.append((f["t"], v, (v - f["t"]) / 3600, err, share, pop, o["wet"], models, o["temp"],
                        cloud, wind))
    return out


def fit_temperature(ps, cutoff):
    """8 three-hour biases (°C, + = forecast warm) from pairs whose valid time is before `cutoff`."""
    per_hour = {}
    for issued, v, lead, err, *_ in ps:
        if err is None or v >= cutoff or lead < 6 or lead > 120:
            continue
        per_hour.setdefault(v, []).append(err)
    s, w, n = [0.0] * 8, [0.0] * 8, [0] * 8
    for v, errs in per_hour.items():
        b = bin_of(v)
        wt = decay(cutoff - v)
        s[b] += wt * sum(errs) / len(errs)
        w[b] += wt
        n[b] += 1
    raw = [(s[i] / w[i]) * (n[i] / (n[i] + TEMP_SHRINK_HOURS)) if w[i] > 0 else 0.0 for i in range(8)]
    smooth = [0.25 * raw[i - 1] + 0.5 * raw[i] + 0.25 * raw[(i + 1) % 8] for i in range(8)]
    return [round(max(-TEMP_CAP, min(TEMP_CAP, x)), 2) for x in smooth]


def bias_at(bins, t):
    """ModelBlend.diurnalBias: bins centred at 01:30, 04:30, ... UTC, linear in between."""
    pos = ((t % 86400) / 3600 - 1.5) / 3
    lo = math.floor(pos)
    f = pos - lo
    return bins[lo % 8] * (1 - f) + bins[(lo + 1) % 8] * f


def _app_pop(share, pop):
    """Match ModelBlend.hourlyChance: 0.5 * openMeteo + 0.5 * model wet share when share is available."""
    if pop is None:
        return None
    return (0.5 * pop + 0.5 * share) if share is not None else pop


def fit_rain(ps, cutoff):
    """Multiplier on the chance of rain from pairs before `cutoff` (lead 1-48 h)."""
    per_hour = {}
    for issued, v, lead, err, share, pop, wet, *_ in ps:
        p = _app_pop(share, pop)
        if wet is None or p is None or v >= cutoff or lead > 48:
            continue
        per_hour.setdefault(v, [wet, []])[1].append(p)
    O = P = 0.0
    for v, (wet, pops) in per_hour.items():
        wt = decay(cutoff - v)
        O += wt * wet
        P += wt * sum(pops) / len(pops)
    factor = (O + POP_PRIOR) / (P + POP_PRIOR)
    return round(max(POP_RANGE[0], min(POP_RANGE[1], factor)), 3)


def check(ps, now, fit, score):
    """Held-out check over the last CHECK_DAYS: each 00/12 UTC forecast corrected with a fit made
    from data before it was issued. Returns (raw score, learned score, count, days)."""
    start = now - CHECK_DAYS * 86400
    by_issue = {}
    for p in ps:
        if p[0] >= start and int(p[0]) % 43200 < 3600:      # the 00 and 12 UTC forecasts
            by_issue.setdefault(p[0], []).append(p)
    raw = lrn = 0.0
    n = 0
    days = set()
    for issued, rows in by_issue.items():
        model = fit(ps, issued)
        r, l, k = score(model, rows)
        raw += r
        lrn += l
        n += k
        if k:
            days.add(int(issued // 86400))
    return raw, lrn, n, len(days)


def temp_score(bins, rows):
    r = l = 0.0
    k = 0
    for issued, v, lead, err, *_ in rows:
        if err is None or lead < 6 or lead > 120:
            continue
        r += abs(err)
        l += abs(err - bias_at(bins, v))
        k += 1
    return r, l, k


def rain_score(factor, rows):
    r = l = 0.0
    k = 0
    for issued, v, lead, err, share, pop, wet, *_ in rows:
        p = _app_pop(share, pop)
        if wet is None or p is None or lead > 48:
            continue
        r += (p - wet) ** 2
        l += (min(1.0, p * factor) - wet) ** 2
        k += 1
    return r, l, k


def timing(ps, now):
    """Hours (−3..3) the chance of rain would best be shifted by, over the last 30 days, lead ≤ 24 h."""
    since = now - 30 * 86400
    rows = [p for p in ps if p[1] >= since and p[6] is not None and p[5] is not None and p[2] <= 24]
    if sum(p[6] for p in rows) < 10:
        return None
    wet_at = {p[1]: p[6] for p in rows}
    best = (None, None)
    base = None
    for lag in range(-3, 4):
        tot = k = 0
        for issued, v, lead, err, share, pop, wet, *_ in rows:
            o = wet_at.get(v + lag * 3600)
            if o is None:
                continue
            tot += (pop - o) ** 2
            k += 1
        if not k:
            continue
        b = tot / k
        if lag == 0:
            base = b
        if best[1] is None or b < best[1]:
            best = (lag, b)
    if base is None or best[0] is None:
        return None
    if best[1] > GAIN * base:      # no shift is clearly better: call it on time
        best = (0, base)
    return {"best_shift_h": best[0], "brier_now": round(base, 4), "brier_shifted": round(best[1], 4),
            "note": "+ means rain here tends to come later than forecast"}


def nowcast_scorecard(ps, now):
    """Next-2-hours (lead <= 2h) rain scorecard over the last CHECK_DAYS against observed truth."""
    since = now - CHECK_DAYS * 86400
    hits = misses = false_alarms = correct_dry = 0
    brier_sum = 0.0
    for issued, v, lead, err, share, pop, wet, *_ in ps:
        if wet is None or lead > 2 or issued < since:
            continue
        p = _app_pop(share, pop)
        if p is None:
            continue
        predicted_wet = p >= 0.4
        if predicted_wet and wet == 1:
            hits += 1
        elif not predicted_wet and wet == 1:
            misses += 1
        elif predicted_wet and wet == 0:
            false_alarms += 1
        else:
            correct_dry += 1
        brier_sum += (p - wet) ** 2
    total = hits + misses + false_alarms + correct_dry
    if total == 0:
        return None
    return {
        "checked": total,
        "hits": hits,
        "misses": misses,
        "false_alarms": false_alarms,
        "correct_dry": correct_dry,
        "brier": round(brier_sum / total, 4),
    }


# ---------------------------------------------------------------- track record of each model
def band_share(lead):
    """How much of the next-day ('short') multiplier applies at `lead` h; the rest is days 2-5.
    The same ramp as ModelBlend.learnedModelFactor: all short to 18 h, all long from 30 h."""
    return max(0.0, min(1.0, (30.0 - lead) / 12.0))


def factor_at(factors, name, lead):
    s = band_share(lead)
    return (s * factors.get("short", {}).get(name, 1.0) + (1 - s) * factors.get("long", {}).get(name, 1.0))


def _skill_factors(stats, soft, shrink_hours):
    """{name: (decayed mean squared error, hours)} -> {name: multiplier}: models below the middle
    error get more weight ((middle+soft)/(error+soft))², shrunk toward 1 while there's little data."""
    if len(stats) < 2:
        return {}
    mid = statistics.median(e for e, _ in stats.values())
    out = {}
    for name, (e, n) in stats.items():
        f = ((mid + soft) / (e + soft)) ** 2
        f = 1 + (f - 1) * n / (n + shrink_hours)
        out[name] = round(max(MODEL_RANGE[0], min(MODEL_RANGE[1], f)), 3)
    return out


def fit_models(ps, cutoff):
    """Temperature weight multipliers {"short": {name: f}, "long": {...}} from pairs before `cutoff`."""
    acc = {"short": {}, "long": {}}
    for issued, v, lead, err, share, pop, wet, models, obs_t, *_ in ps:
        if not models or obs_t is None or v >= cutoff or lead < 1 or lead > 120:
            continue
        b = "short" if lead < MODEL_SHORT_H else "long"
        wt = decay(cutoff - v)
        for name, (tv, w, pv) in models.items():
            if tv is None:
                continue
            a = acc[b].setdefault(name, [0.0, 0.0, set()])
            a[0] += wt * (tv - obs_t) ** 2
            a[1] += wt
            a[2].add(v)
    return {b: _skill_factors({n: (a[0] / a[1], len(a[2])) for n, a in d.items() if a[1] > 0},
                              MODEL_SOFT, MODEL_SHRINK_HOURS) for b, d in acc.items()}


def reblend(models, factors, lead):
    """The blend's temperature with each model's weight times its learned multiplier."""
    num = den = 0.0
    for name, (tv, w, pv) in models.items():
        if tv is None or w is None:
            continue
        x = w * factor_at(factors, name, lead)
        num += x * tv
        den += x
    return num / den if den > 0 else None


def models_score(factors, rows):
    r = l = 0.0
    k = 0
    for issued, v, lead, err, share, pop, wet, models, obs_t, *_ in rows:
        if err is None or not models or lead < 1 or lead > 120:
            continue
        t = reblend(models, factors, lead)
        if t is None:
            continue
        r += abs(err)
        l += abs(t - obs_t)
        k += 1
    return r, l, k


def fit_rain_models(ps, cutoff):
    """Rain-call weight multipliers {name: f} from each model's wet/dry calls (lead <= 48 h)."""
    acc = {}
    for issued, v, lead, err, share, pop, wet, models, *_ in ps:
        if not models or wet is None or v >= cutoff or lead > 48:
            continue
        wt = decay(cutoff - v)
        for name, (tv, w, pv) in models.items():
            if pv is None:
                continue
            a = acc.setdefault(name, [0.0, 0.0, set()])
            a[0] += wt * ((1 if pv >= WET_MM else 0) - wet) ** 2
            a[1] += wt
            a[2].add(v)
    return _skill_factors({n: (a[0] / a[1], len(a[2])) for n, a in acc.items() if a[1] > 0},
                          RAIN_MODEL_SOFT, RAIN_MODEL_SHRINK_HOURS)


def weighted_share(models, factors):
    """Share of models calling rain, each counted by its learned multiplier (ModelBlend.learnedWetShare)."""
    num = den = 0.0
    n = 0
    for name, (tv, w, pv) in models.items():
        if pv is None:
            continue
        f = factors.get(name, 1.0)
        num += f * (1 if pv >= WET_MM else 0)
        den += f
        n += 1
    return round(num / den, 3) if n >= 3 and den > 0 else None


def rain_models_score(factors, rows):
    r = l = 0.0
    k = 0
    for issued, v, lead, err, share, pop, wet, models, *_ in rows:
        if wet is None or pop is None or not models or lead > 48:
            continue
        p0 = _app_pop(share, pop)
        p1 = _app_pop(weighted_share(models, factors), pop)
        if p0 is None or p1 is None:
            continue
        r += (p0 - wet) ** 2
        l += (p1 - wet) ** 2
        k += 1
    return r, l, k


def with_models(ps, temp_factors, rain_factors):
    """The pairs as the app will see them once the learned model weights are in: the temperature
    error and the share of models calling rain recomputed with the multipliers."""
    out = []
    for p in ps:
        issued, v, lead, err, share, pop, wet, models, obs_t, cloud, wind = p
        if models:
            if temp_factors and obs_t is not None:
                t = reblend(models, temp_factors, lead)
                if t is not None:
                    err = t - obs_t
            if rain_factors:
                s = weighted_share(models, rain_factors)
                if s is not None:
                    share = s
        out.append((issued, v, lead, err, share, pop, wet, models, obs_t, cloud, wind))
    return out


# ---------------------------------------------------------------- calm, clear hours
def is_calm(cloud, wind):
    """ModelBlend.isCalm: clear sky and light wind at the hour (None when not known)."""
    if cloud is None or wind is None:
        return None
    return cloud < CALM_CLOUD and wind < CALM_WIND


def fit_temperature_regimes(ps, cutoff):
    """(single 8-bin set, calm set, other set): biases fitted on all hours, on calm hours only and on
    the rest, each from hours whose regime is known."""
    single = fit_temperature(ps, cutoff)
    calm = fit_temperature([p for p in ps if is_calm(p[9], p[10]) is True], cutoff)
    other = fit_temperature([p for p in ps if is_calm(p[9], p[10]) is False], cutoff)
    return single, calm, other


def regime_score(fit, rows):
    """Error with the single set (as 'raw') against the calm/other sets, on hours whose regime is known."""
    single, calm, other = fit
    r = l = 0.0
    k = 0
    for issued, v, lead, err, share, pop, wet, models, obs_t, cloud, wind in rows:
        c = is_calm(cloud, wind)
        if err is None or c is None or lead < 6 or lead > 120:
            continue
        r += abs(err - bias_at(single, v))
        l += abs(err - bias_at(calm if c else other, v))
        k += 1
    return r, l, k


# KHAN_LEARN_NEIGHBOURS_V1: a cell whose own data can't prove a temperature correction (Milton's
# pinned cell, 25 Dec 2026: 1% better while the four cells around it were 4-7% better) may fit its
# bias on its own pairs plus the cells next to it. It still has to beat the raw forecast by GAIN on
# its OWN held-out hours, so nothing is switched on that this spot's truth doesn't back.
NEIGHBOUR_CELLS = 1          # cells each way (0.1° ~ 11 km)


def neighbour_pairs(cell, now):
    a, b = (int(x) for x in cell.split(","))
    since = now - KEEP_DAYS * 86400
    out, used = [], []
    for da in range(-NEIGHBOUR_CELLS, NEIGHBOUR_CELLS + 1):
        for db in range(-NEIGHBOUR_CELLS, NEIGHBOUR_CELLS + 1):
            if da == 0 and db == 0:
                continue
            key = f"{a + da}_{b + db}"
            fp, op = os.path.join(DATA, "fc", key + ".jsonl"), os.path.join(DATA, "obs", key + ".jsonl")
            if not (os.path.exists(fp) and os.path.exists(op)):
                continue
            ps = pairs(read_jsonl(fp, since), read_jsonl(op, since))
            if ps:
                out += ps
                used.append(f"{a + da},{b + db}")
    return out, used


def learn(cell, now):
    key = cell.replace(",", "_")
    since = now - KEEP_DAYS * 86400
    fcs = read_jsonl(path("fc", key + ".jsonl"), since)
    obs = read_jsonl(path("obs", key + ".jsonl"), since)
    ps = pairs(fcs, obs)
    days = len({int(r["t"] // 86400) for r in obs if r["temp"] is not None or r["wet"] is not None})
    # Monitoring & automatic rollback: if a previously active correction now degrades
    # held-out accuracy (or is within an active rollback cooldown), keep it disabled and log it.
    prev = load(path("learned", key + ".json"), None) or {}
    prev_mon = prev.get("monitoring") or {}
    cooldowns = dict(prev_mon.get("cooldowns") or {})
    # Prune expired cooldowns
    cooldowns = {k: v for k, v in cooldowns.items() if v > int(now)}
    rolled_back = []

    def _record_rollback(kind, reason, raw_val, lrn_val):
        cooldowns[kind] = int(now) + ROLLBACK_COOLDOWN_S
        rolled_back.append(kind)
        append_jsonl(path("rollbacks.jsonl"), {
            "t": int(now), "cell": cell, "kind": kind,
            "reason": reason, "raw": raw_val, "learned": lrn_val,
        })

    # Each model's track record first: the bias and the chance multiplier below are then measured on
    # the blend the app will show.
    m_raw, m_lrn, m_n, m_days = check(ps, now, fit_models, models_score)
    m_fac = fit_models(ps, now)
    m_ok = days >= MIN_DAYS and m_days >= 7 and m_n > 0 and m_lrn <= GAIN * m_raw
    rm_raw, rm_lrn, rm_n, rm_days = check(ps, now, fit_rain_models, rain_models_score)
    rm_fac = fit_rain_models(ps, now)
    rm_wet = sum(1 for p in ps if p[0] >= now - CHECK_DAYS * 86400 and p[6] == 1 and p[2] <= 48 and p[7])
    rm_ok = days >= MIN_DAYS and rm_days >= 7 and rm_n > 0 and rm_wet >= 10 and rm_lrn <= GAIN * rm_raw
    # KHAN_LEARNER_ROLLBACK_MODELS_V1: the model weights roll back too, and before the bias and the
    # chance multiplier are measured, so those are fitted on the blend the app will show.
    prev_models = prev.get("models") or {}
    if prev_models.get("enabled") and m_n > 0 and m_raw > 0 and m_lrn > ROLLBACK_RATIO * m_raw:
        _record_rollback("models", "held_out_degradation", round(m_raw / m_n, 3), round(m_lrn / m_n, 3))
    if prev_models.get("rain_enabled") and rm_n > 0 and rm_raw > 0 and rm_lrn > ROLLBACK_RATIO * rm_raw:
        _record_rollback("models_rain", "held_out_degradation", round(rm_raw / rm_n, 4), round(rm_lrn / rm_n, 4))
    m_ok = m_ok and "models" not in cooldowns
    rm_ok = rm_ok and "models_rain" not in cooldowns
    models_out = {
        "enabled": bool(m_ok), "short": m_fac["short"] if m_ok else {}, "long": m_fac["long"] if m_ok else {},
        "measured_short": m_fac["short"], "measured_long": m_fac["long"],
        "mae_raw": round(m_raw / m_n, 2) if m_n else None, "mae_learned": round(m_lrn / m_n, 2) if m_n else None,
        "checked_pairs": m_n, "checked_days": m_days,
        "rain_enabled": bool(rm_ok), "rain": rm_fac if rm_ok else {}, "measured_rain": rm_fac,
        "brier_raw": round(rm_raw / rm_n, 4) if rm_n else None,
        "brier_learned": round(rm_lrn / rm_n, 4) if rm_n else None,
    }
    if m_ok or rm_ok:
        ps = with_models(ps, m_fac if m_ok else None, rm_fac if rm_ok else None)
    srcs = [r["temp_src"] for r in obs[-72:] if r["temp_src"]]
    wsrcs = [r["wet_src"] for r in obs[-72:] if r["wet_src"]]
    out = {"cell": cell, "updated": int(now), "days": days, "status": "learning",
           "temperature": {"enabled": False}, "rain": {"enabled": False}}

    t_raw, t_lrn, t_n, t_days = check(ps, now, fit_temperature, temp_score)
    bins = fit_temperature(ps, now)
    t_ok = days >= MIN_DAYS and t_days >= 7 and t_n > 0 and t_lrn <= GAIN * t_raw
    borrowed = []
    if not t_ok and days >= MIN_DAYS:
        nps, used = neighbour_pairs(cell, now)
        if nps:
            pooled = lambda p, cutoff: fit_temperature(p + nps, cutoff)   # noqa: E731
            p_raw, p_lrn, p_n, p_days = check(ps, now, pooled, temp_score)
            if p_days >= 7 and p_n > 0 and p_lrn <= GAIN * p_raw:
                t_raw, t_lrn, t_n, t_days = p_raw, p_lrn, p_n, p_days
                bins = pooled(ps, now)
                t_ok, borrowed = True, used
    out["temperature"] = {
        "enabled": bool(t_ok), "bias_3h": bins if t_ok else [0.0] * 8, "measured_bias_3h": bins,
        "borrowed_from": borrowed,
        "mae_raw": round(t_raw / t_n, 2) if t_n else None, "mae_learned": round(t_lrn / t_n, 2) if t_n else None,
        "checked_pairs": t_n, "checked_days": t_days,
        "truth": max(set(srcs), key=srcs.count) if srcs else None,
    }
    # Calm, clear hours get their own set only on top of a proven single set, and only if it beats it.
    c_single, c_lrn, c_n, c_days = check(ps, now, fit_temperature_regimes, regime_score)
    _, calm_bins, other_bins = fit_temperature_regimes(ps, now)
    calm_checked = sum(1 for p in ps if p[0] >= now - CHECK_DAYS * 86400 and p[3] is not None
                       and 6 <= p[2] <= 120 and is_calm(p[9], p[10]) is True)
    c_ok = (t_ok and c_days >= 7 and c_n > 0 and calm_checked >= MIN_CALM_CHECKED
            and c_lrn <= GAIN * c_single)
    out["temperature"].update({
        "calm_enabled": bool(c_ok), "bias_3h_calm": calm_bins if c_ok else None,
        "bias_3h_other": other_bins if c_ok else None,
        "measured_bias_3h_calm": calm_bins, "measured_bias_3h_other": other_bins,
        "mae_single": round(c_single / c_n, 2) if c_n else None,
        "mae_calm_split": round(c_lrn / c_n, 2) if c_n else None, "calm_checked_hours": calm_checked,
    })
    r_raw, r_lrn, r_n, r_days = check(ps, now, fit_rain, rain_score)
    factor = fit_rain(ps, now)
    wet_checked = sum(1 for p in ps if p[0] >= now - CHECK_DAYS * 86400 and p[6] == 1 and p[2] <= 48)
    r_ok = days >= MIN_DAYS and r_days >= 7 and r_n > 0 and wet_checked >= 10 and r_lrn <= GAIN * r_raw
    wet_obs = [r for r in obs if r["wet"] == 1]
    missed = [p for p in ps if p[6] == 1 and p[2] <= 12 and (p[4] or 0) < 0.34 and (p[5] or 0) < 0.3]
    near = [p for p in ps if p[6] == 1 and p[2] <= 12]
    out["rain"] = {
        "enabled": bool(r_ok), "pop_factor": factor if r_ok else 1.0, "measured_pop_factor": factor,
        "brier_raw": round(r_raw / r_n, 4) if r_n else None, "brier_learned": round(r_lrn / r_n, 4) if r_n else None,
        "checked_pairs": r_n, "checked_days": r_days, "wet_hours": len(wet_obs),
        "hours_with_truth": sum(1 for r in obs if r["wet"] is not None),
        "missed_light_share": round(len(missed) / len(near), 3) if near else None,
        "timing": timing(ps, now),
        "nowcast_scorecard": nowcast_scorecard(ps, now),
        "truth": max(set(wsrcs), key=wsrcs.count) if wsrcs else None,
    }
    out["models"] = models_out
    # KHAN_REPORT_RECHECK_V1: "that's wrong" reports here, each checked again on the relay
    # (reports.py, recheck.py). The ones that count are already in the hours' rain truth above.
    try:
        import reports
        out["reports"] = reports.miss_summary(*cell_centre(cell), since, now)
    except Exception:
        out["reports"] = None
    if t_ok or r_ok or m_ok or rm_ok:
        out["status"] = "correcting"
    elif days >= MIN_DAYS:
        out["status"] = "no proven gain"

    if prev.get("temperature", {}).get("enabled") and t_n > 0 and t_raw > 0 and t_lrn > ROLLBACK_RATIO * t_raw:
        _record_rollback("temperature", "held_out_degradation", round(t_raw / t_n, 3), round(t_lrn / t_n, 3))
    if prev.get("rain", {}).get("enabled") and r_n > 0 and r_raw > 0 and r_lrn > ROLLBACK_RATIO * r_raw:
        _record_rollback("rain", "held_out_degradation", round(r_raw / r_n, 4), round(r_lrn / r_n, 4))

    if "temperature" in cooldowns:
        out["temperature"]["enabled"] = False
        out["temperature"]["bias_3h"] = [0.0] * 8
        out["temperature"]["calm_enabled"] = False
        out["temperature"]["bias_3h_calm"] = None
        out["temperature"]["bias_3h_other"] = None
    if "rain" in cooldowns:
        out["rain"]["enabled"] = False
        out["rain"]["pop_factor"] = 1.0

    # Recompute status after any cooldown/rollback enforcement
    if (out["temperature"]["enabled"] or out["rain"]["enabled"]
            or out["models"].get("enabled") or out["models"].get("rain_enabled")):
        out["status"] = "correcting"
    elif cooldowns:
        out["status"] = "rolled back"
    elif days >= MIN_DAYS:
        out["status"] = "no proven gain"

    out["monitoring"] = {
        "health": "degraded" if cooldowns else "healthy",
        "cooldowns": cooldowns,
        "rolled_back_now": rolled_back,
    }
    save(path("learned", key + ".json"), out)
    return out


def rollback_cell(cell, reason="manual", now=None):
    """Immediately disable all active corrections for `cell` and start a cooldown."""
    now = now or time.time()
    key = cell.replace(",", "_")
    learned_path = path("learned", key + ".json")
    cur = load(learned_path, None)
    if cur is None:
        cur = {"cell": cell, "updated": int(now), "days": 0, "status": "rolled back",
               "temperature": {"enabled": False, "bias_3h": [0.0] * 8},
               "rain": {"enabled": False, "pop_factor": 1.0},
               "models": {"enabled": False, "short": {}, "long": {}, "rain_enabled": False, "rain": {}}}
    else:
        cur.setdefault("temperature", {})["enabled"] = False
        cur["temperature"]["bias_3h"] = [0.0] * 8
        cur["temperature"]["calm_enabled"] = False
        cur["temperature"]["bias_3h_calm"] = None
        cur["temperature"]["bias_3h_other"] = None
        cur.setdefault("rain", {})["enabled"] = False
        cur["rain"]["pop_factor"] = 1.0
        cur.setdefault("models", {}).update(enabled=False, short={}, long={}, rain_enabled=False, rain={})
        cur["status"] = "rolled back"
        cur["updated"] = int(now)

    until = int(now) + ROLLBACK_COOLDOWN_S
    cur["monitoring"] = {
        "health": "degraded",
        "cooldowns": {k: until for k in ROLLBACK_KINDS},
        "rolled_back_now": list(ROLLBACK_KINDS),
        "reason": reason,
    }
    save(learned_path, cur)
    append_jsonl(path("rollbacks.jsonl"), {
        "t": int(now), "cell": cell, "kind": "all", "reason": reason,
    })
    return cur


def health_report(now=None):
    """Summarize learner status, MAE/Brier gains, and rollbacks across all learned places."""
    now = now or time.time()
    learned_dir = path("learned")
    statuses = {}
    temp_gains, rain_gains, degraded = [], [], []
    if os.path.isdir(learned_dir):
        for fn in sorted(os.listdir(learned_dir)):
            if not fn.endswith(".json"):
                continue
            d = load(os.path.join(learned_dir, fn), {})
            st = d.get("status", "unknown")
            statuses[st] = statuses.get(st, 0) + 1
            t = d.get("temperature") or {}
            if t.get("enabled") and t.get("mae_raw") and t.get("mae_learned") is not None:
                temp_gains.append(round(t["mae_raw"] - t["mae_learned"], 3))
            r = d.get("rain") or {}
            if r.get("enabled") and r.get("brier_raw") and r.get("brier_learned") is not None:
                rain_gains.append(round(r["brier_raw"] - r["brier_learned"], 4))
            mon = d.get("monitoring") or {}
            if mon.get("health") == "degraded":
                degraded.append(d.get("cell", fn))
    recent_rollbacks = read_jsonl(path("rollbacks.jsonl"), now - 7 * 86400)
    return {
        "generated": int(now),
        "total_places": sum(statuses.values()),
        "statuses": statuses,
        "avg_temp_mae_gain_c": round(sum(temp_gains) / len(temp_gains), 3) if temp_gains else None,
        "avg_rain_brier_gain": round(sum(rain_gains) / len(rain_gains), 4) if rain_gains else None,
        "degraded_cells": degraded,
        "recent_rollbacks": recent_rollbacks[-20:],
    }


# ---------------------------------------------------------------- the hourly run
def run(now=None):
    now = now or time.time()
    hour_start = int(now // 3600) * 3600
    places = load(path("places.json"), {})
    active = [c for c, p in places.items()
              if p.get("pinned") or now - p.get("last_seen", 0) <= ACTIVE_DAYS * 86400]
    log(f"run: {len(active)} active places")
    if len(active) > MAX_PLACES:    # KHAN_LEARNER_PWS_V1: bounded, pinned first, then most recently opened
        active.sort(key=lambda c: (not places[c].get("pinned"), -places[c].get("last_seen", 0)))
        log(f"run: {len(active)} active places, learning the {MAX_PLACES} most recent")
        active = active[:MAX_PLACES]
    for cell in sorted(active):
        lat, lon = cell_centre(cell)
        key = cell.replace(",", "_")
        try:
            row = observe(lat, lon, hour_start, now)
            append_jsonl(path("obs", key + ".jsonl"), row)
            if (hour_start // 3600) % FC_EVERY_H == 0:
                append_jsonl(path("fc", key + ".jsonl"), forecast(lat, lon, now))
            res = learn(cell, now)
            nets_note = f" {row['temp_nets']}" if row.get("temp_nets") else ""   # KHAN_LEARNER_PWS_V1
            log(f"  {cell}: temp {row['temp']} ({row['temp_src']}{nets_note}), wet {row['wet']} ({row['wet_src']}); "
                f"{res['status']}, {res['days']} days")
        except Exception as e:
            log(f"  {cell}: failed {e!r}")
        if hour_start % 86400 == 0:
            trim_jsonl(path("obs", key + ".jsonl"), now - KEEP_DAYS * 86400)
            trim_jsonl(path("fc", key + ".jsonl"), now - (KEEP_DAYS + FC_DAYS) * 86400)
        time.sleep(0.4)
    if hour_start % 86400 == 0:
        try:
            import reports
            reports.trim(now)
        except Exception:
            pass


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "run"
    if cmd == "run":
        run()
    elif cmd == "show":
        print(json.dumps(lookup(float(sys.argv[2]), float(sys.argv[3]), register=False), indent=1))
    elif cmd == "add":
        print(json.dumps(lookup(float(sys.argv[2]), float(sys.argv[3]), register=True), indent=1))
    elif cmd == "pin":
        # KHAN_LEARN_PIN_V1
        lookup(float(sys.argv[2]), float(sys.argv[3]), register=True)
        places = load(path("places.json"), {})
        cell = cell_of(float(sys.argv[2]), float(sys.argv[3]))
        places[cell]["pinned"] = True
        if len(sys.argv) > 4:
            places[cell]["name"] = " ".join(sys.argv[4:])
        save(path("places.json"), places)
        print(cell, json.dumps(places[cell]))
    elif cmd == "status":
        print(json.dumps(health_report(), indent=1))
    elif cmd == "rollback":
        cell = cell_of(float(sys.argv[2]), float(sys.argv[3]))
        reason = " ".join(sys.argv[4:]) if len(sys.argv) > 4 else "manual"
        print(json.dumps(rollback_cell(cell, reason=reason), indent=1))
    else:
        sys.exit("usage: learner.py run | show LAT LON | add LAT LON | pin LAT LON [NAME] | status | rollback LAT LON [REASON]")
