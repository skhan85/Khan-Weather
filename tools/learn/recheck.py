#!/usr/bin/env python3
"""Checks a "that's wrong" report against fresh data, on the relay.

When someone taps Report and says something other than what the Now card showed (it said Cloudy
and it's raining, or it said Rain and it has stopped), reports.py starts `run()` in the background.
It looks again at that spot right now:

  * radar: the newest ECCC 1 km frames over the spot (Canada and the northern US), or the relay's
    own radar nowcast elsewhere (DWD in Germany);
  * stations: airport METARs within 25 km (rain, drizzle, snow or fog in their present weather)
    and rain gauges within 10 km (official) or 5 km (home stations);
  * models: a fresh Open-Meteo call for the region's models at this hour (how many have rain or
    snow falling, and their cloud cover).

and decides whether that evidence backs the report, backs what the app showed, or can't tell.
The result is written to rechecks.jsonl as a labelled miss ("rain", "sky" or "type"), which
reports.py uses to weigh reports (each reporter's track record) and learner.py reads for the hour's
truth and its per-place summary. Standard library only; every fetch is capped, and a check that
can't reach a source just has less evidence.
"""
import concurrent.futures, json, os, sys, threading, time, urllib.parse
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import learner as L  # noqa: E402

DRY = ("clear", "partlyCloudy", "cloudy", "fog")
# Families for "it's snow, not rain": a report in another family is a miss, mixed is next to both.
FAMILY = {"drizzle": "rain", "rain": "rain", "heavyRain": "rain", "thunderstorm": "rain",
          "snow": "snow", "rainAndSnow": "mixed", "freezingRain": "freezing"}
SKY = {"clear": 0, "partlyCloudy": 1, "cloudy": 2, "fog": 3}

ECHO = 0.2            # mm/h (cm/h of snow) of radar echo that counts as rain over the spot
DRIZZLE_ECHO = 0.05   # drizzle shows as the faintest echo, when it shows at all
RADAR_DRY = 0.05      # under this the radar sees nothing
STATION_KM = 15       # a station this close counts for "here"
METAR_KM = 25
GAUGE_KM = 10
HOME_GAUGE_KM = 5
MODEL_WET_MM = 0.1    # a model's hour counts as wet from here (drizzle is light)
MODELS_WET = 0.5      # share of models wet that counts as "most models"
MODELS_DRY = 0.2
CACHE_S = 180         # two reports from the same street share one look
MAX_RUNNING = 4       # rechecks at once; more wait for the next report
WET_CODES = ("DZ", "RA", "SN", "SG", "PL", "UP", "GR", "GS", "TS")

_cache = {}
_cache_lock = threading.Lock()
_running = threading.BoundedSemaphore(MAX_RUNNING)


# ---------------------------------------------------------------- what kind of miss
def miss_of(said, shown):
    """'rain' (wet against dry), 'type' (snow against rain), 'sky' (sunny against cloudy or fog),
    or None when the report says what the app showed, near enough to need no check."""
    if not said or not shown or said == shown:
        return None
    said_wet, shown_wet = said not in DRY, shown not in DRY
    if said_wet != shown_wet:
        return "rain"
    if said_wet:
        a, b = FAMILY.get(said), FAMILY.get(shown)
        return "type" if a and b and a != b and "mixed" not in (a, b) else None
    # Sunny and "some clouds" are next to each other; anything further apart is a miss.
    return "sky" if abs(SKY[said] - SKY[shown]) > 1 or "fog" in (said, shown) else None


