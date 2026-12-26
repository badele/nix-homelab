# NixOS version upgrade

Procedure to move the fleet from one NixOS version to the next (e.g. `26.05` →
`26.11`), to repeat at each new stable release (May and November).

For the overall architecture, see [INFRA.md](../INFRA.md).

## Principle

- **All the machines** (servers and workstations) use the **stable** branch
  `nixos-<version>`. Clan builds every machine with the same
  `inputs.nixpkgs`: keeping two branches (stable for the servers, unstable for
  the workstations) would require two nixpkgs, two home-manager and two stylix
  wired machine by machine.
- The packages that must move faster come from an **overlay**:
  - `nixpkgs-unstable` → `flakes/overlays/default.nix` (e.g. ollama,
    open-webui, until they move to a container);
  - `nixpkgs-master` → `pkgs-master.<package>`, temporary, for a fix that has
    not reached unstable yet.
- The fast-moving apps move to containers (see [INFRA.md](../INFRA.md)). They
  do not depend on the NixOS version.

## Inputs to change in `flake.nix`

| Input | Value | Note |
|---|---|---|
| `nixpkgs` | `github:nixos/nixpkgs/nixos-<version>` | base of every machine |
| `home-manager` | `github:nix-community/home-manager/release-<version>` | must follow the same version as nixpkgs, otherwise warnings and incompatible options |
| `stylix` | `github:danth/stylix/release-<version>` | same reason |
| `nixpkgs-unstable` | `nixos-unstable` (unchanged) | used by the overlay |
| `nixpkgs-master` | `master` (unchanged) | to remove once no `pkgs-master.*` is used anymore |
| `nixpkgs-victoriametrics` | `nixos-<version>`, or removed | only keep a dedicated input to pin a version on purpose |

To list the uses of `nixpkgs-master` and of the other nixpkgs inputs:

```bash
grep -rn "pkgs-master\|nixpkgs-master\|nixpkgs-unstable\|nixpkgs-victoriametrics" --include='*.nix' .
```

### Inputs that follow `nixpkgs`

`clan-core`, `srvos`, `disko`, `authentik-nix`, `nixunits`, `crowdsec`,
`impermanence`, `nur`, `sops-nix`… have `inputs.nixpkgs.follows = "nixpkgs"`.
They are often developed against unstable: it is the first place where the
evaluation can break. In that case:

1. check whether the input has a `release-<version>` branch and use it;
2. otherwise, remove the `follows` of this input so that it uses its own
   nixpkgs.

### **Do not** change: `stateVersion`

`system.stateVersion` and `home.stateVersion` give the **installation**
version of the machine (data formats, default locations), not the version in
use. Raising them can break data migrations (postgres for example). They are
only changed on purpose, service by service, after reading the release notes.

## Procedure

### 1. Read the release notes

<https://nixos.org/manual/nixos/stable/release-notes>, section **Backward
Incompatibilities**, looking for the services used in
`modules/nixos/features/` and `modules/nixos/`.

### 2. Create a branch

```bash
git switch -c nixos-<version>
```

### 3. Change `flake.nix` and update the lock

Apply the table above, then:

```bash
nix flake lock
```

### 4. Build every machine

Renamed or removed options show up here, before any deployment.

```bash
for m in airlock badxps s3-01 cab1e constellation gagarin houston; do
  echo "=== $m"
  nix build ".#nixosConfigurations.$m.config.system.build.toplevel" --no-link || echo "FAILED: $m"
done
```

Fix the errors: renamed options (`trace: warning: The option ... has been
renamed`), removed or renamed packages, removed modules. Run again until every
machine builds.

Also check the secrets:

```bash
for m in airlock badxps s3-01 cab1e constellation gagarin houston; do clan vars check "$m"; done
```

### 5. Compare what changes (optional)

```bash
nix run nixpkgs#nvd -- diff /run/current-system ./result   # on a machine, after nix build without --no-link
```

### 6. Deploy progressively

1. A non-critical machine first (e.g. `airlock`), check the services and the
   logs (`journalctl -p err -b`).
2. The workstations.
3. The servers, one by one.

Rollback if needed: `nixos-rebuild switch --rollback` on the machine, or
choose the previous generation at boot.

### 7. Finish

- Merge the branch.
- Update the comment of `nixpkgs` in `flake.nix`.
- Remove the `pkgs-master.*` and the overlay entries whose stable version is
  now good enough.
- Update [INFRA.md](../INFRA.md) if needed.

## Tracking: move to 26.11

Working branch: `nixos-26.11`.

### Impacts found in the repo

26.11 « Zokor » release notes crossed with the modules of the repo.

**Fixed (checked in the `nixos-26.11` source code):**

| Component | 26.11 change | File | Fix applied |
|---|---|---|---|
| ACME | `dnsPropagationCheck` split into `dnsAuthoritativePropagationCheck` and `dnsRecursivePropagationCheck` | `modules/nixos/features/acme/default.nix` | ✓ `dnsAuthoritativePropagationCheck = true` (the old option causes an evaluation error) |
| Grafana | With `declarativePlugins`, the default datasources (prometheus, loki…) are not included anymore | `modules/nixos/features/grafana/default.nix:216`, datasource `type = "prometheus"` in `modules/nixos/features/victoriametrics/default.nix:254` | ✓ `pkgs.grafanaPlugins.prometheus` added to the plugins of the victoriametrics module |
| Container registries | `virtualisation.containers.registries.search` deprecated | `modules/nixos/virtualisation/docker.nix` | ✓ moved to `registries.settings.unqualified-search-registries` (module imported nowhere, but the old option causes an error) |
| FUSE | `programs.fuse` becomes opt-in (`programs.fuse.enable`): without it, `userAllowOther` has no effect anymore | `modules/nixos/system/yubikey.nix` | ✓ `programs.fuse.enable = true` added |

