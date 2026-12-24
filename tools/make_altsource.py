#!/usr/bin/env python3
"""Writes an AltStore-format source (apps.json) for Khan Weather and the
KhanFliX (Nuvio) fork, from each repository's GitHub releases, so BariStore,
SideStore or AltStore can offer each new build as an update.

    python3 tools/make_altsource.py OUT.json [PREVIOUS.json]

PREVIOUS is the last published file: a download whose sha256 it already
lists is not fetched again. GITHUB_TOKEN (or GH_TOKEN) is used when set.

Version text: BariStore tells an update by the source's version text alone
(store.newer: strict semver first, else the numbers in it), and every build
of an app here shares one CFBundleShortVersionString, so each version gets
the build's own number at the end:
  Khan Weather  0.2.0 build 611          -> "0.2.0.611"
  KhanFliX      1.1.0-beta.10, published -> "1.1.0-beta.10.20261224021545"
                2026-12-24T02:15:45Z        (semver: a later build sorts after)
"""

import hashlib
import json
import os
import re
import sys
import urllib.request

API = "https://api.github.com"
KEEP = 3  # versions listed per app, newest first

APPS = [
    {
        "repo": "skhan85/Khan-Weather",
        "tag": re.compile(r"^build-(\d+)$"),
        "asset": re.compile(r"^KhanWeather-build-\d+\.ipa$"),
        "version_file": ("project.yml", re.compile(r'MARKETING_VERSION:\s*"?([0-9][^"\s]*)"?')),
        "app": {
            "name": "Khan Weather",
            "bundleIdentifier": "com.skhan85.KhanWeather",
            "developerName": "Saad Khan",
            "subtitle": "Accurate local weather, alerts and widgets.",
            "localizedDescription": "Blended forecast, current conditions from nearby stations, "
                                    "Environment Canada alerts and radar, and Home and Lock Screen widgets.",
            "iconURL": "https://raw.githubusercontent.com/skhan85/Khan-Weather/main/App/Assets.xcassets/"
                       "AppIcon.appiconset/AppIcon.png",
            "tintColor": "#2F80ED",
            "category": "utilities",
        },
        "min_os": "17.0",
    },
    {
        "repo": "skhan85/NuvioMobile",
        "tag": re.compile(r"^v(.+)-infuse\.[0-9a-f]+\.[0-9a-f]+$"),
        "asset": re.compile(r"^nuvio-.+-infuse-ios\.ipa$"),
        "app": {
            "name": "KhanFliX",
            "bundleIdentifier": "com.nuvio.media",
            "developerName": "Saad Khan (Nuvio fork)",
            "subtitle": "Nuvio Enhanced with the Infuse-style fork patches.",
            "localizedDescription": "Saad's KhanFliX build of NuvioMobile-Enhanced.",
            "iconURL": "https://raw.githubusercontent.com/skhan85/NuvioMobile/cmp-rewrite/branding/assets/"
                       "ios-icon-1024.png",
            "tintColor": "#E50914",
            "category": "entertainment",
        },
        "min_os": "16.1",
    },
]


def get(url, raw=False):
    req = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json",
                                               "User-Agent": "khan-weather-altsource"})
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token and url.startswith(API):
        req.add_header("Authorization", "Bearer " + token)
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read() if raw else json.load(r)


def sha256_of(url):
    h = hashlib.sha256()
    req = urllib.request.Request(url, headers={"User-Agent": "khan-weather-altsource"})
    with urllib.request.urlopen(req, timeout=600) as r:
        for piece in iter(lambda: r.read(1 << 20), b""):
            h.update(piece)
    return h.hexdigest()


def marketing_version(repo, ref, version_file):
    path, pattern = version_file
    import base64
    doc = get("%s/repos/%s/contents/%s?ref=%s" % (API, repo, path, ref))
    m = pattern.search(base64.b64decode(doc["content"]).decode("utf-8", "replace"))
    return m.group(1) if m else None


def versions_for(spec, known):
    out = []
    for rel in get("%s/repos/%s/releases?per_page=40" % (API, spec["repo"])):
        if rel.get("draft") or rel.get("prerelease"):
            continue
        m = spec["tag"].match(rel["tag_name"])
        asset = next((a for a in rel.get("assets", []) if spec["asset"].match(a["name"])), None)
        if not m or not asset:
            continue
        published = rel["published_at"]
        if "version_file" in spec:
            build = m.group(1)
            base = marketing_version(spec["repo"], rel["tag_name"], spec["version_file"]) or "0.0.0"
            version = "%s.%s" % (base, build)
        else:
            base = m.group(1)
            build = ""
            version = "%s.%s" % (base, re.sub(r"\D", "", published))
        url = asset["browser_download_url"]
        v = {"version": version, "date": published, "downloadURL": url, "size": asset["size"],
             "minOSVersion": spec["min_os"],
             "localizedDescription": (rel.get("name") or rel["tag_name"]) + "\n\n" + (rel.get("body") or "").strip()}
        if build:
            v["buildVersion"] = build
        v["sha256"] = known.get(url) or sha256_of(url)
        out.append(v)
        if len(out) >= KEEP:
            break
    out.sort(key=lambda v: v["date"], reverse=True)
    return out


def main():
    out_path = sys.argv[1]
    known = {}
    if len(sys.argv) > 2 and os.path.isfile(sys.argv[2]):
        try:
            with open(sys.argv[2]) as f:
                for a in json.load(f).get("apps", []):
                    for v in a.get("versions", []):
                        if v.get("downloadURL") and v.get("sha256"):
                            known[v["downloadURL"]] = v["sha256"]
        except ValueError:
            pass
    apps = []
    for spec in APPS:
        versions = versions_for(spec, known)
        if not versions:
            print("No releases found for %s" % spec["repo"], file=sys.stderr)
            continue
        app = dict(spec["app"], versions=versions)
        # Older AltStore readers use these flat fields.
        app.update(version=versions[0]["version"], versionDate=versions[0]["date"],
                   downloadURL=versions[0]["downloadURL"], size=versions[0]["size"])
        apps.append(app)
        print("%s: %s" % (app["name"], ", ".join(v["version"] for v in versions)))
    if not apps:
        sys.exit("No apps found; not writing an empty source.")
    source = {
        "name": "Khan Apps",
        "identifier": "io.github.skhan85.khan-apps",
        "subtitle": "Khan Weather and KhanFliX builds.",
        "description": "Each new GitHub release of Khan Weather and KhanFliX, updated automatically.",
        "website": "https://github.com/skhan85/Khan-Weather",
        "iconURL": APPS[0]["app"]["iconURL"],
        "tintColor": "#2F80ED",
        "featuredApps": [a["bundleIdentifier"] for a in apps],
        "apps": apps,
        "news": [],
    }
    with open(out_path, "w") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write("\n")


if __name__ == "__main__":
    main()
