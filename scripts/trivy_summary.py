#!/usr/bin/env python3
"""Short summary of a trivy JSON report (just k8s-scan, without --detail).

Usage: trivy config|image --format json … | trivy_summary.py config|image

- config: one line per failed check (severity, ID, title, file);
- image: count by severity, and how many have a fixed version.
"""

import json
import sys
from collections import Counter

ORDER = ["CRITICAL", "HIGH", "MEDIUM", "LOW", "UNKNOWN"]

mode = sys.argv[1]
report = json.load(sys.stdin)
results = report.get("Results") or []

if mode == "config":
    failed = [
        (r["Target"], m)
        for r in results
        for m in r.get("Misconfigurations") or []
        if m.get("Status") == "FAIL"
    ]
    # same check failed on several objects of a file (RBAC rules…): one line, ×n
    lines = Counter((m["Severity"], m["ID"], m["Title"], target) for target, m in failed)
    for (severity, check, title, target), n in sorted(
        lines.items(), key=lambda kv: ORDER.index(kv[0][0])
    ):
        times = f" ×{n}" if n > 1 else ""
        print(f"  {severity:<8} {check:<9} {title}{times}  ({target})")
    if not failed:
        print("  no failed check")
else:
    vulns = [v for r in results for v in r.get("Vulnerabilities") or []]
    if not vulns:
        print("  no vulnerability")
    else:
        count = Counter(v["Severity"] for v in vulns)
        fixed = sum(1 for v in vulns if v.get("FixedVersion"))
        detail = ", ".join(f"{s}: {count[s]}" for s in ORDER if count[s])
        os_info = (report.get("Metadata") or {}).get("OS") or {}
        base = f", base {os_info.get('Family', '')} {os_info.get('Name', '')}" if os_info else ""
        print(f"  {len(vulns)} vulnerabilities ({detail}), {fixed} with a fix available{base}")
