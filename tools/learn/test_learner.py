#!/usr/bin/env python3
"""Offline checks of the learning maths (no network): python3 test_learner.py"""
import json, math, os, random, sys, tempfile

os.environ["LEARN_DATA_DIR"] = tempfile.mkdtemp()
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import learner as L  # noqa: E402

NOW = 1795000000 - 1795000000 % 86400 + 7 * 60   # 00:07 UTC


def synth(cell, bias_fn, days=30, pop_true=0.2, pop_fc=0.4, seed=1):
    rnd = random.Random(seed)
    key = cell.replace(",", "_")
    truth = {}
    for h in range(days * 24 + 1):
        t = NOW - days * 86400 + h * 3600 - 7 * 60
        truth[t] = (5 + 4 * math.sin(2 * math.pi * (t % 86400) / 86400) + rnd.gauss(0, 0.7),
                    1 if rnd.random() < pop_true else 0)
        L.append_jsonl(L.path("obs", key + ".jsonl"),
                       {"t": t, "temp": round(truth[t][0], 1), "temp_src": "station X 3 km",
                        "wet": truth[t][1], "wet_src": "radar"})
    for s in range(days * 8):
        issued = NOW - days * 86400 + s * 10800
        hours = {}
        for lead in range(1, 121):
            v = int(issued - issued % 3600 + lead * 3600)
            if v not in truth:
                continue
            temp = truth[v][0] + bias_fn(v) + rnd.gauss(0, 1.0)
            hours[str(v)] = [round(temp, 2), 0.3, pop_fc]
        L.append_jsonl(L.path("fc", key + ".jsonl"), {"t": issued, "region": "na_east", "hours": hours})


def test_warm_nights_are_learned_and_proven():
    cell = L.cell_of(43.51, -79.88)
    L.lookup(43.51, -79.88, now=NOW)
    night = lambda v: 1.5 if (v % 86400) // 3600 in range(3, 12) else 0.0   # noqa: E731
    synth(cell, night)
    out = L.learn(cell, NOW)
    t = out["temperature"]
    assert t["enabled"], t
    assert t["mae_learned"] < t["mae_raw"] * 0.97, t
    assert max(t["bias_3h"][1:4]) > 0.8, t["bias_3h"]      # 03-12 UTC (night in Ontario) warm
    assert abs(t["bias_3h"][6]) < 0.5, t["bias_3h"]        # afternoon about right
    r = out["rain"]
    assert r["enabled"], r                                 # chance 40% but rains 20% of hours
    assert 0.5 <= r["pop_factor"] < 0.75, r
    assert L.lookup(43.51, -79.88, register=False, now=NOW)["status"] == "correcting"


def test_no_bias_means_nothing_switched_on():
    cell = L.cell_of(51.5, -0.1)
    synth(cell, lambda v: 0.0, pop_true=0.3, pop_fc=0.3, seed=2)
    out = L.learn(cell, NOW)
    assert not out["temperature"]["enabled"], out["temperature"]
    assert out["temperature"]["bias_3h"] == [0.0] * 8
    assert not out["rain"]["enabled"], out["rain"]
    assert out["rain"]["pop_factor"] == 1.0


def test_too_little_history_waits():
    cell = L.cell_of(-33.9, 151.2)
    synth(cell, lambda v: 2.0, days=6, seed=3)
    out = L.learn(cell, NOW)
    assert out["status"] == "learning" and not out["temperature"]["enabled"], out


def test_bias_interpolation_matches_app():
    bins = [1.0, 0, 0, 0, -1.0, 0, 0, 0]
    assert abs(L.bias_at(bins, 1.5 * 3600) - 1.0) < 1e-9
    assert abs(L.bias_at(bins, 0) - 0.5) < 1e-9           # midnight between bin 7 and bin 0
    assert abs(L.bias_at(bins, 13.5 * 3600) + 1.0) < 1e-9


def test_unknown_place_says_learning():
    out = L.lookup(10.0, 10.0, register=False)
    assert out["status"] == "learning" and out["temperature"]["enabled"] is False


def test_in_canada_excludes_oregon():
    assert L.in_canada(43.52, -79.88)
    assert L.in_canada(49.28, -123.12)
    assert not L.in_canada(45.5, -123.0)
    assert L.in_eccc_radar(45.5, -123.0)
    assert L.in_eccc_radar(28.5, -81.5)