**To watch during the deployment:**

| Component | 26.11 change | Effect here |
|---|---|---|
| ACME (lego 5) | default `keyType` `ec256` → `ec384` | **every certificate is regenerated** at the first switch. Nothing to do, except TLSA/DANE records |
| Podman 6 | BoltDB → SQLite (migration at reboot), `slirp4netns` removed (pasta only in rootless), nftables only backend | do a `nixos-rebuild boot` + **reboot** rather than a switch; if a rootless container does not start: `podman system migrate` as `pod-<app>` |
| newuidmap/newgidmap | file capabilities instead of setuid-root | AGENTS.md says that `NoNewPrivileges` breaks the « setuid » newuidmap. To check again, the behavior may have changed (without enabling it again for all that). The `--uidmap` of dokuwiki does not map uid 0 of the host: not concerned |
| Firewall | `checkReversePath` defaults to `"loose"` | less strict than before. Set `"strict"` explicitly to keep the old behavior |
| OpenSSH | new ML-DSA/Ed25519 host key generated | clients will see a new host key type, no action |
| Authentik | listens on `[::]` by default instead of `0.0.0.0` | the module goes through `127.0.0.1:9000` via caddy: check that the port answers on IPv4 |
| userborn | imports the old state of `/var/lib/nixos/` at the first switch | if the switch fails: `journalctl -u userborn-import-legacy.service` |
| Initrd | scripted stage 1 removed, `boot.initrd.systemd` is the only path | LUKS machines (disko): check the unlock at the first reboot, keep the previous generation at hand |
| crowdsec (nixpkgs module) | module rewritten | the repo uses the `nix-flake-crowdsec` flake: check that it still evaluates |
| FUSE | `programs.fuse` opt-in | enabled where `yubikey.nix` is imported. `borg mount` on another machine: enable `programs.fuse.enable` if needed |

**Nothing found in the notes** for: caddy, blocky, gatus, homepage-dashboard,
lldap, kanidm (additions only), miniflux, netbird, netdata, ollama, open-webui,
tailscale, telegraf, vector, victoriametrics, victorialogs, vmagent, vmalert,
wastebin, zitadel, sops-nix, step-ca.

Other global points: PostgreSQL 18 by default only for `stateVersion >= 26.11`
(our machines stay on their current version), `postgresql_14` removed, PHP 8.5
by default (the PHP apps are in containers, not concerned), Nix 2.35.

| Step | State |
|---|---|
| Release notes read | ✓ |
| Branch `nixos-26.11` created | ✓ |
| Code fixes (ACME, Grafana, registries, FUSE) | ✓ (not built yet) |
| `nixpkgs` → `nixos-26.11` | ✓ |
| `home-manager` → `release-26.11` | ✓ |
| `stylix` → `release-26.11` | ✓ (conflict `programs.rofi.settings.font` solved with `mkForce` in `modules/home-manager/desktop/xorg/rofi.nix`) |
| `nixpkgs-victoriametrics` → `nixos-26.11` or removed | ✓ (`nixos-26.11`) |
| ollama / open-webui overlay from `nixpkgs-unstable` | ✓ (`flakes/overlays/default.nix`) |
| `nix flake lock` | ✓ (only nixpkgs, nixpkgs-victoriametrics, home-manager, stylix updated) |
| Evaluation of every machine | ✓ 7/8 — **houston** blocked on purpose (see below) |
| Build of every machine | ☐ |
| `clan vars check` of every machine | ☐ |
| Deployment `pve-01-vm` | — (machine removed) |
| Deployment of the workstations (`badxps`, `airlock`, `gagarin`) | ☐ |
| Deployment of the servers (`constellation`, `cab1e`) | ☐ |
| houston | ⏸ postponed |
| Cleanup of `pkgs-master` (codex, anki, mitmproxy, termshot) | ☐ |

### houston: postponed

NixOS 26.11 refuses to evaluate `zitadel-2.71.7`, marked vulnerable
(CVE-2026-27840, CVE-2026-27945, CVE-2026-27946, CVE-2026-33132…). nixpkgs has
no fixed version, the upstream version is v4.x. houston is not migrated for
now: its evaluation fails on purpose on the `nixos-26.11` branch. Options for
later: disable zitadel if it is not used, or move it to a v4 container
(database migration to plan).

No deployment of houston from this branch (neither
`clan machines update houston`, nor comin) as long as this point is not
solved.

### Remaining warnings (not blocking)

- `services.pipewire.jack.enable` deprecated (airlock): use the `pw-jack`
  wrapper.
- `pod-*.service` ordered after `network-online.target` without depending on
  it (`mkRootlessPodmanService`): add `wants = [ "network-online.target" ]`.
