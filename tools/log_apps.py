#!/usr/bin/env python3
"""Save, once each evening per place, what Khan Weather and other weather apps forecast, so
tools/score_apps.py can later check them all against the same weather stations.

Run by .github/workflows/app-forecast-log.yml: hourly, and after each run of the other log
workflows and builds, because GitHub runs the hourly schedule only now and then. A place is logged
at the first run after 5 pm its local time, once per local day, so every app is read at the same
moment. If Khan Weather's own forecast fails, the place is tried again at the next run, until 11 pm.
Each line of the log is one place on one evening:

  {"place": id, "date": local date, "fetched": unix,
   "sources": {name: {"rows": [{"date", "high", "low", "pop"}, ...]}}, "errors": {name: text}}

`rows` start with today. Today's low is tonight's low, as each app shows it. Sources:

- khan         the app's own pipeline (`swift run AppForecast`, Packages/WeatherCore), rows as
               every screen shows them (`displayDaily`), plus 60 hours of hourly temperatures
- google       Google's Weather API, days:lookup (GOOGLE_WEATHER_KEY). Google's days run 7 am to
               7 am, so a day's low is the night after it. One call per place per evening.
- accuweather  AccuWeather's daily forecast, only when ACCUWEATHER_KEY is set (the free tier
               ended in 2025; a trial or Starter plan key works). Two calls per place.

- twc          The Weather Channel's public 10-day page (weather.com, en-CA), opened in a
               headless browser (Playwright) because the page loads its forecast after opening.
               temperatureMax and temperatureMin as the page shows them; the low is the night
               after the day, and today's high is gone once the afternoon has passed.

Not logged: Apple Weather (WeatherKit needs a paid Apple Developer Program membership), and The
Weather Network, whose pages answer an automated reader with a check that it isn't a robot.

  python3 log_apps.py <log.jsonl> [--force] [--only id,id] [--sources name,name]
  python3 log_apps.py <log.jsonl> --check    # only say which places are due (due=true|false),
                                             # so a run with nothing to do skips the browser set-up
"""
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
# The family's places (tools/log_national.py): where Khan Weather is used.
PLACES = [
    {"id": "milton", "name": "Milton, ON", "lat": 43.513, "lon": -79.882, "tz": "America/Toronto"},
    {"id": "oakville", "name": "Oakville, ON", "lat": 43.467, "lon": -79.687, "tz": "America/Toronto"},
    {"id": "mississauga", "name": "Mississauga, ON", "lat": 43.589, "lon": -79.644, "tz": "America/Toronto"},
    {"id": "hillsboro", "name": "Hillsboro, OR", "lat": 45.523, "lon": -122.990, "tz": "America/Los_Angeles"},
    {"id": "north-plains", "name": "North Plains, OR", "lat": 45.597, "lon": -122.993, "tz": "America/Los_Angeles"},
    {"id": "altamonte-springs", "name": "Altamonte Springs, FL", "lat": 28.661, "lon": -81.366,
     "tz": "America/New_York"},
    {"id": "london", "name": "London, UK", "lat": 51.507, "lon": -0.128, "tz": "Europe/London"},
    {"id": "lahore", "name": "Lahore, PK", "lat": 31.520, "lon": 74.359, "tz": "Asia/Karachi"},
]
FROM_HOUR = 17          # local hour from which a place's evening snapshot is taken
DAYS = 3                # today, tomorrow, the day after


def get(url, headers=None, retries=2):
    req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-app-log", **(headers or {})})
    for attempt in range(retries + 1):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503, 504) and attempt < retries:
                time.sleep(3 * (attempt + 1))
                continue
            raise
        except urllib.error.URLError:
            if attempt < retries:
                time.sleep(3 * (attempt + 1))
                continue
            raise


