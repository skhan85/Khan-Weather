#!/usr/bin/env python3
""""What's it doing now?" reports from the family's phones, kept on the relay (Saad's VPS).

The app's Now card has a button: Sunny, Cloudy, Drizzle, Raining, Snowing and so on. A report
corrects that phone's card at once, and the relay passes it on:

    POST   /v1/report   {"id", "kind", "t", "lat", "lon", "shown", "by"}
                                         -> {"ok": true} or {"ok": true, "recheck": "pending"}
    DELETE /v1/report   {"id"}                             -> {"ok": true}   (the app's Undo)
    GET    /v1/reports?lat=..&lon=..                       -> {"reports": [...]}  last hour, 15 km

so other phones and widgets nearby show it too, and learner.py takes them as the truth for rain
in that hour (a person outside beats a radar beam passing over drizzle).

"That's wrong" reports get a second look (KHAN_REPORT_RECHECK_V1). `shown` is what the Now card
said before the report and `by` an anonymous id the app makes once (stored here only as a short
hash). When the report disagrees with `shown`, recheck.py looks at fresh radar, stations and
models for the spot in the background and logs a labelled miss in rechecks.jsonl; GET /v1/reports
then carries each report's `check` (what the second look found), `counts` and `doubt`.

So that one wrong or playful tap can't sway everyone, each report has a weight:
  * a reporter's track record: (backed + 2) / (backed + contradicted + 3), so a new reporter starts
    at 0.67 and every check that backs or contradicts them moves it;
  * 1.0 when the second look backed this report, half the track record when it contradicted it;
  * one vote per reporter (thirty taps count once), and other reporters nearby who say the same add
    their own weight.
A report counts (for the learner's truth and on other phones) only at a weight of COUNTS or more,
so a lone report that radar, stations and models all contradict stays on the phone that made it
until someone else nearby says the same.

relay.py hands those three requests to `handle(method, path, query, body, client)`; anything
else returns None and the relay carries on as before. Standard library only. Reports live in
DATA_DIR/reports.jsonl (no IP addresses or device names are stored; coordinates are rounded to
about 100 m by the app).
"""
import hashlib, json, math, os, re, sys, threading, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import learner as L  # noqa: E402

KINDS = ("clear", "partlyCloudy", "cloudy", "fog", "drizzle", "rain", "heavyRain", "thunderstorm",
         "snow", "rainAndSnow", "freezingRain")
DRY = ("clear", "partlyCloudy", "cloudy", "fog")
SERVE_KM = 15          # the app applies reports within 8 km; a little more so it can decide
SERVE_S = 3600         # the app applies them for 45 minutes
TRUTH_KM = 7           # learner: a report this close to a place's cell centre counts there
KEEP_DAYS = 60
PER_CLIENT_HOUR = 30   # posts per hour from one address (a stuck button, or someone poking at it)
ID_RE = re.compile(r"^[A-Za-z0-9-]{8,64}$")
COUNTS = 0.6           # a report (with others nearby saying the same) counts from this weight
PRIOR = 2 / 3          # a reporter with no checked reports yet
AGREE_KM = 8           # other reports this close and recent back each other (the app's 8 km)
AGREE_S = 45 * 60
PENDING_S = 180        # a check not written after this long has failed; the report keeps its prior
TRUST_DAYS = 60
RECHECK_INLINE = False # tests: run the check before answering instead of in the background

_recent_posts = {}
_recent_deletes = {}
_reports_lock = threading.Lock()


def _file():
    return L.path("reports.jsonl")


def _checks_file():
    return L.path("rechecks.jsonl")


def _reporter(raw):
    """The app's anonymous id, kept only as a short hash."""
    raw = str(raw or "")
    return hashlib.sha256(raw.encode()).hexdigest()[:12] if ID_RE.match(raw) else None


