# Building a stack

> **Draft.** Steps 1 to 5 work (✅), steps 6 and 7 are in progress (🔧:
> cert-manager, first app it-tools).

This guide gives the **order** of the steps, each with its commands and its
completion criterion. It does not copy the procedures: each step links to its
detailed doc. The roadmap specific to this homelab (phases, states, choices) is
in [INFRA.md](../INFRA.md).

## Principle

<p align="center">
<img src="./imgs/stack.svg" alt="Stack in rebuild order: prerequisites, bare metal, machines, operating system, platform, applications" width="700"/>
</p>

- **A layer only depends on the layers above it** in the diagram (numbered 0 to
  5). Build from top to bottom, and rebuild in the same order after a crash
  ([INFRA.md](../INFRA.md), « Rebuild »).
- **Git first.** Everything starts from the repo: nothing is configured by hand
  on the machines. A change goes through a commit, then a command (`just …`) or
  Flux.
- **A step is done when its completion criterion is checked**, not when its
  files exist.

Legend: ✅ operational · 🔧 in progress · 🚧 draft (not in place yet).

## Prerequisites

- The repo cloned, and the devshell loaded (`nix develop`, or direnv): it
  provides `just`, `clan`, `tofu`, `sops`, `kubectl`, `flux`…
- The admin age key and clan initialized:
  [INIT-CLAN-SETUP](./INIT-CLAN-SETUP.md).
- The network: VLANs, gateway and DNS in place on the router (network plan in
  [INFRA.md](../INFRA.md)).

## Choosing a path

| Path                     | When                                             | Steps                                                |
| ------------------------ | ------------------------------------------------ | ---------------------------------------------------- |
| **A. Proxmox + k3s VM**  | main case: several VMs on one host               | 1A → 2 → 3 → 4 → 5 → 6 → 7                           |
| **B. k3s on bare metal** | a physical machine dedicated to the cluster      | 1B → 3 → 4 → 5 → 6 → 7                               |
| **C. NixOS without k3s** | NixOS or Podman services (remote servers, s3-01) | 1B → 3, then the [NixOS features](./all-features.md) |

---

## Step 1A — Proxmox hypervisor ✅

**Result**: a Proxmox VE node installed unattended, configured by Ansible, with
an API token for OpenTofu.

```bash
just pve-set-root-password <node>      # root password, encrypted (sops)
just pve-iso <node> <version>          # e.g. 9.3: downloads the official ISO, builds the unattended ISO
just pve-iso-test <node>               # optional: install in a local QEMU VM
just pve-usb-register                  # once: the USB key allowed to be overwritten
just pve-usb-write <node>
# boot the node on the key (~10 min, unattended)
just pve-configure <node> --check --diff
just pve-configure <node>              # packages, network, ZFS, OpenTofu token
```

**Completion criterion**: the UI `https://<mgmt-ip>:8006` answers, the `br-*`
bridges are in place, the OpenTofu token opens the API.

**Details**: [PROXMOX.md](./PROXMOX.md).

## Step 1B — Physical NixOS machine ✅

**Result**: a machine booted on the clan install key, with its hardware report
(`facter.json`) and its disk chosen (disko).

```bash
just machine-add <name>
clan machines update-hardware-config <name> --backend nixos-facter --target-host root@<ip>
just nixos-apply-disko <name> <template> <disk-id>   # btrfs-k3s-node for a k3s node
```

**Completion criterion**: `machines/<name>/facter.json` and
`machines/<name>/disko.nix` exist.

**Details**: [ADD-MACHINE.md](./ADD-MACHINE.md), steps 1 to 7.

## Step 2 — Virtual machine (OpenTofu) ✅

Path A only.

**Result**: an empty VM (Debian cloud) on Proxmox, with its IP, ready to receive
NixOS.

```bash
# declare the VM in infra/tofu/proxmox/vms.tf
just tofu proxmox plan
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate     # encrypted state, to commit
```

**Completion criterion**: `just tofu proxmox output` gives the IP and the
install command of the VM.

**Details**: [PROXMOX-VM.md](./PROXMOX-VM.md).

## Step 3 — NixOS (clan) ✅

**Result**: NixOS installed and managed by clan, secrets (vars) generated.

```bash
# machines/<name>/configuration.nix (+ disko.nix) and inventory in machines/flake-module.nix
just nixos-install <name> <user>@<ip>      # debian@<ip> for an OpenTofu VM, root@<ip> on the USB key
```

The machine vars (keys, passwords, tokens) are generated automatically by
`nixos-install` and `nixos-update`.

**Completion criterion**: `ssh root@<ip>` works, `just nixos-update <name>`
passes.

**Details**: [ADD-MACHINE.md](./ADD-MACHINE.md),
[PROXMOX-VM.md](./PROXMOX-VM.md).

## Step 4 — k3s ✅

**Result**: a single-node k3s cluster, isolated (API and ingress limited by
source, pods without access to the private networks), reachable from the admin
workstation.

```nix
# machines/<name>/configuration.nix
homelab.features.k3s = {
  enable = true;
  clusterCidr = "10.42.0.0/16";   # one range per cluster
  serviceCidr = "10.43.0.0/16";
  clusterDns = "10.43.0.10";
  apiAllowedSources = [ "<admin workstation ip>" ];
  ingressAllowedSources = [ "<client networks>" ];
};
```