def twc(place, _key=None):
    """The Weather Channel's 10-day page, opened in a headless browser. The page fills its table
    from a daily forecast it loads after opening; that forecast is read as the page receives it."""
    from playwright.sync_api import sync_playwright
    url = f"https://weather.com/en-CA/weather/tenday/l/{place['lat']:.3f},{place['lon']:.3f}"
    got = []

    def seen(resp):
        if "forecast/daily" in resp.url and resp.status == 200:
            try:
                d = resp.json()
            except Exception:
                return
            if isinstance(d, dict) and d.get("calendarDayTemperatureMax") is not None:
                got.append((resp.url, d))

    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        try:
            tab = browser.new_page(locale="en-CA", timezone_id=place["tz"])
            tab.on("response", seen)
            tab.goto(url, wait_until="domcontentloaded", timeout=60000)
            for _ in range(60):
                if got:
                    break
                tab.wait_for_timeout(500)
            title = tab.title()
        finally:
            browser.close()
    if not got:
        raise RuntimeError(f"the page ({title[:80]!r}) loaded no daily forecast")
    src, d = max(got, key=lambda g: len(g[1].get("validTimeLocal") or []))
    units = (re.search(r"[?&]units=(\w)", src) or [None, "m"])[1]
    conv = (lambda v: v) if units in ("m", "s", "h") else (lambda v: None if v is None else (v - 32) * 5 / 9)
    parts = ((d.get("daypart") or [{}])[0] or {}).get("precipChance") or []
    rows = []
    for i, day in enumerate((d.get("validTimeLocal") or [])[:DAYS]):
        pops = [parts[k] for k in (2 * i, 2 * i + 1) if k < len(parts) and parts[k] is not None]
        rows.append({"date": day[:10], "high": r1(conv(d["temperatureMax"][i])),
                     "low": r1(conv(d["temperatureMin"][i])), "pop": max(pops) if pops else None})
    return {"rows": rows, "units": units}


def r1(v):
    return None if v is None else round(float(v), 1)


def khan(places):
    """{id: source} from the app's own pipeline, one Swift run for all places."""
    args = [f"{p['id']}:{p['lat']}:{p['lon']}" for p in places]
    run = subprocess.run(["swift", "run", "--package-path",
                          os.path.join(HERE, "..", "Packages", "WeatherCore"), "AppForecast", *args],
                         capture_output=True, text=True, timeout=1500)
    out = {}
    for line in run.stdout.splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if d.get("error"):
            out[d["id"]] = {"error": d["error"]}
            continue
        out[d["id"]] = {
            "rows": [{"date": r["date"], "high": r1(r["high"]), "low": r1(r["low"]), "pop": r1(r.get("pop"))}
                     for r in d["rows"][:DAYS]],
            "hourly": [[int(h[0]), r1(h[1]), r1(h[2])] for h in d["hourly"]],
            "next_night_low": r1(d.get("nextNightLow")),
            "station": d.get("station"), "blended": d.get("blended"), "relay": d.get("relay")}
    if not out:
        raise RuntimeError(f"AppForecast printed nothing (exit {run.returncode}): {run.stderr[-400:]}")
    return out


def google(place, key):
    q = urllib.parse.urlencode({"key": key, "location.latitude": place["lat"],
                                "location.longitude": place["lon"], "days": DAYS, "pageSize": DAYS})
    d = get("https://weather.googleapis.com/v1/forecast/days:lookup?" + q)
    rows = []
    for day in d.get("forecastDays", [])[:DAYS]:
        dd = day.get("displayDate") or {}
        pops = [((day.get(part) or {}).get("precipitation") or {}).get("probability", {}).get("percent")
                for part in ("daytimeForecast", "nighttimeForecast")]
        pops = [p for p in pops if p is not None]
        rows.append({"date": f"{dd.get('year'):04d}-{dd.get('month'):02d}-{dd.get('day'):02d}",
                     "high": r1((day.get("maxTemperature") or {}).get("degrees")),
                     "low": r1((day.get("minTemperature") or {}).get("degrees")),
                     "pop": max(pops) if pops else None,
                     "pop_day": pops[0] if pops else None})
    return {"rows": rows}