def _rows(since):
    """Reports since `since`, newest last, with withdrawn ones removed."""
    rows = L.read_jsonl(_file(), since - 600)
    gone = {r["id"] for r in rows if r.get("deleted")}
    return [r for r in rows if not r.get("deleted") and r["id"] not in gone and r["t"] >= since]


def add(body, client="", now=None):
    now = now or time.time()
    try:
        rid, kind = str(body["id"]), str(body["kind"])
        lat, lon = float(body["lat"]), float(body["lon"])
        t = float(body.get("t", now))
    except (KeyError, TypeError, ValueError):
        return 400, {"error": "bad_report"}
    if not ID_RE.match(rid) or kind not in KINDS or not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180):
        return 400, {"error": "bad_report"}
    # A phone's clock can be off; a report is about now.
    if not math.isfinite(t) or abs(t - now) > 600:
        t = now
    shown = body.get("shown")
    shown = str(shown) if shown in KINDS else None
    by = _reporter(body.get("by"))
    with _reports_lock:
        if len(_recent_posts) > 500:
            for k in [k for k, ts in _recent_posts.items() if not any(now - x < 3600 for x in ts)]:
                del _recent_posts[k]
        hits = [x for x in _recent_posts.get(client, []) if now - x < 3600]
        if len(hits) >= PER_CLIENT_HOUR:
            return 429, {"error": "too_many_reports"}
        _recent_posts[client] = hits + [now]
        if any(r["id"] == rid for r in _rows(now - SERVE_S)):
            return 200, {"ok": True, "duplicate": True}
        row = {"id": rid, "kind": kind, "t": round(t), "lat": round(lat, 3), "lon": round(lon, 3)}
        if shown:
            row["shown"] = shown
        if by:
            row["by"] = by
        L.append_jsonl(_file(), row)
    if _start_check(row, now):
        return 200, {"ok": True, "recheck": "pending"}
    return 200, {"ok": True}


# ---------------------------------------------------------------- the second look (recheck.py)
def _start_check(row, now):
    try:
        import recheck
    except Exception:
        return False
    if recheck.miss_of(row["kind"], row.get("shown")) is None:
        return False

    def go():
        try:
            recheck.run(row, lambda r: _append_check(r), now if RECHECK_INLINE else None)
        except Exception as e:
            L.log("recheck failed", repr(e))
    if RECHECK_INLINE:
        go()
    else:
        threading.Thread(target=go, name="report-recheck", daemon=True).start()
    return True


def _append_check(r):
    with _reports_lock:
        L.append_jsonl(_checks_file(), r)


def _checks(since):
    """Newest check per report id since `since`."""
    out = {}
    for r in L.read_jsonl(_checks_file(), since):
        out[r["id"]] = r
    return out


def _withdrawn(since):
    return {r["id"] for r in L.read_jsonl(_file(), since) if r.get("deleted")}


