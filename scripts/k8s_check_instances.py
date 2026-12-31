#!/usr/bin/env python3
"""
Check the Kubernetes applications, like the evaluation of a NixOS feature:

- a feature (kubernetes/features/<app>/) declares its options in options.yaml,
  and so does each component it uses (kubernetes/components/<c>/options.yaml);
- an instance (kubernetes/apps/<cluster>/<app>-<NN>/) sets them in ks.yaml
  (postBuild.substitute).

Checked, without a cluster:
- instance name <app>-<NN>, the same for the folder, the Flux Kustomization,
  targetNamespace and APP; spec.path is the folder; listed by the cluster;
- the instance uses exactly one feature, kubernetes/features/<app>;
- required options set, no unknown option (typo), options "from: <Secret>"
  given by substituteFrom and not set in the instance;
- every ${VAR} of the feature and its components is a declared option, and
  ${VAR:=default} matches the default of options.yaml;
- APP and APP_HOST unique in a cluster;
- the HelmReleases of a feature are named after it (docs, migratedTo).

Usage: scripts/k8s_check_instances.py [kubernetes root], exit 1 on error.
"""

import os
import re
import sys

import yaml

INSTANCE_RE = re.compile(r"^(?P<app>[a-z][a-z0-9-]*[a-z0-9])-(?P<id>[0-9]{2})$")
VAR_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(?::=([^}]*))?\}")

errors = []


def error(where, message):
    errors.append(f"{where}: {message}")


def load(path):
    with open(path, encoding="utf-8") as f:
        return [d for d in yaml.safe_load_all(f) if d is not None]


def load_one(path):
    docs = load(path)
    return docs[0] if docs else {}


def options_of(directory):
    """options.yaml of a feature or a component, {} if absent."""
    path = os.path.join(directory, "options.yaml")
    if not os.path.isfile(path):
        return None
    return load_one(path) or {}


def components_of(feature_dir):
    kustomization = load_one(os.path.join(feature_dir, "kustomization.yaml"))
    return [
        os.path.normpath(os.path.join(feature_dir, c))
        for c in kustomization.get("components", []) or []
    ]


def manifest_files(directory):
    for name in sorted(os.listdir(directory)):
        if name.endswith((".yaml", ".yml")) and name != "options.yaml":
            yield os.path.join(directory, name)


def check_feature(feature_dir, root):
    """Options of the feature and of its components, and checks of its files."""
    name = os.path.basename(feature_dir)
    where = os.path.relpath(feature_dir, os.path.dirname(root))
    options = options_of(feature_dir)
    if options is None:
        error(where, "no options.yaml")
        options = {}
    merged = dict(options)
    dirs = [feature_dir]
    for component in components_of(feature_dir):
        component_options = options_of(component)
        if component_options is None:
            error(where, f"component {component}: no options.yaml")
            continue
        merged.update(component_options)
        dirs.append(component)

    for directory in dirs:
        for path in manifest_files(directory):
            rel = os.path.relpath(path, os.path.dirname(root))
            with open(path, encoding="utf-8") as f:
                text = f.read()
            for var, default in VAR_RE.findall(text):
                if var not in merged:
                    error(rel, f"${{{var}}} is not an option (options.yaml)")
                    continue
                if default and str(merged[var].get("default")) != default:
                    error(
                        rel,
                        f"${{{var}:={default}}}: default differs from options.yaml "
                        f"({merged[var].get('default')})",
                    )
            if directory == feature_dir:
                for doc in load(path):
                    if doc.get("kind") == "HelmRelease":
                        hr = doc.get("metadata", {}).get("name")
                        if hr != name:
                            error(rel, f"HelmRelease {hr}: must be named {name}")
    return merged


def main():
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "kubernetes")
    features_dir = os.path.join(root, "features")
    apps_dir = os.path.join(root, "apps")
    features = {}
    if os.path.isdir(features_dir):
        for name in sorted(os.listdir(features_dir)):
            path = os.path.join(features_dir, name)
            if os.path.isdir(path):
                features[name] = check_feature(path, root)

    for cluster in sorted(os.listdir(apps_dir)) if os.path.isdir(apps_dir) else []:
        cluster_dir = os.path.join(apps_dir, cluster)
        if not os.path.isdir(cluster_dir):
            continue
        listed = set()
        kpath = os.path.join(cluster_dir, "kustomization.yaml")
        if os.path.isfile(kpath):
            listed = set(load_one(kpath).get("resources", []) or [])
        seen = {"APP": {}, "APP_HOST": {}}

        for instance in sorted(os.listdir(cluster_dir)):
            idir = os.path.join(cluster_dir, instance)
            if not os.path.isdir(idir):
                continue
            where = f"apps/{cluster}/{instance}"
            m = INSTANCE_RE.match(instance)
            if not m:
                error(where, "folder name must be <app>-<NN> (e.g. grist-01)")
                continue
            app = m.group("app")
            if f"{instance}/ks.yaml" not in listed:
                error(where, f"not listed in apps/{cluster}/kustomization.yaml")

            ks_path = os.path.join(idir, "ks.yaml")
            if not os.path.isfile(ks_path):
                error(where, "no ks.yaml")
                continue
            ks = load_one(ks_path)
            spec = ks.get("spec", {}) or {}
            if ks.get("metadata", {}).get("name") != instance:
                error(where, f"ks.yaml: metadata.name must be {instance}")
            if spec.get("targetNamespace") != instance:
                error(where, f"ks.yaml: targetNamespace must be {instance}")
            expected_path = f"./kubernetes/apps/{cluster}/{instance}"
            if spec.get("path") != expected_path:
                error(where, f"ks.yaml: path must be {expected_path}")

            ik = load_one(os.path.join(idir, "kustomization.yaml"))
            used = [
                r for r in ik.get("resources", []) or [] if "/features/" in r
            ]
            if used != [f"../../../features/{app}"]:
                error(
                    where,
                    f"kustomization.yaml: must use exactly ../../../features/{app}",
                )
            if app not in features:
                error(where, f"no feature kubernetes/features/{app}")
                continue
            options = features[app]

            post = spec.get("postBuild", {}) or {}
            values = {k: str(v) for k, v in (post.get("substitute") or {}).items()}
            secrets = {s.get("name") for s in post.get("substituteFrom", []) or []}
            if values.get("APP") != instance:
                error(where, f"ks.yaml: APP must be {instance}")
            for key in values:
                if key not in options:
                    error(where, f"ks.yaml: unknown option {key}")
                elif options[key].get("from"):
                    error(where, f"ks.yaml: {key} comes from the Secret {options[key]['from']}")
            for key, opt in options.items():
                if opt.get("from"):
                    if opt["from"] not in secrets:
                        error(where, f"ks.yaml: substituteFrom Secret {opt['from']} missing ({key})")
                elif opt.get("required") and key not in values:
                    error(where, f"ks.yaml: required option {key} missing")

            for key in ("APP", "APP_HOST"):
                value = values.get(key)
                if value is None:
                    continue
                if value in seen[key]:
                    error(where, f"{key} {value} already used by {seen[key][value]}")
                seen[key][value] = instance

    for e in errors:
        print(f"error: {e}", file=sys.stderr)
    if errors:
        sys.exit(1)
    print(f"k8s-check: {len(features)} feature(s), instances OK")


if __name__ == "__main__":
    main()
