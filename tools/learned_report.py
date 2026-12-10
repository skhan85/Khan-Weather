"""Print what the relay's learner has proven for each pinned family place."""
import json, urllib.request
PLACES = [("Milton", 43.52, -79.88), ("Oakville", 43.45, -79.69), ("Mississauga", 43.59, -79.64),
          ("Hillsboro", 45.52, -122.99), ("North Plains", 45.60, -123.00),
          ("Altamonte Springs", 28.66, -81.37), ("London", 51.51, -0.13), ("Lahore", 31.55, 74.34)]
for name, lat, lon in PLACES:
    u = f"https://weather-relay.khanofmilton.ca/v1/learned?lat={lat:.2f}&lon={lon:.2f}"
    try:
        with urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "khan-weather-report"}), timeout=30) as r:
            d = json.load(r)
    except Exception as e:
        print(name, "ERROR", e); continue
    t, rn = d.get("temperature", {}), d.get("rain", {})
    print(f"{name}: status={d.get('status')} days={d.get('days')}")
    print(f"  temp enabled={t.get('enabled')} mae_raw={t.get('mae_raw')} mae_learned={t.get('mae_learned')} checked_days={t.get('checked_days')} truth={t.get('truth')} bias={t.get('bias_3h')} measured={t.get('measured_bias_3h')}")
    print(f"  rain enabled={rn.get('enabled')} factor={rn.get('pop_factor')} measured={rn.get('measured_pop_factor')} brier_raw={rn.get('brier_raw')} brier_learned={rn.get('brier_learned')} wet_hours={rn.get('wet_hours')} truth={rn.get('truth')} timing={rn.get('timing')}")