def accuweather(place, key):
    auth = {"Authorization": f"Bearer {key}"}
    loc = get("https://dataservice.accuweather.com/locations/v1/cities/geoposition/search?" +
              urllib.parse.urlencode({"q": f"{place['lat']},{place['lon']}", "apikey": key}), auth)
    d = get(f"https://dataservice.accuweather.com/forecasts/v1/daily/5day/{loc['Key']}?" +
            urllib.parse.urlencode({"metric": "true", "details": "true", "apikey": key}), auth)
    rows = []
    for day in d.get("DailyForecasts", [])[:DAYS]:
        pops = [(day.get(part) or {}).get("PrecipitationProbability") for part in ("Day", "Night")]
        pops = [p for p in pops if p is not None]
        rows.append({"date": day["Date"][:10],
                     "high": r1(day["Temperature"]["Maximum"]["Value"]),
                     "low": r1(day["Temperature"]["Minimum"]["Value"]),
                     "pop": max(pops) if pops else None})
    return {"rows": rows, "location": loc.get("Key")}


def logged(path):
    done = set()
    if os.path.exists(path):
        with open(path) as f:
            for line in f:
                try:
                    d = json.loads(line)
                    done.add((d["place"], d["date"]))
                except (ValueError, KeyError):
                    pass
    return done


def scrub(msg, keys):
    for k in keys:
        if k:
            msg = msg.replace(k, "***")
    return msg[:400]


def main():
    path = sys.argv[1]
    force = "--force" in sys.argv
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    wanted = None
    if "--sources" in sys.argv:
        wanted = set(sys.argv[sys.argv.index("--sources") + 1].split(","))
    now = dt.datetime.now(dt.timezone.utc)
    done = logged(path)
    due = []
    for p in PLACES:
        local = now.astimezone(ZoneInfo(p["tz"]))
        if only and p["id"] not in only:
            continue
        if (force or local.hour >= FROM_HOUR) and (p["id"], local.date().isoformat()) not in done:
            due.append((p, local.date().isoformat(), local.hour))
    if "--check" in sys.argv:
        print("due:", ", ".join(p["id"] for p, _, _ in due) or "nothing")
        out = os.environ.get("GITHUB_OUTPUT")
        if out:
            with open(out, "a") as f:
                f.write(f"due={'true' if due else 'false'}\n")
        return
    if not due:
        print("nothing due")
        return
    print("due:", ", ".join(p["id"] for p, _, _ in due))
    gkey = (os.environ.get("GOOGLE_WEATHER_KEY") or "").strip()
    akey = (os.environ.get("ACCUWEATHER_KEY") or "").strip()
    keys = [gkey, akey]
    fetched = int(time.time())
    app, app_error = {}, None
    if wanted is None or "khan" in wanted:
        try:
            app = khan([p for p, _, _ in due])
        except Exception as e:
            app_error = scrub(str(e), keys)
    lines = []
    for p, day, hour in due:
        snap = {"place": p["id"], "date": day, "fetched": fetched, "sources": {}, "errors": {}}
        k = app.get(p["id"])
        if k and "rows" in k:
            snap["sources"]["khan"] = k
        elif wanted is None or "khan" in wanted:
            snap["errors"]["khan"] = (k or {}).get("error") or app_error or "no output"
        for name, fn, key in (("google", google, gkey), ("accuweather", accuweather, akey),
                              ("twc", twc, "page")):
            if wanted is not None and name not in wanted:
                continue
            if not key:
                snap["errors"][name] = "no API key"
                continue
            try:
                snap["sources"][name] = fn(p, key)
            except Exception as e:  # keep logging the others
                msg = str(e)
                if hasattr(e, "read"):
                    try:
                        msg += " " + " ".join(e.read().decode(errors="replace").split())[:300]
                    except Exception:
                        pass
                snap["errors"][name] = scrub(msg, keys)
        print(p["id"], day, "sources:", ",".join(snap["sources"]) or "none", "errors:", snap["errors"] or "none")
        # Without Khan Weather's own forecast the evening can't be compared: try again next hour,
        # and save what there is on the last run of the evening.
        if "khan" in snap["sources"] or force or hour >= 23:
            lines.append(json.dumps(snap, separators=(",", ":")))
    with open(path, "a") as f:
        for line in lines:
            f.write(line + "\n")


if __name__ == "__main__":
    main()
