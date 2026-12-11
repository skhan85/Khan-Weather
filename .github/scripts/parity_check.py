#!/usr/bin/env python3
"""Flags pull requests that change a feature on one platform only. See PARITY.md.

Usage: parity_check.py BASE_SHA HEAD_SHA
Env:   PR_BODY, PR_LABELS (comma-separated) from the workflow.
"""
import os
import re
import subprocess
import sys

IOS = ("App/", "Shared/", "Widget/", "Packages/WeatherCore/Sources/")
ANDROID = ("android/app/src/main/", "android/core/src/main/")
CHECKLIST = "PARITY.md"
SMALL = 20  # changed lines on one platform that pass with only a warning


def changed(base, head):
    out = subprocess.run(["git", "diff", "--numstat", f"{base}...{head}"],
                         check=True, capture_output=True, text=True).stdout
    files = {}
    for line in out.splitlines():
        added, removed, path = line.split("\t", 2)
        if " => " in path:  # renames: count the new path
            path = re.sub(r"\{(.*) => (.*)\}", r"\2", path).split(" => ")[-1]
        n = (int(added) if added.isdigit() else 0) + (int(removed) if removed.isdigit() else 0)
        files[path] = n
    return files


def checklist_paths():
    text = open(CHECKLIST, encoding="utf-8").read()
    return sorted({p for p in re.findall(r"`([^`\s]+)`", text) if "/" in p and "." in p.rsplit("/", 1)[-1]})


def main():
    base, head = sys.argv[1], sys.argv[2]
    errors, warnings = [], []

    missing = [p for p in checklist_paths() if not os.path.exists(p)]
    if missing:
        errors.append("PARITY.md lists files that no longer exist (update the table):\n  " + "\n  ".join(missing))

    files = changed(base, head)
    ios = {p: n for p, n in files.items() if p.startswith(IOS)}
    android = {p: n for p, n in files.items() if p.startswith(ANDROID)}
    skip = "[parity-skip]" in (os.environ.get("PR_BODY") or "") or \
        "parity-skip" in [l.strip() for l in (os.environ.get("PR_LABELS") or "").split(",")]

    one_sided = None
    if ios and not android:
        one_sided = ("iPhone", ios, "Android")
    elif android and not ios:
        one_sided = ("Android", android, "iPhone")

    if one_sided and CHECKLIST not in files and not skip:
        side, changes, other = one_sided
        lines = sum(changes.values())
        msg = (f"This pull request changes {side} feature code ({lines} lines in {len(changes)} files) "
               f"but nothing on {other}, and doesn't update {CHECKLIST}.\n"
               f"Make the same change on {other}, or add a row to {CHECKLIST} saying what's left, "
               f"or put [parity-skip] in the description if the change is {side}-only on purpose.\n  "
               + "\n  ".join(sorted(changes)))
        (warnings if lines <= SMALL else errors).append(msg)

    for w in warnings:
        print(f"::warning title=Parity::{w.splitlines()[0]}")
        print(w)
    for e in errors:
        print(f"::error title=Parity::{e.splitlines()[0]}")
        print(e)
    if not errors:
        print("Parity check passed.")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
