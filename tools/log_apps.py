#!/usr/bin/env python3
"""Save, once each evening per place, what Khan Weather and other weather apps forecast, so
tools/score_apps.py can later check them all against the same weather stations.

Run every hour by .github/workflows/app-forecast-log.yml. A place is logged at the first run
after 5 pm its local time, once per local day, so every app is read at the same moment. If Khan
Weather's own forecast fails, the place is tried again the next hour, until 11 pm. Each
line of the log is one place on one evening:

  {"place": id, "date": local date, "fetched": unix,
   "sources": {name: {"rows": [{"date", "high", "low", "pop"}, ...]}}, "errors": {name: text}}

`rows` start with today. Today's low is tonight's low, as each app shows it. Sources:

- khan         the app's own pipeline (`swift run AppForecast`, Packages/WeatherCore), rows as
               every screen shows them (`displayDaily`), plus 60 hours of hourly temperatures
- google       Google's Weather API, days:lookup (GOOGLE_WEATHER_KEY). Google's days run 7 am to
               7 am, so a day's low is the night after it. One call per place per evening.
- accuweather  AccuWeather's daily forecast, only when ACCUWEATHER_KEY is set (the free tier
               ended in 2025; a trial or Starter plan key works). Two calls per place.

- twc          The Weather Channel's public 10-day page (weather.com, en-CA so °C), read
               for the forecast it carries. Its low is the night after the day.
- twn          The Weather Network's public 14-day page for the place's city.

Apple Weather (WeatherKit) needs a paid Apple Developer Program membership and isn't logged.
A page that can't be read is recorded as an error that says what the page held, so a change
in the site's layout shows up in the log instead of silently dropping the app.

  python3 log_apps.py <log.jsonl> [--force] [--only id,id] [--sources name,name]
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
    {"id": "milton", "name": "Milton, ON", "lat": 43.513, "lon": -79.882, "tz": "America/Toronto",
     "twn": "ca/ontario/milton"},
    {"id": "oakville", "name": "Oakville, ON", "lat": 43.467, "lon": -79.687, "tz": "America/Toronto",
     "twn": "ca/ontario/oakville"},
    {"id": "mississauga", "name": "Mississauga, ON", "lat": 43.589, "lon": -79.644, "tz": "America/Toronto",
     "twn": "ca/ontario/mississauga"},
    {"id": "hillsboro", "name": "Hillsboro, OR", "lat": 45.523, "lon": -122.990, "tz": "America/Los_Angeles",
     "twn": "us/oregon/hillsboro"},
    {"id": "north-plains", "name": "North Plains, OR", "lat": 45.597, "lon": -122.993, "tz": "America/Los_Angeles",
     "twn": "us/oregon/north-plains"},
    {"id": "altamonte-springs", "name": "Altamonte Springs, FL", "lat": 28.661, "lon": -81.366,
     "tz": "America/New_York", "twn": "us/florida/altamonte-springs"},
    {"id": "london", "name": "London, UK", "lat": 51.507, "lon": -0.128, "tz": "Europe/London",
     "twn": "gb/england/london"},
    {"id": "lahore", "name": "Lahore, PK", "lat": 31.520, "lon": 74.359, "tz": "Asia/Karachi",
     "twn": "pk/punjab/lahore"},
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


BROWSER = {"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                         "(KHTML, like Gecko) Version/18.0 Safari/605.1.15",
           "Accept": "text/html,application/xhtml+xml", "Accept-Language": "en-CA,en;q=0.9"}


def page(url):
    req = urllib.request.Request(url, headers=BROWSER)
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503, 504) and attempt < 2:
                time.sleep(5 * (attempt + 1))
                continue
            raise
        except urllib.error.URLError:
            if attempt < 2:
                time.sleep(5 * (attempt + 1))
                continue
            raise


def unescape(html):
    """Pages carry their data as JSON, often inside a JS string, so quotes come escaped."""
    return html.replace('\\"', '"').replace('\\u002F', '/').replace('\\/', '/')


def json_array(text, key, start=0):
    """The JSON array that follows "key": in text, or None."""
    m = re.compile(r'"%s"\s*:\s*\[' % re.escape(key)).search(text, start)
    if not m:
        return None, -1
    i, depth = m.end() - 1, 0
    for j in range(i, min(len(text), i + 20000)):
        c = text[j]
        if c == "[":
            depth += 1
        elif c == "]":
            depth -= 1
            if depth == 0:
                try:
                    return json.loads(text[i:j + 1]), m.start()
                except ValueError:
                    return None, m.start()
    return None, m.start()


def what_page_holds(html):
    """A short description of a page that couldn't be read, for the log. With PAGE_DEBUG set
    (the PR check), also prints where the page carries its forecast, to fix a changed layout."""
    if os.environ.get("PAGE_DEBUG"):
        text = unescape(html)
        if len(html) < 5000:
            print("PAGE", " ".join(html.split())[:2500], file=sys.stderr)
        for key in ("dailyForecast", "precipChance"):
            for m in list(re.finditer(key, text))[:2]:
                print("PAGE", key, " ".join(text[max(0, m.start() - 300):m.start() + 1500].split()), file=sys.stderr)
    marks = [m for m in ("__NEXT_DATA__", "__data", "self.__next_f", "calendarDayTemperatureMax",
                         "temperatureMax", "precipChance", "dailyForecast", "pop", "°", "captcha",
                         "Access Denied") if m in html]
    title = re.search(r"<title[^>]*>(.*?)</title>", html, re.S)
    return (f"{len(html)} bytes, title {title.group(1).strip()[:80]!r} " if title else f"{len(html)} bytes, ") + \
        "has " + (", ".join(marks) or "none of the expected markers")


def twc(place, _key=None):
    url = f"https://weather.com/en-CA/weather/tenday/l/{place['lat']:.3f},{place['lon']:.3f}"
    html = page(url)
    text = unescape(html)
    # The 15-day forecast the page renders from: day arrays, then day/night parts.
    anchor = re.search(r'"(?:calendarDayTemperatureMax|dayOfWeek)"\s*:\s*\[', text)
    days, at = json_array(text, "validTimeLocal", anchor.start() if anchor else 0)
    highs, _ = json_array(text, "temperatureMax", max(at, 0))
    lows, _ = json_array(text, "temperatureMin", max(at, 0))
    parts, _ = json_array(text, "precipChance", max(at, 0))
    if not (days and highs and lows):
        raise RuntimeError("couldn't find the forecast on the page: " + what_page_holds(html))
    metric = bool(re.search(r"units[=\"':\s]+m\b", text))
    if not metric and re.search(r"units[=\"':\s]+e\b", text):
        f2c = lambda v: None if v is None else (v - 32) * 5 / 9
        highs, lows = [f2c(v) for v in highs], [f2c(v) for v in lows]
    rows = []
    for i in range(min(DAYS, len(days), len(highs), len(lows))):
        pops = [parts[k] for k in (2 * i, 2 * i + 1) if parts and k < len(parts) and parts[k] is not None]
        rows.append({"date": str(days[i])[:10], "high": r1(highs[i]), "low": r1(lows[i]),
                     "pop": max(pops) if pops else None})
    return {"rows": rows, "url": url, "units": "m" if metric else "converted"}


def twn(place, _key=None):
    url = f"https://www.theweathernetwork.com/en/city/{place['twn']}/14-days"
    html = page(url)
    text = unescape(html)
    rows = twn_json(text) or twn_text(html)
    today = dt.datetime.now(ZoneInfo(place["tz"])).date()
    good = []
    for r in rows:
        d = r["date"] or ""
        m = re.match(r"(\d{4}-\d{2}-\d{2})", d)
        if m:
            r["date"] = m.group(1)
        else:
            try:
                md = dt.datetime.strptime(d, "%b %d").date()
            except ValueError:
                continue
            year = today.year + (1 if md.month < today.month - 6 else 0) - (1 if md.month > today.month + 6 else 0)
            r["date"] = md.replace(year=year).isoformat()
        if r["date"] >= today.isoformat() and r["date"] not in {g["date"] for g in good}:
            good.append(r)
    if not good:
        raise RuntimeError("couldn't find the forecast on the page: " + what_page_holds(html))
    return {"rows": good[:DAYS], "url": url}


def twn_json(text):
    """Daily periods carried as JSON: objects with a date, a high, a low and a POP."""
    rows = []
    for m in re.finditer(r'\{[^{}]{0,1500}\}', text):
        chunk = m.group(0)
        if not re.search(r'"(?:temperatureHigh|high|tempHigh|maxTemp)"', chunk, re.I):
            continue
        try:
            o = json.loads(chunk)
        except ValueError:
            continue
        low = {k.lower(): v for k, v in o.items()}
        hi = next((low[k] for k in ("temperaturehigh", "temphigh", "high", "maxtemp") if k in low), None)
        lo = next((low[k] for k in ("temperaturelow", "templow", "low", "mintemp") if k in low), None)
        pop = next((low[k] for k in ("pop", "popvalue", "precipprobability", "pop_percent") if k in low), None)
        day = next((low[k] for k in ("date", "localdate", "time", "datetime", "period") if k in low), None)
        num = lambda v: v if isinstance(v, (int, float)) else (v.get("value") if isinstance(v, dict) else None)
        if num(hi) is None and num(lo) is None:
            continue
        rows.append({"date": str(day)[:10] if day else None, "high": r1(num(hi)), "low": r1(num(lo)),
                     "pop": r1(num(pop))})
    return rows


def twn_text(html):
    """The forecast as the page prints it: a weekday and date, the high, the low and the POP."""
    words = re.sub(r"<[^>]+>", " ", html)
    words = " ".join(words.replace("&nbsp;", " ").replace("&#176;", "°").split())
    rows = []
    for m in re.finditer(r"(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\w*,? (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\w* "
                         r"(\d{1,2})\b(.{0,400}?)(?=(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\w*,? (?:Jan|Feb|Mar|Apr|May|Jun|"
                         r"Jul|Aug|Sep|Oct|Nov|Dec)|$)", words):
        temps = [int(t) for t in re.findall(r"(-?\d{1,2})\s*°", m.group(3))]
        pop = re.search(r"(\d{1,3})\s*%", m.group(3))
        if len(temps) >= 2:
            rows.append({"date": f"{m.group(1)} {m.group(2)}", "high": float(temps[0]), "low": float(temps[1]),
                         "pop": float(pop.group(1)) if pop else None})
    return rows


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
                              ("twc", twc, "page"), ("twn", twn, "page")):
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
