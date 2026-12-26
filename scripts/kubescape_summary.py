#!/usr/bin/env python3
"""Short summary of a kubescape JSON report (just k8s-kubescape, without --detail).

Usage: kubescape scan framework … --format json --output FILE; kubescape_summary.py FILE

- score of each framework;
- one line per failed control (severity, ID, name, failed objects).
"""

import json
import sys
from collections import defaultdict

ORDER = ["Critical", "High", "Medium", "Low", "Unknown"]

with open(sys.argv[1]) as f:
    report = json.load(f)
summary = report.get("summaryDetails") or {}

scores = ", ".join(
    f"{fw['name']} {fw['complianceScore']:.0f}%" for fw in summary.get("frameworks") or []
)
print(f"  score: {summary.get('complianceScore', 0):.0f}% ({scores})")

# resourceID: path=…/api=<group>/<version>/<namespace>/<Kind>/<name>
failed_on = defaultdict(list)
for result in report.get("results") or []:
    kind, name = result["resourceID"].split("/")[-2:]
    for control in result.get("controls") or []:
        if (control.get("status") or {}).get("status") == "failed":
            failed_on[control["controlID"]].append(f"{kind}/{name}")

controls = [
    c for c in (summary.get("controls") or {}).values() if c.get("status") == "failed"
]
for c in sorted(controls, key=lambda c: (ORDER.index(c.get("severity", "Unknown")), c["controlID"])):
    objects = ", ".join(sorted(set(failed_on.get(c["controlID"], []))))
    print(f"  {c['severity'].upper():<8} {c['controlID']:<7} {c['name']}  ({objects})")
if not controls:
    print("  no failed control")
