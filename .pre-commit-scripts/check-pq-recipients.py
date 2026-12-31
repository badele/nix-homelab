#!/usr/bin/env python3
"""
Check that the age recipients of the sops files are post-quantum (age1pq1...).

The repo is public: a secret encrypted for an X25519 key (age1...) or an ssh key
can be harvested now and decrypted later. Only public keys are read:

- owners: sops/machines/<m>/key.json, sops/users/<u>/key.json, the &anchors of
  .sops.yaml;
- recipients: the sops metadata ("recipient") of every file tracked by git, the
  keys of .sops.yaml and of the key.json files.

A classic key whose owner is in pq-exceptions.yaml is a warning (exit 0); any
other classic key, or a stale exception, is an error (exit 1): the list can
only shrink. In GitHub Actions the messages are annotations of the run.

Usage: .pre-commit-scripts/check-pq-recipients.py (from the repo root, needs pyyaml)
"""

import glob
import json
import os
import re
import subprocess
import sys
from collections import defaultdict

import yaml

EXCEPTIONS = ".pre-commit-scripts/pq-exceptions.yaml"
KEY_RE = r"(?:age1[0-9a-z]+|ssh-(?:ed25519|rsa) [A-Za-z0-9+/=]+)"
RECIPIENT_RE = re.compile(r'"?recipient"?\s*:\s*"?(' + KEY_RE + ")")
SOPS_YAML_KEY_RE = re.compile(r"(?:&(\S+)\s+)?(" + KEY_RE + ")")
GITHUB = os.environ.get("GITHUB_ACTIONS") == "true"


def is_pq(key):
    return key.startswith("age1pq1")


def short(key):
    return key[:12] + "..."


def report(level, message, path=None):
    if GITHUB:
        where = f" file={path}" if path else ""
        print(f"::{level}{where} title=Non post-quantum age key::{message}")
    else:
        print(f"{level}: {message}" + (f" ({path})" if path else ""))


def owners_and_keys():
    """{public key: owner}, and the (path, key) pairs declared as keys."""
    owners, declared = {}, []
    for kind in ("machines", "users"):
        for path in sorted(glob.glob(f"sops/{kind}/*/key.json")):
            name = path.split("/")[2]
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
            for entry in data if isinstance(data, list) else [data]:
                key = entry.get("publickey", "")
                owners[key] = (kind[:-1], name)
                declared.append((path, key))
    if os.path.isfile(".sops.yaml"):
        with open(".sops.yaml", encoding="utf-8") as f:
            for line in f:
                if line.lstrip().startswith("#"):
                    continue
                for anchor, key in SOPS_YAML_KEY_RE.findall(line):
                    if anchor:
                        owners.setdefault(key, ("sops.yaml", anchor))
                    declared.append((".sops.yaml", key))
    return owners, declared


def recipients():
    """(path, key) for each age recipient of the files tracked by git."""
    files = subprocess.run(
        ["git", "ls-files", "-z"], capture_output=True, text=True, check=True
    ).stdout.split("\0")
    for path in files:
        if not path or not os.path.isfile(path) or os.path.getsize(path) > 5_000_000:
            continue
        with open(path, encoding="utf-8", errors="ignore") as f:
            text = f.read()
        if "recipient" not in text:
            continue
        for key in RECIPIENT_RE.findall(text):
            yield path, key


def main():
    with open(EXCEPTIONS, encoding="utf-8") as f:
        exceptions = yaml.safe_load(f) or {}
    allowed = {
        (kind, name): reason
        for kind, entries in exceptions.items()
        for name, reason in (entries or {}).items()
    }

    owners, declared = owners_and_keys()
    files_of = defaultdict(set)
    errors = 0
    for path, key in declared + list(recipients()):
        if is_pq(key):
            continue
        owner = owners.get(key)
        if owner in allowed:
            files_of[owner].add(path)
            continue
        errors += 1
        who = f"{owner[0]} {owner[1]}" if owner else f"unknown key {short(key)}"
        report(
            "error",
            f"{who}: classic (X25519/ssh) recipient, use a post-quantum key "
            f"(age-keygen -pq) or add it to {EXCEPTIONS} with a reason",
            path,
        )

    for owner, reason in sorted(allowed.items()):
        if owner not in files_of:
            errors += 1
            report(
                "error",
                f"{owner[0]} {owner[1]}: no classic key left, remove it from {EXCEPTIONS}",
            )
            continue
        report(
            "warning",
            f"{owner[0]} {owner[1]}: classic key in {len(files_of[owner])} file(s), {reason}",
        )
    if files_of:
        print(
            "note: once a key is post-quantum, give its secrets new values "
            "(the old ciphertext stays in the git history)"
        )

    if errors:
        sys.exit(1)


if __name__ == "__main__":
    main()
