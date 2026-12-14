#!/usr/bin/env python3
"""Offline checks of "that's wrong" reports: the relay's second look (recheck.py) and how much each
report counts (reports.py). No network: the second look's evidence is made up here.

    python3 tools/learn/test_reports.py
"""
import os, shutil, sys, tempfile

os.environ["LEARN_DATA_DIR"] = tempfile.mkdtemp()
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import learner as L  # noqa: E402
import recheck as C  # noqa: E402
import reports as R  # noqa: E402

R.RECHECK_INLINE = True
NOW = 1795000000 - 1795000000 % 3600 + 20 * 60    # 20 past an hour
MILTON = (43.513, -79.882)


def fresh():
    shutil.rmtree(L.DATA, ignore_errors=True)
    os.makedirs(L.DATA, exist_ok=True)
    C._cache.clear()


def evidence(radar=None, wet=(), dry=0, models=None, cloud=None, kinds=(), fog=()):
    return {"radar": radar, "radar_src": "radar" if radar is not None else None,
            "stations": {"wet": [dict(w, fresh=w.get("fresh", True)) for w in wet], "dry": dry,
                         "fog": list(fog), "kinds": list(kinds)},
            "models": None if models is None else {"wet": models, "n": 10, "cloud": cloud}}


def post(kind, shown=None, by="install-aaaa-1111", rid=None, t=None, at=MILTON, client="c1"):
    rid = rid or f"r-{kind}-{by}-{t or NOW}"[:60].replace("_", "-")
    body = {"id": rid, "kind": kind, "t": t or NOW, "lat": at[0], "lon": at[1]}
    if shown:
        body["shown"] = shown
    if by:
        body["by"] = by
    return rid, R.add(body, client, now=t or NOW)


def with_evidence(ev):
    C.gather = lambda lat, lon, now: ev    # noqa: E731


# ---------------------------------------------------------------- what counts as a miss
def test_miss_kinds():
    assert C.miss_of("rain", "cloudy") == "rain"
    assert C.miss_of("clear", "drizzle") == "rain"
    assert C.miss_of("snow", "rain") == "type"
    assert C.miss_of("rainAndSnow", "snow") is None      # mixed is next to both
    assert C.miss_of("drizzle", "rain") is None          # how hard, not whether
    assert C.miss_of("clear", "cloudy") == "sky"
    assert C.miss_of("clear", "partlyCloudy") is None    # next to each other
    assert C.miss_of("fog", "cloudy") == "sky"
    assert C.miss_of("rain", "rain") is None and C.miss_of("rain", None) is None


# ---------------------------------------------------------------- the second look's verdict
def test_rain_report_backed_by_radar():
    miss, v, backing, against = C.decide("rain", "cloudy", evidence(radar=0.6, models=0.4))
    assert (miss, v) == ("rain", "backs_report") and backing[0] == "radar", (v, backing, against)


def test_rain_report_contradicted_by_radar_stations_and_models():
    miss, v, backing, against = C.decide("rain", "clear", evidence(radar=0.0, dry=3, models=0.0))
    assert v == "backs_forecast" and not backing, (v, backing)
    assert set(against) == {"radar", "nearby stations", "the models"}


def test_drizzle_is_never_ruled_out_by_radar_alone():
    # Radar beams pass over drizzle: no echo and dry gauges can't speak against it.
    miss, v, backing, against = C.decide("drizzle", "cloudy", evidence(radar=0.0, dry=3, models=0.2))
    assert v == "unclear", (v, backing, against)
    miss, v, *_ = C.decide("drizzle", "cloudy", evidence(radar=0.0, dry=3, models=0.0))
    assert v == "unclear"
    miss, v, backing, _ = C.decide("drizzle", "cloudy", evidence(
        radar=0.0, wet=[{"name": "CYHM", "km": 12, "what": "-DZ"}], models=0.1))
    assert v == "backs_report" and backing == ["CYHM"]


def test_models_alone_dont_beat_a_dry_radar():
    miss, v, *_ = C.decide("rain", "cloudy", evidence(radar=0.0, models=0.8))
    assert v == "unclear"