```bash
just nixos-update <name>
just k3s-kubeconfig <name>        # ~/.kube/<name>.yml, context <name>
kubectl get nodes
```

**Completion criterion**: the node is `Ready` and the isolation tests pass («
Validation » in the feature doc).

**Details**: [features/k3s.md](./features/k3s.md),
[K3S-ACCESS.md](./K3S-ACCESS.md).

## Step 5 — Flux: prerequisite of the applications ✅

**Result**: Flux installed by Nix, continuously applying the cluster folder from
Git. From here on, **everything running in the cluster is declared in
`kubernetes/`**, nothing is applied by hand anymore.

```nix
homelab.features.k3s.flux = {
  enable = true;
  url = "https://github.com/<account>/<repo>";
  branch = "main";
  path = "./kubernetes/clusters/<cluster>";
};
```

```bash
# 1. the cluster folder (an empty kustomization.yaml to start with)
mkdir -p kubernetes/clusters/<cluster>
# 2. deploy
just nixos-update <name>
# 3. Flux public key → .sops.yaml rule for kubernetes/clusters/<cluster>
clan vars get <name> k3s-flux-age/pub
# 4. commit, push, merge on main (Flux reads the remote repository)
# 5. check
flux check
flux get kustomizations
```

**Completion criterion**: `flux check` passes, the `flux-system` Kustomization
is `Ready` on the last commit of `main`.

**Details**: [FLUX.md](./FLUX.md) (managing Flux),
[features/k3s.md](./features/k3s.md) (Flux section),
[features/flux.md](./features/flux.md).

## Step 6 — Shared cluster infrastructure 🔧

> Started: cert-manager (wildcard certificate, default of Traefik). The rest
> describes the target.

**Result**: the base the applications need, without rewriting it for each one:
certificates, DNS, backups, databases, monitoring.

Tree (🔧 in progress, 🚧 planned):

```
kubernetes/
├── infra/
│   ├── base/
│   │   ├── cert-manager/    # wildcard certificate (DNS-01)    🔧
│   │   ├── volsync/         # PVC backups (restic → Garage)    🚧
│   │   ├── cloudnative-pg/  # Postgres operator                🚧
│   │   └── monitoring/                                         🚧
│   └── <cluster>/configs/   # issuers, certificates (after the CRDs)
├── apps/                    # step 7
└── clusters/<cluster>/      # infra → infra-configs → apps (dependsOn)
```

Rule: **no stateful application before a restore has been proven** on a new
cluster.

**Completion criterion**: a stateful test application is restored automatically
on a rebuilt cluster.

**Details**: [FLUX.md](./FLUX.md) (« Certificates »),
[INFRA.md](../INFRA.md) (« What Flux manages », « Data and backups »),
[K3S-BACKUP.md](./K3S-BACKUP.md).

## Step 7 — Applications through Flux 🔧

> First application deployed: it-tools (no data,
> [kubernetes/apps/base/it-tools](../kubernetes/apps/base/it-tools/helmrelease.yaml)).
> Name published by `homelab.features.k3s.apps`, HTTPS by the wildcard
> certificate (step 6). Updates: Renovate (`renovate.json5`,
> `just renovate-check`, [FLUX.md](./FLUX.md) « Updates »).

**Result**: an application deployed by Flux, updated by Renovate (one PR per
version), shown in the [list of features](./all-features.md).

An application = a folder `kubernetes/apps/<app>/` with its `HelmRelease`: the
official chart when there is one, otherwise the generic bjw-s `app-template`
chart. The `homelab/*` annotations feed the docs (`just doc-update`).

Example (not deployed yet, indicative versions):

```yaml
# kubernetes/apps/it-tools/helmrelease.yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: it-tools
  annotations:
    homelab/description: Handy online tools for developers
    homelab/category: Essentials
    homelab/url: https://it-tools.tech
spec:
  interval: 1h
  chart:
    spec:
      chart: app-template
      version: 4.0.0 # followed by Renovate, shown as the version
      sourceRef: { kind: HelmRepository, name: bjw-s }
  values: {} # image, service, ingress
```

Then enable it in the cluster (`kubernetes/clusters/<cluster>/`), commit, merge:
Flux deploys it.

**Completion criterion**: the application answers on its domain; destroying and
rebuilding the cluster redeploys it without intervention.

**Details**: [FLUX.md](./FLUX.md) (« Adding an application »),
[features/flux.md](./features/flux.md), [INFRA.md](../INFRA.md) (« Update chain
of an app »).

---

## Afterwards

| Need                                   | How                                                                                  |
| -------------------------------------- | ------------------------------------------------------------------------------------ |
| Update a NixOS machine (and k3s, Flux) | `just nixos-update <name>`                                                           |
| Update Proxmox                         | `just pve-upgrade <node>`                                                            |
| Update an application                  | Renovate PR, merge, Flux applies                                                     |
| Change the hardware of a VM            | `vms.tf`, then `just tofu proxmox plan` / `apply` ([PROXMOX-VM.md](./PROXMOX-VM.md)) |
| Rebuild                                | same steps, same order, then restore the data ([INFRA.md](../INFRA.md), « Rebuild ») |
