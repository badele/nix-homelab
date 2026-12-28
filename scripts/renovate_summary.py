#!/usr/bin/env python3
"""Summary of a local Renovate dry run (just renovate-check).

Usage: LOG_FORMAT=json LOG_LEVEL=debug renovate --platform=local
       --dry-run=lookup > LOG; renovate_summary.py LOG MIN_AGE_DAYS

- one line per dependency: file, name, current version, newer versions;
- for each newer version: its age, and whether Renovate would open the PR
  now (ready) or waits (minimumReleaseAge, or no publication date);
- the warnings and errors of the run.
"""

import json
import sys
from datetime import datetime, timezone

log_path, min_age = sys.argv[1], int(sys.argv[2])
now = datetime.now(timezone.utc)
deps, problems = [], []

with open(log_path) as f:
    for line in f:
        try:
            entry = json.loads(line)
        except json.JSONDecodeError:
            continue
        if entry.get("level", 0) >= 40:
            problems.append(entry.get("msg", ""))
        if entry.get("msg") == "packageFiles with updates":
            for manager in (entry.get("config") or {}).values():
                for package_file in manager:
                    for dep in package_file.get("deps") or []:
                        deps.append((package_file["packageFile"], dep))


def status(update):
    stamp = update.get("releaseTimestamp")
    if not stamp:
        return "no date, pending (tick it in the Dependency Dashboard)"
    age = (now - datetime.fromisoformat(stamp.replace("Z", "+00:00"))).days
    if age < min_age:
        return f"{age} days, pending ({min_age - age} more days)"
    return f"{age} days, ready"


up_to_date = []
for package_file, dep in deps:
    if dep.get("skipReason"):
        continue
    name, current = dep.get("depName"), dep.get("currentValue")
    updates = dep.get("updates") or []
    if not updates:
        up_to_date.append(f"{name} {current}")
        continue
    print(f"{name} {current}  ({package_file})")
    for update in updates:
        print(f"  → {update.get('newValue'):<12} {update.get('updateType', ''):<6} {status(update)}")

if up_to_date:
    print("up to date: " + ", ".join(up_to_date))
if not deps:
    print("no dependency found (renovate.json5, managerFilePatterns)")
for msg in dict.fromkeys(problems):
    print(f"renovate: {msg}", file=sys.stderr)