def test_stopped_report_backed_by_dry_radar():
    miss, v, backing, _ = C.decide("cloudy", "rain", evidence(radar=0.0, dry=2, models=0.3))
    assert (miss, v) == ("rain", "backs_report") and "radar" in backing


def test_stopped_report_contradicted_by_echo_overhead():
    miss, v, _, against = C.decide("clear", "rain", evidence(radar=1.2, dry=0, models=0.7))
    assert v == "backs_forecast" and "radar" in against


def test_snow_not_rain_backed_by_airport():
    miss, v, backing, _ = C.decide("snow", "rain", evidence(
        radar=0.8, wet=[{"name": "CYYZ", "km": 20, "what": "-SN"}], kinds=["snow"]))
    assert (miss, v, backing) == ("type", "backs_report", ["CYYZ"])


def test_sunny_not_cloudy_from_model_cloud():
    assert C.decide("clear", "cloudy", evidence(models=0.0, cloud=10))[1] == "backs_report"
    assert C.decide("clear", "cloudy", evidence(models=0.0, cloud=95))[1] == "backs_forecast"
    assert C.decide("fog", "cloudy", evidence(models=0.0, cloud=95, fog=["CYHM"]))[1] == "backs_report"


# ---------------------------------------------------------------- the relay's side
def test_wrong_weather_report_is_checked_and_shown():
    fresh()
    with_evidence(evidence(radar=0.6, wet=[{"name": "Burlington Pier", "km": 14, "what": "gauge"}], models=0.3))
    rid, (st, body) = post("rain", shown="cloudy")
    assert st == 200 and body == {"ok": True, "recheck": "pending"}, body
    item = next(r for r in R.nearby(*MILTON, now=NOW + 30)["reports"] if r["id"] == rid)
    assert item["check"]["verdict"] == "backs_report", item
    assert item["check"]["backing"] == ["radar", "Burlington Pier"]
    assert item["counts"] and not item["doubt"]
    assert "by" not in item                                   # nobody else sees who reported
    rows = L.read_jsonl(L.path("rechecks.jsonl"), 0)
    assert rows[0]["miss"] == "rain" and rows[0]["said"] == "rain" and rows[0]["shown"] == "cloudy"
    assert rows[0]["by"] != "install-aaaa-1111" and len(rows[0]["by"]) == 12   # hashed
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW) == (1, "1 report: rain, backed by Burlington Pier, radar")


def test_report_matching_the_card_is_not_checked():
    fresh()
    with_evidence(evidence())
    rid, (st, body) = post("cloudy", shown="cloudy")
    assert body == {"ok": True}
    item = R.nearby(*MILTON, now=NOW + 5)["reports"][0]
    assert "check" not in item and item["counts"]


def test_old_app_reports_still_count_alone():
    # Phones without the update send no `shown` or `by`: one fresh report still sets the hour.
    fresh()
    R.add({"id": "old-report-0001", "kind": "drizzle", "t": NOW, "lat": MILTON[0], "lon": MILTON[1]}, "c9", now=NOW)
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW) == (1, "1 report: drizzle")
    assert R.nearby(*MILTON, now=NOW)["reports"][0]["counts"]


def test_lone_contradicted_report_stays_off_other_phones_and_out_of_the_learner():
    fresh()
    with_evidence(evidence(radar=0.0, dry=3, models=0.0))
    rid, _ = post("thunderstorm", shown="clear")
    item = R.nearby(*MILTON, now=NOW + 30)["reports"][0]
    assert item["check"]["verdict"] == "backs_forecast" and item["doubt"], item
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW) is None


def test_spam_taps_count_once():
    fresh()
    with_evidence(evidence(radar=0.0, dry=3, models=0.0))
    for k in range(10):
        post("heavyRain", shown="clear", rid=f"spam-report-{k:04d}", t=NOW - 600 + k * 30)
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW) is None
    # A separate person nearby saying the same lifts both.
    post("rain", shown="clear", by="install-bbbb-2222", rid="second-person-0001")
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW)[0] == 1
    assert all(r["counts"] for r in R.nearby(*MILTON, now=NOW + 60)["reports"])


