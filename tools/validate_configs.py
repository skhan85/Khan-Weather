#!/usr/bin/env python3
"""Validate Khan Weather JSON configuration files.

Checks syntax, required keys, coordinate bounds, model names, weight sums, and
cross-platform parity test case structure. Exit code 0 means all checks passed.
"""
import json
import math
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

KNOWN_MODELS = {
    "blend", "bestMatch", "canada", "canadaHighRes", "us", "usHighRes",
    "europe", "uk", "germany", "europeAI", "usBlend", "europeHighRes",
    "france", "netherlands", "denmark", "norway", "japan", "swiss",
    "usAI", "china", "japanGlobal",
}

ICAO_RE = re.compile(r"^[A-Z0-9]{4}$")


def _is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def validate_blend_regions(data):
    errors = []
    if not isinstance(data, dict):
        return ["blend-regions.json root must be an object"]
    regions = data.get("regions")
    if not isinstance(regions, list) or not regions:
        errors.append("blend-regions.json: 'regions' must be a non-empty list")
        regions = []

    seen_ids = set()
    for idx, r in enumerate(regions):
        prefix = f"blend-regions.json regions[{idx}]"
        if not isinstance(r, dict):
            errors.append(f"{prefix}: must be an object")
            continue
        rid = r.get("id")
        if not isinstance(rid, str) or not rid:
            errors.append(f"{prefix}: missing non-empty 'id'")
        elif rid in seen_ids:
            errors.append(f"{prefix}: duplicate region id '{rid}'")
        else:
            seen_ids.add(rid)
        if not isinstance(r.get("name"), str) or not r["name"]:
            errors.append(f"{prefix} ({rid}): missing non-empty 'name'")
        boxes = r.get("boxes")
        if not isinstance(boxes, list) or not boxes:
            errors.append(f"{prefix} ({rid}): 'boxes' must be a non-empty list")
        else:
            for b_i, box in enumerate(boxes):
                if not isinstance(box, list) or len(box) != 4 or not all(_is_num(x) for x in box):
                    errors.append(f"{prefix} ({rid}) boxes[{b_i}]: must be [latMin, latMax, lonMin, lonMax]")
                    continue
                lat_min, lat_max, lon_min, lon_max = box
                if not (-90 <= lat_min < lat_max <= 90) or not (-180 <= lon_min < lon_max <= 180):
                    errors.append(f"{prefix} ({rid}) boxes[{b_i}]: invalid bounds {box}")
        models = r.get("models")
        if not isinstance(models, list) or not models:
            errors.append(f"{prefix} ({rid}): 'models' must be a non-empty list")
        else:
            unknown = [m for m in models if m not in KNOWN_MODELS]
            if unknown:
                errors.append(f"{prefix} ({rid}): unknown models {unknown}")
        by_day = r.get("byDay")
        if not isinstance(by_day, list) or not by_day:
            errors.append(f"{prefix} ({rid}): 'byDay' must be a non-empty list")
        else:
            for d_i, weights in enumerate(by_day):
                if not isinstance(weights, dict) or not weights:
                    errors.append(f"{prefix} ({rid}) byDay[{d_i}]: must be a non-empty object")
                    continue
                for m, w in weights.items():
                    if m not in KNOWN_MODELS:
                        errors.append(f"{prefix} ({rid}) byDay[{d_i}]: unknown model '{m}'")
                    if not _is_num(w) or w < 0 or w > 1:
                        errors.append(f"{prefix} ({rid}) byDay[{d_i}][{m}]: weight {w} out of [0, 1]")
                total = sum(v for v in weights.values() if _is_num(v))
                if not (0.98 <= total <= 1.02):
                    errors.append(f"{prefix} ({rid}) byDay[{d_i}]: weights sum to {total:.4f} (expected ~1.0)")

    glob = data.get("global")
    if not isinstance(glob, dict):
        errors.append("blend-regions.json: missing 'global' object")
    else:
        for d_i, weights in enumerate(glob.get("byDay") or []):
            if not isinstance(weights, dict) or not weights:
                errors.append(f"blend-regions.json global.byDay[{d_i}]: must be a non-empty object")
                continue
            total = sum(v for v in weights.values() if _is_num(v))
            if not (0.98 <= total <= 1.02):
                errors.append(f"blend-regions.json global.byDay[{d_i}]: weights sum to {total:.4f}")
    return errors


def validate_mos_stations(data):
    errors = []
    if not isinstance(data, dict) or not isinstance(data.get("stations"), list) or not data["stations"]:
        return ["mos-stations.json: 'stations' must be a non-empty list"]
    seen = set()
    for idx, row in enumerate(data["stations"]):
        if not isinstance(row, list) or len(row) != 3:
            errors.append(f"mos-stations.json stations[{idx}]: must be [ICAO, lat, lon]")
            continue
        icao, lat, lon = row
        if not isinstance(icao, str) or not ICAO_RE.match(icao):
            errors.append(f"mos-stations.json stations[{idx}]: invalid ICAO '{icao}'")
        elif icao in seen:
            errors.append(f"mos-stations.json stations[{idx}]: duplicate ICAO '{icao}'")
        else:
            seen.add(icao)
        if not _is_num(lat) or not (-90 <= lat <= 90) or not _is_num(lon) or not (-180 <= lon <= 180):
            errors.append(f"mos-stations.json stations[{idx}] ({icao}): invalid coords ({lat}, {lon})")
    return errors


def validate_parity_cases(data):
    errors = []
    if not isinstance(data, dict):
        return ["parity-cases.json: root must be an object"]
    required_sections = [
        "wmoCode", "environmentCanadaText", "feelsLike", "dewPoint",
        "detailScale", "outdoorWellbeing", "likelySpread", "likelySnow", "howWeDid",
    ]
    for sec in required_sections:
        if sec not in data or not isinstance(data[sec], list) or not data[sec]:
            errors.append(f"parity-cases.json: missing or empty section '{sec}'")
    return errors


def validate_all(root=ROOT):
    errors = []
    checks = [
        (os.path.join(root, "Packages/WeatherCore/blend-regions.json"), validate_blend_regions),
        (os.path.join(root, "Packages/WeatherCore/mos-stations.json"), validate_mos_stations),
        (os.path.join(root, "Packages/WeatherCore/parity-cases.json"), validate_parity_cases),
    ]
    for path, fn in checks:
        if not os.path.exists(path):
            errors.append(f"Missing required config: {os.path.relpath(path, root)}")
            continue
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except Exception as exc:
            errors.append(f"{os.path.relpath(path, root)}: invalid JSON ({exc})")
            continue
        errors.extend(fn(data))

    for extra in (
        "tools/neighbour-report.json",
        "tools/short-range-report.json",
        "tools/short-range-weights.json",
    ):
        p = os.path.join(root, extra)
        if os.path.exists(p):
            try:
                with open(p, encoding="utf-8") as f:
                    json.load(f)
            except Exception as exc:
                errors.append(f"{extra}: invalid JSON ({exc})")
    return errors


def main():
    errors = validate_all()
    if errors:
        for e in errors:
            print(f"ERROR: {e}", file=sys.stderr)
        return 1
    print("All JSON configuration files are valid.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