def track_records(now=None):
    """{reporter: trust} from every rain or type check of a report they didn't take back."""
    now = now or time.time()
    since = now - TRUST_DAYS * 86400
    gone = _withdrawn(since)
    # One check per reporter per hour: ten taps in a row are one opinion, right or wrong.
    latest = {}
    for c in _checks(since).values():
        if not c.get("by") or c["id"] in gone or c.get("miss") == "sky" or c.get("busy"):
            continue
        latest[(c["by"], int(c["t"] // 3600))] = c
    tally = {}
    for c in latest.values():
        a, d = tally.get(c["by"], (0, 0))
        if c.get("verdict") == "backs_report":
            a += 1
        elif c.get("verdict") == "backs_forecast":
            d += 1
        tally[c["by"]] = (a, d)
    return {by: (a + 2) / (a + d + 3) for by, (a, d) in tally.items()}


def _base(r, trust):
    return trust.get(r.get("by"), PRIOR) if r.get("by") else PRIOR


def weight(r, checks, trust):
    """How much one report is believed on its own (see the top of this file)."""
    base = _base(r, trust)
    c = checks.get(r["id"])
    if not c or c.get("miss") == "sky":
        return base
    if c.get("verdict") == "backs_report":
        return 1.0
    if c.get("verdict") == "backs_forecast":
        return base * 0.5
    return base


def _voter(r):
    return r.get("by") or r["id"]


def _agreeing(weights):
    """Votes on one side, {voter: (weight, base)}. Two or more people saying the same thing is
    evidence of its own, so a second look that went against them no longer halves their vote."""
    if len(weights) >= 2:
        return sum(max(w, b) for w, b in weights.values())
    return sum(w for w, _ in weights.values())


def support(r, rows, checks, trust):
    """This report's weight plus one vote (the best) from each other reporter close by who said
    the same about rain: wet or dry."""
    wet = r["kind"] not in DRY
    votes = {_voter(r): (weight(r, checks, trust), _base(r, trust))}
    for o in rows:
        if _voter(o) == _voter(r) or (o["kind"] not in DRY) != wet:
            continue
        if abs(o["t"] - r["t"]) > AGREE_S or L.km(r["lat"], r["lon"], o["lat"], o["lon"]) > AGREE_KM:
            continue
        w = (weight(o, checks, trust), _base(o, trust))
        if w[0] > votes.get(_voter(o), (-1, 0))[0]:
            votes[_voter(o)] = w
    return _agreeing(votes)


def _check_out(r, checks, now):
    try:
        import recheck
        miss = recheck.miss_of(r["kind"], r.get("shown"))
    except Exception:
        miss = None
    c = checks.get(r["id"])
    if c:
        return {"miss": c.get("miss"), "verdict": c.get("verdict"),
                "backing": c.get("backing") or [], "against": c.get("against") or []}
    if miss and now - r["t"] < PENDING_S:
        return {"miss": miss, "verdict": "pending", "backing": [], "against": []}
    return None


def withdraw(body, client="", now=None):
    now = now or time.time()
    rid = str((body or {}).get("id", ""))
    if not ID_RE.match(rid):
        return 400, {"error": "bad_id"}
    with _reports_lock:
        if len(_recent_deletes) > 500:
            for k in [k for k, ts in _recent_deletes.items() if not any(now - x < 3600 for x in ts)]:
                del _recent_deletes[k]
        hits = [x for x in _recent_deletes.get(client, []) if now - x < 3600]
        if len(hits) >= PER_CLIENT_HOUR * 2:
            return 429, {"error": "too_many_reports"}
        _recent_deletes[client] = hits + [now]
        L.append_jsonl(_file(), {"id": rid, "deleted": True, "t": round(now)})
    return 200, {"ok": True}


def nearby(lat, lon, now=None):
    now = now or time.time()
    rows = _rows(now - SERVE_S)
    checks = _checks(now - SERVE_S - 600)
    trust = track_records(now)
    out = []
    for r in rows:
        if L.km(lat, lon, r["lat"], r["lon"]) > SERVE_KM:
            continue
        counts = support(r, rows, checks, trust) >= COUNTS
        item = dict(id=r["id"], kind=r["kind"], t=r["t"], lat=r["lat"], lon=r["lon"], counts=counts, doubt=not counts)
        c = _check_out(r, checks, now)
        if c:
            item["check"] = c
        out.append(item)
    return {"reports": out[-50:]}


def hour_truth(lat, lon, hour_start, now=None):
    """For learner.observe: (wet, source) from reports near the place in the hour before
    `hour_start` (+7 min, like the METARs), or None when nobody reported or the reports don't
    carry enough weight. Each reporter votes once: wet if they said wet at any point in the hour (it
    rained at some point), else dry, with their best report's weight. The hour is wet when the wet
    votes reach COUNTS and outweigh the dry ones 1.5 to 1; dry likewise, with wet votes under half."""
    now = now or time.time()
    rows = [r for r in _rows(hour_start - 3600)
            if r["t"] <= hour_start + 420 and L.km(lat, lon, r["lat"], r["lon"]) <= TRUTH_KM]
    if not rows:
        return None
    checks = _checks(hour_start - 3600 - 600)
    trust = track_records(now)
    votes = {}
    for r in rows:
        wet, w = r["kind"] not in DRY, weight(r, checks, trust)
        v = votes.get(_voter(r))
        if v is None or (wet and not v[0]) or (wet == v[0] and w > v[1]):
            votes[_voter(r)] = (wet, w, r)
    wet_w = _agreeing({k: (w, _base(r, trust)) for k, (wet, w, r) in votes.items() if wet})
    dry_w = _agreeing({k: (w, _base(r, trust)) for k, (wet, w, r) in votes.items() if not wet})
    backed = sorted({b for _, _, r in votes.values() for b in (checks.get(r["id"]) or {}).get("backing", [])
                     if (checks.get(r["id"]) or {}).get("verdict") == "backs_report"})

    def src(side):
        rs = [r for wet, _, r in votes.values() if wet == side]
        n = len(rs)
        s = f"{n} report{'s' if n > 1 else ''}: {max(rs, key=lambda r: r['t'])['kind']}"
        return s + (f", backed by {', '.join(backed[:2])}" if backed else "")
    if wet_w >= COUNTS and wet_w >= 1.5 * dry_w:
        return 1, src(True)
    if dry_w >= COUNTS and wet_w < 0.5 * dry_w:
        return 0, src(False)
    return None


def miss_summary(lat, lon, since, now=None):
    """For learner.learn: the checked misses near a place since `since`, by what was wrong."""
    gone = _withdrawn(since)
    out = {"misses": 0, "said_wet": 0, "said_dry": 0, "type": 0, "sky": 0,
           "backed": 0, "contradicted": 0, "unclear": 0}
    for c in _checks(since).values():
        if c["id"] in gone or c.get("busy") or L.km(lat, lon, c["lat"], c["lon"]) > TRUTH_KM:
            continue
        out["misses"] += 1
        if c.get("miss") == "rain":
            out["said_wet" if c.get("said") not in DRY else "said_dry"] += 1
        elif c.get("miss") in ("type", "sky"):
            out[c["miss"]] += 1
        out[{"backs_report": "backed", "backs_forecast": "contradicted"}.get(c.get("verdict"), "unclear")] += 1
    return out


def trim(now=None):
    now = now or time.time()
    L.trim_jsonl(_file(), now - KEEP_DAYS * 86400)
    L.trim_jsonl(_checks_file(), now - KEEP_DAYS * 86400)


def handle(method, path, query, body, client="", now=None):
    """relay.py's hook. `query` is a dict of lists (urllib.parse.parse_qs) or of strings; `body`
    the request body as bytes, str or an already-parsed dict. Returns (status, dict) or None."""
    path = path.split("?")[0].rstrip("/")
    if path not in ("/v1/report", "/v1/reports"):
        return None
    if isinstance(body, (bytes, bytearray)):
        body = body.decode("utf-8", "replace")
    if isinstance(body, str):
        try:
            body = json.loads(body) if body.strip() else {}
        except ValueError:
            return 400, {"error": "bad_json"}
    if path == "/v1/reports" and method == "GET":
        q = {k: (v[0] if isinstance(v, list) else v) for k, v in (query or {}).items()}
        try:
            lat, lon = float(q["lat"]), float(q["lon"])
            if not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180):
                raise ValueError
            return 200, nearby(lat, lon, now)
        except (KeyError, ValueError, TypeError):
            return 400, {"error": "lat_lon_required"}
    if path == "/v1/report" and method == "POST":
        return add(body or {}, client, now)
    if path == "/v1/report" and method == "DELETE":
        return withdraw(body, client, now)
    return 405, {"error": "method_not_allowed"}


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "near":
        print(json.dumps(nearby(float(sys.argv[2]), float(sys.argv[3])), indent=1))
    elif cmd == "trim":
        trim()
    else:
        sys.exit("usage: reports.py near LAT LON | trim")