def test_track_record_follows_the_reporter():
    fresh()
    with_evidence(evidence(radar=0.0, dry=3, models=0.0))
    for k in range(3):     # three reports that the radar, stations and models all contradicted
        post("rain", shown="clear", rid=f"miss-report-{k:04d}", t=NOW - 3 * 86400 + k * 3600)
    trust = R.track_records(NOW)
    assert abs(list(trust.values())[0] - 2 / 6) < 1e-9, trust
    # Their next report agrees with the card (no check), and says dry: on its own it carries 0.33.
    with_evidence(evidence())
    post("clear", shown="clear", rid="later-report-0001")
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW) is None
    # Someone with a clean record is believed at once.
    post("clear", shown="clear", by="install-cccc-3333", rid="clean-report-0001")
    assert R.hour_truth(*MILTON, NOW - NOW % 3600 + 3600, now=NOW)[0] == 0


def test_undo_takes_the_miss_back():
    fresh()
    with_evidence(evidence(radar=0.0, dry=3, models=0.0))
    rid, _ = post("rain", shown="clear", t=NOW - 86400)
    R.withdraw({"id": rid}, "c1", now=NOW - 86400 + 60)
    assert R.track_records(NOW) == {}
    assert R.miss_summary(*MILTON, NOW - 2 * 86400, NOW)["misses"] == 0


def test_busy_relay_skips_the_look_but_keeps_the_report():
    fresh()
    with_evidence(evidence(radar=2.0))
    held = [C._running.acquire(blocking=False) for _ in range(C.MAX_RUNNING)]
    try:
        rid, _ = post("rain", shown="clear")
    finally:
        for ok in held:
            if ok:
                C._running.release()
    item = R.nearby(*MILTON, now=NOW + 5)["reports"][0]
    assert item["check"]["verdict"] == "unclear" and item["counts"]
    assert R.track_records(NOW) == {}


def test_bad_fields_are_ignored_not_trusted():
    fresh()
    with_evidence(evidence(radar=2.0))
    st, body = R.add({"id": "weird-report-01", "kind": "rain", "lat": MILTON[0], "lon": MILTON[1],
                      "shown": "lava", "by": "x"}, "c1", now=NOW)
    assert st == 200 and body == {"ok": True}        # no valid `shown`: nothing to check
    row = L.read_jsonl(L.path("reports.jsonl"), 0)[0]
    assert "shown" not in row and "by" not in row


def test_learner_summary_counts_checked_misses():
    fresh()
    with_evidence(evidence(radar=0.7, models=0.6))
    post("rain", shown="cloudy", rid="sum-report-0001", t=NOW - 7200)
    with_evidence(evidence(radar=0.0, dry=2, models=0.1))
    post("clear", shown="drizzle", by="install-dddd-4444", rid="sum-report-0002", t=NOW - 3600)
    s = R.miss_summary(*MILTON, NOW - 86400, NOW)
    assert s == {"misses": 2, "said_wet": 1, "said_dry": 1, "type": 0, "sky": 0,
                 "backed": 2, "contradicted": 0, "unclear": 0}, s
    out = L.learn(L.cell_of(*MILTON), NOW)
    assert out["reports"]["misses"] == 2, out["reports"]


def test_http_hook_passes_shown_and_by():
    fresh()
    with_evidence(evidence(radar=0.9))
    st, body = R.handle("POST", "/v1/report", {}, b'{"id":"hook-report-0001","kind":"rain","lat":43.513,'
                        b'"lon":-79.882,"shown":"partlyCloudy","by":"install-eeee-5555"}', "c1", now=NOW)
    assert st == 200 and body["recheck"] == "pending"
    st, body = R.handle("GET", "/v1/reports", {"lat": ["43.51"], "lon": ["-79.88"]}, b"", "c1", now=NOW + 20)
    assert body["reports"][0]["check"]["verdict"] == "backs_report"


def test_frame_times_are_on_the_six_minute_grid():
    for t in C._frame_times(NOW):
        assert int(t[14:16]) % 6 == 0, t


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