# ---------------------------------------------------------------- looking again
def _frame_times(now, minutes=(12, 18)):
    """The newest ECCC radar frames that should be out: every 6 minutes, about 10 minutes late."""
    out = []
    for m in minutes:
        t = int((now - m * 60) // 360 * 360)
        out.append(datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:00Z"))
    return out


def radar_now(lat, lon, now):
    """(mm/h, source) over the spot now, or (None, None) when no radar answered."""
    if L.in_eccc_radar(lat, lon):
        try:
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
                futs = [pool.submit(L._radar_frame_layer, lat, lon, t, layer)
                        for t in _frame_times(now) for layer in ("RADAR_1KM_RRAI", "RADAR_1KM_RSNO")]
                vals = []
                for f in futs:
                    try:
                        vals.append(f.result(timeout=10))
                    except Exception:
                        pass
            if vals:
                return max(vals), "radar"
        except Exception:
            pass
        return None, None
    rate = L.relay_nowcast_rate(lat, lon, now)
    return (rate, "radar") if rate is not None else (None, None)


def models_now(lat, lon, now):
    """{wet: share of models with rain or snow this hour, n, cloud: mean cover %} or None."""
    try:
        reg = L.region_for(lat, lon)
        names = [m for m in reg["models"] if m in L.MODEL_IDS]
        ids = [L.MODEL_IDS[m] for m in names]
        q = {"latitude": f"{lat:.3f}", "longitude": f"{lon:.3f}", "timezone": "GMT", "forecast_days": 1,
             "past_days": 1, "hourly": "precipitation,cloud_cover", "models": ",".join(ids)}
        d = L.get_json("https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(q), timeout=10)
    except Exception:
        return None
    h = d.get("hourly") or {}
    hour = datetime.fromtimestamp(int(now // 3600) * 3600, timezone.utc).strftime("%Y-%m-%dT%H:00")
    try:
        k = (h.get("time") or []).index(hour)
    except ValueError:
        return None
    wet = n = 0
    clouds = []
    for mid in ids:
        p = (h.get(f"precipitation_{mid}") or [None] * (k + 1))[k]
        c = (h.get(f"cloud_cover_{mid}") or [None] * (k + 1))[k]
        if p is not None:
            n += 1
            wet += p >= MODEL_WET_MM
        if c is not None:
            clouds.append(c)
    if n < 3:
        return None
    return {"wet": round(wet / n, 2), "n": n,
            "cloud": round(sum(clouds) / len(clouds)) if clouds else None}


def stations_now(lat, lon, now):
    """What the stations say: wet ones (name, km, what), how many read dry, fog and snow seen."""
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        f_m = pool.submit(L.metars, lat, lon)
        f_s = pool.submit(L.swob, lat, lon, now)
        f_n = pool.submit(L.netatmo, lat, lon)
        mets = _safe(f_m)
        sws = _safe(f_s)
        nets = _safe(f_n)
    wet, dry, fog, kinds = [], 0, [], set()
    for m in mets:
        try:
            age = now - float(m["t"])
        except (TypeError, ValueError):
            continue
        if m["km"] > METAR_KM or age > 75 * 60:
            continue
        wx = m.get("wx") or ""
        if any(c in wx for c in WET_CODES):
            wet.append({"name": m["name"], "km": round(m["km"]), "what": wx, "fresh": age <= 40 * 60})
            kinds.add("freezing" if "FZ" in wx else "snow" if ("SN" in wx or "SG" in wx) else "rain")
        elif m["km"] <= STATION_KM and age <= 40 * 60:
            dry += 1
        if ("FG" in wx or "BR" in wx) and m["km"] <= STATION_KM:
            fog.append(m["name"])
    for g in sws:
        if g.get("rain1h") is None or g["km"] > GAUGE_KM or now - float(g.get("t") or 0) > 75 * 60:
            continue
        if g["rain1h"] >= L.WET_MM:
            wet.append({"name": g["name"], "km": round(g["km"]), "what": "gauge", "fresh": True})
        else:
            dry += 1
    homes = [x for x in nets if x.get("rain1h") is not None and x["km"] <= HOME_GAUGE_KM]
    if len(homes) >= 2:
        if sum(1 for x in homes if x["rain1h"] >= L.WET_MM) >= 2:
            wet.append({"name": "home rain gauges", "km": round(min(x["km"] for x in homes)), "what": "gauge",
                        "fresh": True})
        elif all(x["rain1h"] == 0 for x in homes):
            dry += 1
    wet.sort(key=lambda w: w["km"])
    return {"wet": wet, "dry": dry, "fog": fog, "kinds": sorted(kinds)}


def _safe(f):
    try:
        return f.result(timeout=20) or []
    except Exception:
        return []


def gather(lat, lon, now):
    """Everything the check looks at, shared for CACHE_S by reports from the same 1 km."""
    key = f"{lat:.2f},{lon:.2f}"
    with _cache_lock:
        hit = _cache.get(key)
        if hit and now - hit[0] < CACHE_S:
            return hit[1]
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        f_r = pool.submit(radar_now, lat, lon, now)
        f_s = pool.submit(stations_now, lat, lon, now)
        f_m = pool.submit(models_now, lat, lon, now)
        try:
            mmh, src = f_r.result(timeout=25)
        except Exception:
            mmh, src = None, None
        try:
            st = f_s.result(timeout=25)
        except Exception:
            st = {"wet": [], "dry": 0, "fog": [], "kinds": []}
        try:
            mod = f_m.result(timeout=25)
        except Exception:
            mod = None
    ev = {"radar": None if mmh is None else round(mmh, 2), "radar_src": src, "stations": st, "models": mod}
    with _cache_lock:
        if len(_cache) > 200:
            _cache.clear()
        _cache[key] = (now, ev)
    return ev


# ---------------------------------------------------------------- deciding
def decide(said, shown, ev):
    """(miss, verdict, backing, against). verdict is "backs_report", "backs_forecast" or "unclear";
    backing and against are short names of what said so ("radar", a station, "most models")."""
    miss = miss_of(said, shown)
    if miss is None:
        return None, None, [], []
    radar, st, mod = ev.get("radar"), ev.get("stations") or {}, ev.get("models")
    near_wet = [w for w in st.get("wet", []) if w["km"] <= STATION_KM]
    backing, against = [], []

    if miss == "rain" and said not in DRY:
        drizzle = said == "drizzle"
        if radar is not None and radar >= (DRIZZLE_ECHO if drizzle else ECHO):
            backing.append("radar")
        backing += [w["name"] for w in near_wet[:2]]
        if mod and mod["wet"] >= (0.3 if drizzle else MODELS_WET):
            backing.append("most models")
        # Drizzle slips past radar beams and gauges, so only a nearby station's eyes and the
        # models can speak against it.
        if not drizzle and radar is not None and radar < RADAR_DRY:
            against.append("radar")
        if not drizzle and not near_wet and st.get("dry", 0) >= 2:
            against.append("nearby stations")
        if mod and mod["wet"] < (0.1 if drizzle else MODELS_DRY):
            against.append("the models")
        only_models = backing == ["most models"]
        if backing and not (only_models and "radar" in against):
            verdict = "backs_report"
        elif not backing and not drizzle and len(against) >= 2:
            verdict = "backs_forecast"
        else:
            verdict = "unclear"
    elif miss == "rain":
        # It says rain; they say it has stopped (or never started).
        fresh_near = [w for w in near_wet if w.get("fresh") and w["what"] != "gauge"]
        if radar is not None and radar < RADAR_DRY:
            backing.append("radar")
        if not fresh_near and st.get("dry", 0) >= 1:
            backing.append("nearby stations")
        if mod and mod["wet"] < MODELS_DRY:
            backing.append("the models")
        if radar is not None and radar >= ECHO:
            against.append("radar")
        against += [w["name"] for w in fresh_near[:2]]
        if mod and mod["wet"] >= MODELS_WET:
            against.append("most models")
        hard_against = [a for a in against if a != "most models"]
        if backing and not hard_against and (len(backing) >= 2 or "radar" in backing):
            verdict = "backs_report"
        elif hard_against and "radar" not in backing:
            verdict = "backs_forecast"
        else:
            verdict = "unclear"
    elif miss == "type":
        kinds = set(st.get("kinds") or [])
        want, had = FAMILY.get(said), FAMILY.get(shown)
        names = [w["name"] for w in st.get("wet", [])[:2]]
        if want in kinds:
            backing += names
        if had in kinds and want not in kinds:
            against += names
        verdict = "backs_report" if backing else "backs_forecast" if against else "unclear"
    else:
        cloud = (mod or {}).get("cloud")
        def sky_of(c):
            return None if c is None else 0 if c < 30 else 1 if c < 70 else 2
        if said == "fog" or shown == "fog":
            if st.get("fog"):
                (backing if said == "fog" else against).append(st["fog"][0])
            elif st.get("dry", 0) >= 1:
                (against if said == "fog" else backing).append("nearby stations")
        elif sky_of(cloud) is not None:
            if sky_of(cloud) == SKY[said]:
                backing.append("the models' cloud")
            elif sky_of(cloud) == SKY[shown]:
                against.append("the models' cloud")
        verdict = "backs_report" if backing else "backs_forecast" if against else "unclear"
    return miss, verdict, backing[:3], against[:3]


def run(report, append, now=None):
    """Checks one report and writes the result with `append(row)`. Returns the row, or None when
    the report needs no check or too many are running."""
    now = now or time.time()
    said, shown = report.get("kind"), report.get("shown")
    if miss_of(said, shown) is None:
        return None
    if not _running.acquire(blocking=False):
        row = {"id": report["id"], "t": round(now), "lat": report["lat"], "lon": report["lon"],
               "by": report.get("by"), "said": said, "shown": shown, "miss": miss_of(said, shown),
               "verdict": "unclear", "backing": [], "against": [], "busy": True}
        append(row)
        return row
    try:
        ev = gather(report["lat"], report["lon"], now)
    finally:
        _running.release()
    miss, verdict, backing, against = decide(said, shown, ev)
    row = {"id": report["id"], "t": round(now), "lat": report["lat"], "lon": report["lon"],
           "by": report.get("by"), "said": said, "shown": shown, "miss": miss, "verdict": verdict,
           "backing": backing, "against": against, "radar": ev.get("radar"),
           "models": (ev.get("models") or {}).get("wet"), "cloud": (ev.get("models") or {}).get("cloud")}
    append(row)
    return row


if __name__ == "__main__":
    if len(sys.argv) >= 5:
        lat, lon = float(sys.argv[1]), float(sys.argv[2])
        ev = gather(lat, lon, time.time())
        print(json.dumps(ev, indent=1))
        print(decide(sys.argv[3], sys.argv[4], ev))
    else:
        sys.exit("usage: recheck.py LAT LON SAID SHOWN   (e.g. 43.51 -79.88 drizzle cloudy)")
