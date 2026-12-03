#!/usr/bin/env python3
"""List the US airports that have NOAA LAMP / GFS MOS station forecasts, for the app's nearest-
station lookup (Packages/WeatherCore/mos-stations.json, shared with Android).

Takes every ASOS station in the lower 48 from the Iowa Environmental Mesonet's network lists and
keeps the ones IEM's MOS archive has a recent LAMP run for. Prints the table as JSON lines
between MOS-STATIONS-BEGIN/END (the runner's files can't be fetched from the sandbox) and writes
mos-stations.json; copy it to Packages/WeatherCore/ and run gen_mos_table.py.

  python3 gen_mos_stations.py
"""
import json, sys, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor

UA = {"User-Agent": "weather-verify/1.0"}
STATES = ("AL AZ AR CA CO CT DE FL GA ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY "
          "NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC").split()


def get(url):
    for i in range(3):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=40) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code in (404, 422):
                return None
        except Exception:
            pass
        time.sleep(3 * (i + 1))
    return None


def stations(st):
    d = get(f"https://mesonet.agron.iastate.edu/geojson/network/{st}_ASOS.geojson")
    out = []
    for f in (d or {}).get("features", []):
        p = f.get("properties", {})
        sid = p.get("sid") or f.get("id")
        lon, lat = f["geometry"]["coordinates"][:2]
        if sid and len(sid) == 3 and p.get("archive_end") in (None, ""):
            out.append(("K" + sid, round(lat, 3), round(lon, 3)))
    return out


def has_lamp(row):
    d = get(f"https://mesonet.agron.iastate.edu/api/1/mos.json?station={row[0]}&model=LAV")
    return row if d and d.get("data") else None


def main():
    with ThreadPoolExecutor(6) as pool:
        cands = [r for rows in pool.map(stations, STATES) for r in rows]
    print(f"{len(cands)} ASOS stations", file=sys.stderr)
    with ThreadPoolExecutor(6) as pool:
        keep = sorted(r for r in pool.map(has_lamp, cands) if r)
    print(f"{len(keep)} with LAMP", file=sys.stderr)
    with open("mos-stations.json", "w") as f:
        f.write('{"stations": [\n' + ',\n'.join(json.dumps(list(r)) for r in keep) + '\n]}\n')
    print("MOS-STATIONS-BEGIN")
    for r in keep:
        print(json.dumps(list(r)))
    print("MOS-STATIONS-END")


if __name__ == "__main__":
    main()
