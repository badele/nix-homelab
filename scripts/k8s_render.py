#!/usr/bin/env python3
"""Render the manifests of a Flux app, as deployed, for scanners (trivy).

Usage: k8s_render.py APP OUTDIR

- APP: folder kubernetes/features/APP/ (an application) or
  kubernetes/infra/base/APP/ (a controller). The ${VAR} options of a feature
  stay as they are: the scanners do not need their values.
- Each HelmRelease is rendered with `helm template`, from its chart source
  (chartRef → OCIRepository, or chart.spec → HelmRepository, both read in
  kubernetes/infra/base/sources/) and its spec.values.
- The other manifests of the folder (namespace, NetworkPolicy…) are copied
  as is.
- Prints the container images found in the rendered manifests, one per line.
"""

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent / "kubernetes"
SOURCES = ROOT / "infra" / "base" / "sources"


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def load_all(path):
    with open(path) as f:
        return [d for d in yaml.safe_load_all(f) if d]


def sources():
    """kind/name → spec of the Flux chart sources."""
    found = {}
    for path in sorted(SOURCES.glob("*.yaml")):
        for doc in load_all(path):
            if doc.get("kind") in ("OCIRepository", "HelmRepository"):
                found[(doc["kind"], doc["metadata"]["name"])] = doc["spec"]
    return found


def chart_args(hr, srcs):
    """helm template arguments locating the chart of a HelmRelease."""
    spec = hr["spec"]
    if "chartRef" in spec:
        ref = spec["chartRef"]
        src = srcs.get((ref["kind"], ref["name"]))
        if src is None:
            die(f"{ref['kind']} {ref['name']} not found in {SOURCES}")
        tag = src.get("ref", {}).get("tag")
        if not tag:
            die(f"{ref['kind']} {ref['name']}: only ref.tag is supported")
        return [src["url"], "--version", tag]
    chart = spec["chart"]["spec"]
    ref = chart["sourceRef"]
    src = srcs.get((ref["kind"], ref["name"]))
    if src is None:
        die(f"{ref['kind']} {ref['name']} not found in {SOURCES}")
    if src["url"].startswith("oci://"):
        return [f"{src['url'].rstrip('/')}/{chart['chart']}", "--version", chart["version"]]
    return [chart["chart"], "--repo", src["url"], "--version", chart["version"]]


def images(docs):
    """Container images of the workloads (initContainers included)."""
    found = []
    for doc in docs:
        spec = doc.get("spec") or {}
        pod = spec.get("template", {}).get("spec") or spec.get("jobTemplate", {}).get(
            "spec", {}
        ).get("template", {}).get("spec") or {}
        for key in ("initContainers", "containers"):
            for container in pod.get(key) or []:
                if container.get("image") and container["image"] not in found:
                    found.append(container["image"])
    return found


def main():
    if len(sys.argv) != 3:
        die("usage: k8s_render.py APP OUTDIR")
    app, outdir = sys.argv[1], Path(sys.argv[2])
    folders = [p for p in (ROOT / "features" / app, ROOT / "infra" / "base" / app) if p.is_dir()]
    if not folders:
        die(f"no folder kubernetes/features/{app} or kubernetes/infra/base/{app}")
    outdir.mkdir(parents=True, exist_ok=True)
    srcs = sources()
    rendered = []

    for path in sorted(folders[0].glob("*.yaml")):
        if path.name in ("kustomization.yaml", "options.yaml"):
            continue
        docs = load_all(path)
        hrs = [d for d in docs if d.get("kind") == "HelmRelease"]
        if not hrs:
            shutil.copy(path, outdir / path.name)
            continue
        for hr in hrs:
            name = hr["metadata"]["name"]
            namespace = hr["metadata"].get("namespace", app)
            with tempfile.NamedTemporaryFile("w", suffix=".yaml") as values:
                yaml.safe_dump(hr["spec"].get("values") or {}, values)
                values.flush()
                cmd = ["helm", "template", name, *chart_args(hr, srcs), "-n", namespace, "-f", values.name]
                result = subprocess.run(cmd, capture_output=True, text=True)
            if result.returncode != 0:
                die(f"helm template {name}:\n{result.stderr}")
            (outdir / f"{name}.rendered.yaml").write_text(result.stdout)
            rendered += [d for d in yaml.safe_load_all(result.stdout) if d]

    for image in images(rendered):
        print(image)


if __name__ == "__main__":
    main()