def test_observe_prefers_tight_pws_over_distant_airport_and_uses_neighbour_fallback():
    from unittest import mock
    now = NOW
    hr = int(now // 3600) * 3600
    mets_far_local = [{"name": "CYTZ", "km": 8.0, "lat": 43.63, "lon": -79.40, "t": hr, "temp": 5.0, "wx": ""}]
    nets_tight = [{"km": 1.5, "t": hr, "temp": 8.2}, {"km": 2.1, "t": hr, "temp": 8.4}, {"km": 3.0, "t": hr, "temp": 8.0}]
    with mock.patch.object(L, "metars", return_value=mets_far_local), \
         mock.patch.object(L, "swob", return_value=[]), \
         mock.patch.object(L, "relay_official", return_value=[]), \
         mock.patch.object(L, "netatmo", return_value=nets_tight), \
         mock.patch.object(L, "radar_mean_rate", return_value=0.0):
        row = L.observe(43.65, -79.45, hr, now)
    assert row["temp"] == 8.2 and "PWS" in row["temp_src"], row

    mets_neighbour = [{"name": "KMCO", "km": 18.0, "lat": 28.43, "lon": -81.31, "t": hr, "temp": 22.0, "wx": ""}]
    with mock.patch.object(L, "metars", return_value=mets_neighbour), \
         mock.patch.object(L, "swob", return_value=[]), \
         mock.patch.object(L, "relay_official", return_value=[]), \
         mock.patch.object(L, "netatmo", return_value=[]), \
         mock.patch.object(L, "radar_mean_rate", return_value=0.0), \
         mock.patch.object(L, "_neighbour_temp_shift", return_value=-0.8):
        row2 = L.observe(28.55, -81.40, hr, now)
    assert row2["temp"] == 21.2 and row2["temp_src"].startswith("neighbour KMCO"), row2


def test_relay_nowcast_rate_rejects_non_radar_forecast_and_lookup_preserves_disk_pins():
    from unittest import mock
    with mock.patch.object(L, "get_json", return_value={"source": "Xweather Minutely", "slots": [{"epoch": NOW, "precip_mmh": 0.4}]}):
        assert L.relay_nowcast_rate(51.5, -0.1, NOW) is None
    with mock.patch.object(L, "get_json", return_value={"source": "DWD Radar 1km", "slots": [{"epoch": NOW, "precip_mmh": 0.4}]}):
        assert L.relay_nowcast_rate(52.5, 13.4, NOW) == 0.4

    # External pin written directly to places.json must survive subsequent lookup() writes.
    L.lookup(43.51, -79.88, now=NOW - 1000)
    p_file = L.path("places.json")
    disk = L.load(p_file, {})
    cell = L.cell_of(43.51, -79.88)
    disk[cell]["pinned"] = True
    disk[cell]["name"] = "Milton"
    L.save(p_file, disk)
    L.lookup(43.51, -79.88, now=NOW + 1000)
    after = L.load(p_file, {})
    assert after[cell].get("pinned") is True and after[cell].get("name") == "Milton", after


def synth_models(cell, days=30, seed=5, calm_bias=0.0):
    """Truth plus three models: 'good' close to it, 'bad' 2.5° noisy, 'mid' in between; rain calls
    where 'good' is right 95% of hours and 'bad' guesses. Calm, clear hours run calm_bias warm."""
    rnd = random.Random(seed)
    key = cell.replace(",", "_")
    truth = {}
    for h in range(days * 24 + 1):
        t = NOW - days * 86400 + h * 3600 - 7 * 60
        wet = 1 if rnd.random() < 0.25 else 0
        truth[t] = (5 + 4 * math.sin(2 * math.pi * (t % 86400) / 86400) + rnd.gauss(0, 0.5), wet)
        L.append_jsonl(L.path("obs", key + ".jsonl"),
                       {"t": t, "temp": round(truth[t][0], 1), "temp_src": "station X 3 km",
                        "wet": wet, "wet_src": "radar"})
    for s in range(days * 8):
        issued = NOW - days * 86400 + s * 10800
        hours = {}
        for lead in range(1, 121):
            v = int(issued - issued % 3600 + lead * 3600)
            if v not in truth:
                continue
            tt, wet = truth[v]
            calm = (v // 3600) % 4 == 0           # a quarter of hours clear and calm
            shift = calm_bias if calm else 0.0
            good = tt + shift + rnd.gauss(0, 0.6)
            mid = tt + shift + rnd.gauss(0, 1.3)
            bad = tt + shift + rnd.gauss(0, 2.5)
            gw = wet if rnd.random() < 0.95 else 1 - wet
            bw = 1 if rnd.random() < 0.5 else 0
            mw = wet if rnd.random() < 0.8 else 1 - wet
            models = {"good": [round(good, 2), 0.33, 1.0 * gw], "mid": [round(mid, 2), 0.33, 1.0 * mw],
                      "bad": [round(bad, 2), 0.33, 1.0 * bw]}
            blend = (good + mid + bad) / 3
            share = round((gw + mw + bw) / 3, 2)
            hours[str(v)] = [round(blend, 2), share, 0.3, models, 10.0 if calm else 80.0, 5.0 if calm else 20.0]
        L.append_jsonl(L.path("fc", key + ".jsonl"), {"t": issued, "region": "na_east", "hours": hours})


def test_models_with_a_better_track_record_get_more_weight():
    cell = L.cell_of(44.0, -79.0)
    synth_models(cell)
    out = L.learn(cell, NOW)
    m = out["models"]
    assert m["enabled"], m
    assert m["short"]["good"] > 1.2 and m["short"]["bad"] < 0.8, m
    assert m["long"]["good"] > m["long"]["mid"] > m["long"]["bad"], m
    assert m["mae_learned"] < 0.97 * m["mae_raw"], m
    assert m["rain_enabled"], m
    assert m["rain"]["good"] > 1 > m["rain"]["bad"], m
    assert m["brier_learned"] < m["brier_raw"], m
    assert out["status"] == "correcting"


def test_calm_clear_hours_get_their_own_bias():
    cell = L.cell_of(44.5, -79.5)
    synth_models(cell, seed=6, calm_bias=2.0)
    t = L.learn(cell, NOW)["temperature"]
    assert t["enabled"], t
    assert t["calm_enabled"], t
    assert sum(t["bias_3h_calm"]) / 8 > 0.7, t["bias_3h_calm"]     # shrunk: fewer calm hours
    assert max(abs(x) for x in t["bias_3h_other"]) < 0.5, t["bias_3h_other"]
    assert t["mae_calm_split"] < t["mae_single"], t


def test_no_calm_difference_keeps_one_set():
    cell = L.cell_of(45.0, -80.0)
    synth_models(cell, seed=7, calm_bias=0.0)
    t = L.learn(cell, NOW)["temperature"]
    assert not t["calm_enabled"] and t["bias_3h_calm"] is None, t


def test_old_rows_without_models_learn_no_weights():
    cell = L.cell_of(43.51, -79.88)
    out = L.learn(cell, NOW)       # written by test_warm_nights_are_learned_and_proven (3-field rows)
    assert not out["models"]["enabled"] and out["models"]["short"] == {}, out["models"]
    assert not out["temperature"]["calm_enabled"]


def test_band_ramp_matches_app():
    assert L.band_share(6) == 1 and L.band_share(18) == 1 and L.band_share(30) == 0
    assert abs(L.band_share(24) - 0.5) < 1e-9
    f = {"short": {"a": 2.0}, "long": {"a": 1.0}}
    assert abs(L.factor_at(f, "a", 24) - 1.5) < 1e-9 and L.factor_at(f, "b", 3) == 1.0


def test_nowcast_scorecard_tracks_hits_misses_and_false_alarms():
    ps = [
        # (issued, v, lead, err, share, pop, wet, models, obs_t, cloud, wind)
        (NOW - 3600, NOW, 1, None, 0.8, 0.8, 1, None, None, None, None),  # hit
        (NOW - 3600, NOW, 2, None, 0.1, 0.1, 1, None, None, None, None),  # miss
        (NOW - 3600, NOW, 2, None, 0.7, 0.7, 0, None, None, None, None),  # false alarm
        (NOW - 3600, NOW, 1, None, 0.1, 0.1, 0, None, None, None, None),  # correct dry
        (NOW - 3600, NOW, 5, None, 0.9, 0.9, 0, None, None, None, None),  # lead > 2 ignored
    ]
    sc = L.nowcast_scorecard(ps, NOW)
    assert sc is not None and sc["checked"] == 4, sc
    assert sc["hits"] == 1 and sc["misses"] == 1 and sc["false_alarms"] == 1 and sc["correct_dry"] == 1, sc
    assert L.nowcast_scorecard([], NOW) is None


def test_quiet_cell_borrows_neighbours_only_when_its_own_hours_back_it():
    # A new cell (11 days) with a warm-night bias it can't yet prove alone; the cells around it,
    # with a month of data, have the same bias.
    warm = lambda v: 0.6 if (v % 86400) // 3600 in range(3, 12) else 0.0   # noqa: E731
    centre = "445,-789"
    synth(centre, warm, days=11, seed=90)
    for i, c in enumerate(["446,-789", "445,-788", "444,-790"]):
        synth(c, warm, days=30, seed=41 + i)
    t = L.learn(centre, NOW)["temperature"]
    assert t["enabled"] and len(t["borrowed_from"]) == 3, t
    assert t["mae_learned"] <= t["mae_raw"] * 0.97, t
    # A neighbour with a bias this cell doesn't share must not switch it on.
    synth("455,-779", lambda v: 0.0, days=14, seed=50)
    synth("456,-779", lambda v: -2.0, days=30, seed=51)
    t = L.learn("455,-779", NOW)["temperature"]
    assert not t["enabled"] and t["borrowed_from"] == [], t

# KHAN_LEARNER_PWS_V1
def test_all_networks_count_and_same_point_is_one_witness():
    from unittest import mock
    hr = int(NOW // 3600) * 3600
    relay = {"stations": [
        {"source": "netatmo", "lat": 43.500, "lon": -79.880, "temperature": 5.0, "observed": hr},
        {"source": "ambient", "lat": 43.505, "lon": -79.875, "temperature": 5.4, "observed": hr},
        {"source": "weatherxm", "lat": 43.510, "lon": -79.890, "temperature": 9.0, "observed": hr - 60, "rain_60min": 0.0},
        {"source": "weatherxm", "lat": 43.510, "lon": -79.890, "temperature": 3.0, "observed": hr, "rain_60min": 0.4},
        {"source": "netatmo", "lat": 43.495, "lon": -79.885, "rain_60min": 0.0, "temp_vetoed": True, "observed": hr},
    ]}
    with mock.patch.object(L, "get_json", return_value=relay):
        nets = L.pws_stations(43.5, -79.88)
    assert len(nets) == 4, nets                       # the two WeatherXM devices on one point became one
    wxm = [x for x in nets if x["src"] == "weatherxm"]
    assert len(wxm) == 1 and wxm[0]["temp"] == 6.0 and wxm[0]["t"] == hr and wxm[0]["rain1h"] == 0.2, wxm
    with mock.patch.object(L, "metars", return_value=[]), \
         mock.patch.object(L, "swob", return_value=[]), \
         mock.patch.object(L, "relay_official", return_value=[]), \
         mock.patch.object(L, "netatmo", return_value=nets), \
         mock.patch.object(L, "radar_mean_rate", return_value=0.0):
        row = L.observe(43.5, -79.88, hr, NOW)
    assert row["temp"] == 5.4 and row["temp_src"] == "3 PWS stations", row   # median of 5.0, 5.4, 6.0
    assert row["temp_nets"] == {"ambient": 1, "netatmo": 1, "weatherxm": 1}, row
    # Two home stations are still not enough, whatever the network.
    with mock.patch.object(L, "metars", return_value=[]), \
         mock.patch.object(L, "swob", return_value=[]), \
         mock.patch.object(L, "relay_official", return_value=[]), \
         mock.patch.object(L, "netatmo", return_value=nets[:2]), \
         mock.patch.object(L, "radar_mean_rate", return_value=0.0):
        row = L.observe(43.5, -79.88, hr, NOW)
    assert row["temp"] is None and "temp_nets" not in row, row


def test_run_is_bounded_pinned_first_then_most_recent():
    from unittest import mock
    p_file = L.path("places.json")
    saved = L.load(p_file, {})
    places = {f"{100 + i},{200 + i}": {"first_seen": NOW - 86400, "last_seen": NOW - i * 60} for i in range(L.MAX_PLACES + 10)}
    places["10,20"] = {"first_seen": NOW - 99 * 86400, "last_seen": NOW - 99 * 86400, "pinned": True}
    places["11,21"] = {"first_seen": NOW - 40 * 86400, "last_seen": NOW - 40 * 86400}   # not opened for 40 days
    L.save(p_file, places)
    seen = []
    row = {"t": 0, "temp": None, "temp_src": None, "wet": None, "wet_src": None}
    try:
        with mock.patch.object(L, "observe", side_effect=lambda la, lo, h, n: seen.append(L.cell_of(la, lo)) or dict(row)), \
             mock.patch.object(L, "forecast", return_value={"t": NOW, "hours": {}}), \
             mock.patch.object(L, "learn", return_value={"status": "learning", "days": 0}), \
             mock.patch.object(L, "append_jsonl"), mock.patch.object(L, "trim_jsonl"), \
             mock.patch.object(L.time, "sleep"):
            L.run(now=NOW + 3600 * 5 + 60)
    finally:
        L.save(p_file, saved)
    assert len(seen) == L.MAX_PLACES, len(seen)
    assert "10,20" in seen and "11,21" not in seen, seen
    assert "100,200" in seen and f"{100 + L.MAX_PLACES + 9},{200 + L.MAX_PLACES + 9}" not in seen

def test_rollback_on_degradation_and_health_report():
    cell = "435,-799"
    # First learn a real warm-night bias so temperature correction turns on.
    synth(cell, lambda v: 2.5 if (v % 86400) // 3600 in range(0, 9) else 0.0, days=25, seed=101)
    res1 = L.learn(cell, NOW)
    assert res1["temperature"]["enabled"], res1

    # Now manually roll back and verify cooldown keeps it disabled + health_report sees it.
    rb = L.rollback_cell(cell, reason="test_degradation", now=NOW)
    assert not rb["temperature"]["enabled"]
    assert rb["status"] == "rolled back"
    assert rb["monitoring"]["health"] == "degraded"

    # Re-running learn within cooldown must keep it disabled.
    res2 = L.learn(cell, NOW + 3600)
    assert not res2["temperature"]["enabled"], res2
    assert res2["monitoring"]["health"] == "degraded"

    rep = L.health_report(NOW + 3600)
    assert cell in rep["degraded_cells"], rep
    assert len(rep["recent_rollbacks"]) >= 1, rep


def _models_off(out):
    m = out["models"]
    return not m["enabled"] and not m["rain_enabled"] and not m["short"] and not m["long"] and not m["rain"]


def test_manual_rollback_turns_off_model_weights_until_the_cooldown_ends():
    cell = L.cell_of(46.0, -81.0)
    synth_models(cell, seed=8)
    m = L.learn(cell, NOW)["models"]
    assert m["enabled"] and m["rain_enabled"], m
    assert _models_off(L.rollback_cell(cell, reason="test", now=NOW))
    out = L.learn(cell, NOW + 3600)
    assert _models_off(out), out["models"]
    assert out["status"] == "rolled back", out["status"]
    later = L.learn(cell, NOW + L.ROLLBACK_COOLDOWN_S + 60)
    assert later["models"]["enabled"] and later["models"]["rain_enabled"], later["models"]
    assert later["monitoring"]["health"] == "healthy", later["monitoring"]


def test_degraded_model_weights_roll_back_by_themselves():
    cell = L.cell_of(46.5, -81.5)
    synth_models(cell, seed=9)
    assert L.learn(cell, NOW)["models"]["enabled"]
    real = L.check

    def worse(ps, now, fit, score):
        if fit in (L.fit_models, L.fit_rain_models):
            return 100.0, 110.0, 100, 10
        return real(ps, now, fit, score)
    L.check = worse
    try:
        out = L.learn(cell, NOW + 3600)
    finally:
        L.check = real
    assert _models_off(out), out["models"]
    assert set(out["monitoring"]["rolled_back_now"]) == {"models", "models_rain"}, out["monitoring"]
    kinds = {r["kind"] for r in L.read_jsonl(L.path("rollbacks.jsonl"), 0) if r["cell"] == cell}
    assert kinds == {"models", "models_rain"}, kinds
    assert _models_off(L.learn(cell, NOW + 7200))     # the cooldown holds though they'd pass again


def test_model_weights_alone_count_as_correcting():
    cell = L.cell_of(47.0, -82.0)
    synth_models(cell, seed=10)
    real = L.check

    def only_models(ps, now, fit, score):
        return real(ps, now, fit, score) if fit is L.fit_models else (100.0, 100.0, 100, 10)
    L.check = only_models
    try:
        out = L.learn(cell, NOW)
    finally:
        L.check = real
    assert out["models"]["enabled"] and not out["models"]["rain_enabled"], out["models"]
    assert not out["temperature"]["enabled"] and not out["rain"]["enabled"]
    assert out["status"] == "correcting", out["status"]


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
