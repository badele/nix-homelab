# GitOps architecture: (Proxmox or cloud) + OpenTofu + NixOS + k3s (Flux / Helm)

## Context

Today everything lives in a single flake (`flake.nix`, a single `flake.lock`, more than 15 inputs): OS, network, and
applications (`modules/nixos/features/*`). The apps taken from nixpkgs (ollama, open-webui, victoriametrics…) depend
on the shared lock: updating one of them means touching the lock, hence every host. The apps already in containers
(`mkRootlessPodmanService` in `modules/nixos/homelab/helpers.nix`) have unpinned images, which Renovate cannot follow.

Goals:
- a **GitOps** workflow in the style of k8s or Netlify: one PR per update, merge = deployment, in **pull** mode;
  update **a single app** without touching the rest;
- a **shared base** for domains, certificates, load balancer, DNS, without rewriting it for each app;
- benefit from the **Helm ecosystem** (official charts, Renovate, Flux);
- **no oversized infrastructure**: no 3-node cluster for a handful of services. High availability is not a goal (it
  did not exist with hangar16);
- on the other hand, **being able to rebuild the infrastructure quickly** from Git, a key and the backups;
- **publish services directly on the fiber line**, in an isolated **public** cluster (DMZ), separate from the
  **private** cluster that runs the internal apps;
- **independence from the hoster**: the same infrastructure must be able to run on **Proxmox + NixOS + k3s** (home)
  or on **a cloud hoster (e.g. Hetzner) + NixOS + k3s** (disaster recovery).

## Overview

```
OpenTofu                       clan                           Flux
creates the empty machine  →   installs NixOS + k3s      →    deploys the shared infra + apps
(Proxmox VM or cloud           (nixos-anywhere, disko,        (from Git)
 server, disk, IP, DNS…)        services.k3s)
```

```
                 Internet (fiber)
                      │ 80/443 only (port forwarding on the router)
                      ▼
Proxmox (pve-01)                 unattended ISO; VMs/LXCs created by OpenTofu; disposable VMs (no vzdump)
├── VM k3s-pub-01 (VLAN 32 dmz)  single-node k3s, Flux → kubernetes/clusters/public: published apps
├── VM k3s-priv-01 (VLAN 244)    single-node k3s, Flux → kubernetes/clusters/private: internal apps
├── VM dns-01, VM gpu-01         DNS (blocky, 2nd instance; the 1st is on s3-01) and ollama (GPU): outside the clusters
└── Proxmox host (VLAN 240 mgmt)
s3-01, N40L (VLAN 244)           NixOS bare metal: Garage (S3: backups + test buckets) → rclone → off-site S3; blocky (DNS);
                                 candidate for a DNS and a gatus probe that survive a pve-01 outage
Cloud (e.g. Hetzner, optional)   disaster recovery (same k3s module, same manifests) + off-site backups
Remote servers                   NixOS + clan + comin (rootless podman for the apps)
```

| Layer | Tool | Role | Pace | Deployment |
|---|---|---|---|---|
| 0. Prerequisites | Git, admin workstation (age keys from pass), Mikrotik routers, **Tang** on the rb4011 (disk unlock), off-site S3 | What must exist before anything can be rebuilt or decrypted | very rare | by hand (RouterOS scripts, `just mikrotik-tang-*`) |
| 1. Bare metal | Proxmox: unattended ISO, **Ansible** (system), OpenTofu (API); **Garage** (S3) on s3-01 (HP MicroServer N40L), NixOS + clan on bare metal, **rclone** to the off-site S3 | Install and configure the physical nodes; store the backups of every cluster, independently of pve-01 and k3s | very rare | manual push (`just`, `clan machines update`) |
| 2. Machines | **OpenTofu** (`bpg/proxmox`, `hcloud`…) | Create the empty machines and their resources (disk, network, IP, cloud firewall, public DNS, S3 bucket) | rare | manual push (`tofu plan` then `apply`) |
| 3. NixOS base | flake + **clan**, stable branch | Install and configure NixOS **and k3s** | slow (lock ~ monthly) | `clan machines install/update` or comin |
| 4. Platform | k3s + **Flux** + Helm, Traefik, Renovate | The shared cluster infrastructure | fast | pull (Flux) |
| 5. Applications | Helm charts through Flux; NixOS services, rootless Podman | The apps and their data (restored from Garage) | fast, per app | pull (Flux) |

The layers are numbered in the **rebuild order** (README, « Stack »; « Rebuild » below): each one only needs the
layers before it. Garage is in layer 1: it uses neither Proxmox nor OpenTofu (layer 2), only NixOS + clan directly on
the physical machine, and it depends on no cluster. This is on purpose: it must keep working when pve-01 or k3s are
down, since the restore starts from it. Details: section « S3 storage machine: s3-01 ».

OpenTofu **does not install k3s**: it creates the machine on which clan then installs NixOS and k3s. The contract
between layers 2 and 3 is minimal on purpose: *an x86_64 machine with a disk and root SSH access, under any Linux*.
`clan machines install` (nixos-anywhere) boots with kexec from this Linux, partitions with disko and installs NixOS.

The key point: **NixOS manages the machine and k3s, Flux manages everything running in k3s.** The app versions live in
the `HelmRelease` objects and the manifests of the `kubernetes/` folder, not in `flake.lock`. The lock only concerns
the base anymore.

## Where a machine's configuration lives

The configuration of a machine is stored according to **the tool that manages it**:

| Managed by | Folder | Examples |
|---|---|---|
| clan / NixOS | `machines/<name>/` (sheet: `machines/<name>/README.md`) | s3-01, constellation, houston, gagarin |
| Proxmox: unattended ISO, Ansible, OpenTofu (API) | `infra/proxmox/nodes/<name>/` (sheet, ISO, first-boot, secrets); Ansible variables in `infra/proxmox/ansible/host_vars/<name>.yml` | pve-01 |
| VMs and LXCs created by OpenTofu | `infra/tofu/…`; plus `machines/<name>/` if clan installs NixOS in it | k3s-priv-01, k3s-pub-01 |
| Network and devices | `infra/network/<name>/` (sheet, RouterOS scripts, secrets); a row in the README | rb4011 (Tang), other Mikrotik router, ISP box |

Rule: **`machines/` is reserved for clan.** Clan declares a machine for each subfolder of `machines/`
(`clan-core/modules/clan/module.nix`): a folder for a non-NixOS machine would create a ghost machine there and break
`clan machines update` and the flake evaluation. The list of all the hosts, grouped by tool, is in the « All Hosts »
table of the [README](README.md).

The former NixOS machine `hangar16` (and its test variant `hangar16-vm`) was removed from clan on 2026-12-24: the
hardware is now the Proxmox node of `infra/proxmox/nodes/pve-01/`. The old `docs/hosts/` folder (sheets generated in
2023 by invoke) was deleted; the sheets live in the folder of each machine.

### Machine naming

- **Infrastructure: role name** `<role>-<nn>`, numbered with two digits from the first machine on. The name tells
  what the machine does, not the software doing it, nor its address: the number is **not** the last byte of the IP
  (which stays free, e.g. `pve-01` on `.16`, `s3-01` on `.32`).
- **Personal machines** (workstations, laptops): free name (`gagarin`, `badxps`, `airlock`).
- The clusters keep their exposure name (`kubernetes/clusters/public`, `private`); the VMs running them follow the
  role rule.

| Role | Name | State |
|---|---|---|
| Proxmox hypervisor | `pve-01` (formerly hangar16) | installed |
| S3 storage (Garage: backups + test buckets) | `s3-01` (formerly blackbox) | installed |
| Private cluster node | `k3s-priv-01` | installed |
| Public cluster node | `k3s-pub-01` | to create |
| Cloud node (recovery, optional) | `k3s-cloud-01` | to create |
| ollama (GPU) | `gpu-01` | to create |
| DNS (blocky, second instance; the first is on `s3-01`) | `dns-01` | to create |

`houston` and `constellation` (services in production) will be renamed during their migration.

## Build phases

Generic procedure, step by step (commands and completion criteria): [docs/STACK.md](docs/STACK.md). This section
keeps the state and the choices specific to this homelab.

Rule: **a building block only depends on blocks built in a previous phase.** Build in this order, and rebuild in the
same order (see Rebuild). A phase is done when its completion criterion is checked, not when its files exist.

| Phase | Blocks | Depends on | Why at this rank | State |
|---|---|---|---|---|
| **Prerequisites** | Remote Git, admin age key, off-site S3 account, network (VLANs, firewall, DNS), NixOS 26.11 | — | Without them, nothing can be rebuilt or communicate | in progress |
| **0. Physical base** | **s3-01** (Garage), **Proxmox** on pve-01 | Prerequisites | The two physical machines everything else uses: backup storage and hypervisor | ✅ 0a s3-01 · ✅ 0b Proxmox |
| **1. Private cluster** | OpenTofu, VM `k3s-priv-01`, NixOS + k3s, Flux | Phase 0 (Proxmox) | First cluster, not exposed to the Internet | in progress |
| **2. Shared cluster infrastructure** | cert-manager, external-dns, VolSync, CloudNativePG, monitoring | Phase 1, phase 0 (Garage) | The shared base must exist before the apps, and the backups before the data | in progress |
| **3. Private apps** | homepage, gatus, grafana/victoriametrics, open-webui…; Wazuh, OpenBao; VM `gpu-01` (ollama), DNS on `dns-01` + `s3-01`, k8s-gateway | Phase 2 | First data to protect: only once backup **and** restore are proven | to do |
| **4. Public cluster** | VM `k3s-pub-01` (dmz), 80/443 forwarding, crowdsec, published apps | Phases 2 and 3 (monitoring in place) | Exposed to the Internet: last, once everything is monitored and backed up | to do |
| **5. Cloud (optional)** | `k3s-cloud-01` (disaster recovery) | Prerequisites, phase 0 (or off-site S3) | Only if needed | to do |

In parallel, from phase 1 on: **Renovate + CI** (see « Ongoing » below).

### Prerequisites (before phase 0)

| Step | State |
|---|---|
| Remote Git repository (GitHub) | ✅ |
| Admin age key + offline copy | ✅ key · ⬜ offline copy to check |
| Network: VLANs 254 lan, 240 mgmt, 244 infra, 32 dmz, 40 iot on the router; inter-VLAN firewall | ✅ VLANs · ⬜ inter-VLAN rules to formalize |
| Current DNS (blocky, router) | ✅ |
| Tang on the rb4011 router (disk unlock of the encrypted servers, [infra/network/rb4011](infra/network/rb4011/README.md)) | 🔧 |
| NixOS 26.11 on every machine ([docs/NIXOS-UPGRADE.md](docs/NIXOS-UPGRADE.md)) | ✅ branch merged · ⬜ deployment on the remaining machines |
| Off-site S3 account (provider to choose: Hetzner Object Storage, Backblaze B2…) | ⬜ |

Completion criterion: the repo can be cloned elsewhere, the age key decrypts `clan vars`, and the mgmt/infra VLANs are
routed.

### Phase 0: physical base (s3-01, Proxmox)

Two physical machines, independent of each other. s3-01 goes **first**: reinstalling pve-01 as Proxmox stops its
current services, and their data must be backed up before.

**0a. s3-01: backups (layer 1) ✅ done (2026-12-23)**, see « S3 storage machine: s3-01 »

| Step | State |
|---|---|
| Disks checked (SMART) | ✅ |
| NixOS installed, root on a ZFS mirror (`clan machines install`, disko template `zfs-root-mirrored-esp`) | ✅ |
| Trunk network + lan/mgmt/infra bridges (`192.168.<vlan>.32`), switch port as trunk | ✅ |
| Garage: node, buckets `backup-private` / `backup-public`, one S3 key per cluster, HTTPS `garage.ma-cabane.net` | ✅ |

Completion criterion: Garage answers in HTTPS on `garage.ma-cabane.net`, buckets and keys in place. ✅

The off-site copy and its restore test move to phase 2 (they wait for the off-site S3 account). The additions to
s3-01 (`smartd`, ZFS snapshots) are in « Ongoing ».

**0b. Proxmox on pve-01 ✅ done (2026-12-24)**, see « Layer 1: Proxmox »

| Step | State |
|---|---|
| Unattended ISO (`infra/proxmox/nodes/pve-01/`, `just pve-iso`) | ✅ |
| Automated installation tested in a QEMU VM (`just pve-iso-test`), USB key (`just pve-usb-write`) | ✅ |
| Proxmox VE 9.3 installed: healthy ZFS `rpool`, IP `192.168.240.16`, first-boot and network guard OK | ✅ |
| One bridge per VLAN (`br-lan`, `br-mgmt`, `br-dmz`, `br-infra`, `br-iot`), like the former hangar16, through the Ansible `network` role | ✅ |
| IPv6 disabled (otherwise the bridges without IP get a link-local address that exposes SSH and the UI on dmz/iot) | ✅ |
| mgmt gateway fixed to `192.168.240.254` (the first-boot had `192.168.240.1`: no Internet access) | ✅ |
| Ansible playbook of the node (`just pve-configure pve-01`): packages, smartd, ZFS ARC, user and token `tofu@pve` (secret in sops, tested on the API) | ✅ |
| USB trunk NIC unplugged and plugged back: network restored by itself (udev rule → `ifreload -a`, `.link` on the permanent MAC) | ✅ tested on 2026-12-26 |

Completion criterion: `https://192.168.240.16:8006` answers, the `br-*` bridges are in place (IP on `br-mgmt` only),
the OpenTofu token opens the API. ✅

### Phase 1: private cluster

| Step | State |
|---|---|
| Feature `modules/nixos/features/k3s/` ([doc](docs/features/k3s.md)): pinned k3s, token in clan vars, network ranges per cluster, isolation (API and ingress by source, pods without access to the private networks nor to the node, Pod Security `baseline`) | ✅ deployed (node `Ready`, v1.36.7); isolation validated on 2026-12-26 ([tests](docs/features/k3s.md#validation)) |
| Flux started by Nix: option `flux` of the k3s feature (manifests of `flux install --export`, public repository, age key as a clan var put in the cluster); folder `kubernetes/clusters/private` | ✅ `flux-system`, `infra`, `apps` Ready; SOPS decryption checked (`sops-canary`); [docs/FLUX.md](docs/FLUX.md) |
| First app deployed by Flux: it-tools (stateless, Pod Security `restricted`, Traefik ingress) | ✅ 2026-12-26 (DNS still to constellation) |
| `infra/tofu/proxmox`: VM `k3s-priv-01` (one NIC, INFRA `192.168.244.48`) | ✅ |
| `clan machines install k3s-priv-01` (`machines/k3s-priv-01/`, procedure [docs/PROXMOX-VM.md](docs/PROXMOX-VM.md)), subvolume `@k3s-storage` | ✅ |
| Emergency access through the Proxmox console, without the VM network: serial console enabled in NixOS (`console=ttyS0,115200`); test with `qm terminal 101` on pve-01 (and the web console): root login (`clan vars get k3s-priv-01 user-password-root/user-password`), `kubectl get nodes`, choice of a previous generation in the boot menu | ⬜ |

Completion criterion: the VM is destroyed then rebuilt from Git (`tofu apply` + `clan machines install`), and Flux
redeploys it-tools without intervention.

### Phase 2: shared cluster infrastructure (Flux)

| Step | State |
|---|---|
| Ingress: Traefik (k3s) | ✅ |
| cert-manager: wildcard `*.ma-cabane.net` (Let's Encrypt, DNS-01 Hetzner), default certificate of Traefik ([docs/FLUX.md](docs/FLUX.md), « Certificates ») | 🔧 |
| App names in blocky: `homelab.features.k3s.apps` (external-dns not needed for the private cluster); replaced by k8s-gateway in phase 3 | ✅ |
| Renovate: `renovate.json5` (Flux charts and images, 14 days minimum), `just renovate-check`, GitHub App Mend ([docs/FLUX.md](docs/FLUX.md), « Updates ») | ✅ |
| VolSync (restic → `backup-private`, `copyMethod: Snapshot`): backup and restore validated on a test app, then on grist (full destruction, restored from Garage) | ✅ |
| CloudNativePG (Barman → Garage) | ⬜ |
| Monitoring | ⬜ |
| Restore test of a PVC: grist destroyed (namespace, volumes, datasets), rebuilt by Flux and restored from Garage ([docs/K3S-BACKUP.md](docs/K3S-BACKUP.md)) | ✅ |
| Restore test of a database (CloudNativePG) on a new cluster | ⬜ |
| Off-site `rclone sync` on s3-01 (systemd timer, credentials in clan vars) | ⬜ (waits for the S3 account) |
| Garage recovery from the off-site S3: rebuilt Garage (`clan machines install`, same S3 keys from the clan vars) + `rclone sync` off-site → Garage (recipe), the clusters unchanged ([docs/K3S-BACKUP.md](docs/K3S-BACKUP.md), « Loss of Garage ») | ⬜ |
| Test: Garage rebuilt in a disposable VM from the off-site S3, then an app restored from it | ⬜ |
| Restic password of each cluster also in pass (needed to read the off-site copy) | ⬜ |

Completion criterion: a stateful test app is restored automatically on a rebuilt cluster, and a restore from the
off-site S3 works.

### Phase 3: private apps

| Step | State |
|---|---|
| Migrate from pve-01 to k3s: homepage, gatus, grafana/victoriametrics, open-webui | ⬜ |
| Move ollama out of the cluster (VM `gpu-01`, dedicated GPU) | ⬜ |
| DNS: feature `blocky` (same NixOS config) on **`s3-01`** (bare metal, host IPs `192.168.<vlan>.32` on lan/mgmt/infra; DMZ and IoT use the router `.254`); blocky leaves constellation ([« What stays outside the cluster »](#what-stays-outside-the-cluster)) | ✅ |
| DNS: second instance on **`dns-01`** (small VM on pve-01), its own host IP: both given by the Mikrotik DHCP (option 6), never a shared IP (the service IP `.20` of the registry is one per VLAN). Then restart CoreDNS on the k3s nodes (`kubectl -n kube-system rollout restart deploy coredns`: it reads the name server of the node at startup) | ⬜ |
| **k8s-gateway** in each cluster: answers the hosts of its Ingresses for the chosen domains (`ma-cabane.net` first, others later); blocky forwards these domains to it (conditional), its Nix records keep priority, unknown names fall through to the public DNS. The k3s app names become automatic: `homelab.features.k3s.apps.<app>.publish.dns` is dropped (`publish.menu` stays until homepage moves to k3s) | ⬜ |
| Move to OpenEBS ZFS LocalPV before the important stateful apps (k3s-priv-01 reinstalled root on ZFS, StorageClass `zfs`) | ✅ |
| Wazuh (SIEM): manager, indexer and dashboard in the private cluster, agents on the NixOS hosts and the Proxmox nodes (see Security) | ⬜ |
| OpenBao (free fork of Vault) + External Secrets Operator: dynamic secrets, after CloudNativePG (see Security) | ⬜ |

Completion criterion: each stateful app has a tested VolSync backup.

### Phase 4: public cluster

| Step | State |
|---|---|
| Check the IPv4 of the fiber line (CGNAT?) | ⬜ |
| VM `k3s-pub-01` (VLAN 32), inter-VLAN firewall, DMZ → Garage exception (S3 port) | ⬜ |
| 80/443 forwarding, crowdsec, public DNS | ⬜ |
| First published app | ⬜ |

Completion criterion: the published app is monitored, backed up in `backup-public`, and the public cluster reaches
nothing else inside.

### Phase 5: cloud (optional)

`infra/tofu/hetzner` + machine `k3s-cloud-01`. Completion criterion: a rebuild of `public` or `private` on the cloud
works with the manifests and the off-site backups.

### Ongoing

- **Renovate + CI** from phase 1 on: charts and images in `kubernetes/`, `appImage` pinned on the remote servers,
  monthly `flake.lock`, build of the machines and `clan vars check`.
  - pre-commit CI ✅ (`.github/workflows/pre-commit.yml`, first run green in 41 s): light `devShells.ci` (git, just,
    pre-commit, nixfmt, Python + pyyaml; binary cache only), store cached by `nix-community/cache-nix-action`. One
    check per group of hooks (`alias` of each hook in `.pre-commit-config.yaml`: lint, security, format, kubernetes;
    `local` = docupdate and no-commit-to-branch, never in CI); `just ci [group]` refuses a hook without alias.
    `just precommit-ci [group]` runs the same command as GitHub (`nix develop .#ci -c just ci <group>`). Hook `nixfmt`
    (the style of the repo); files written by tools (`sops/`, `vars/`, `inventory.json`, `*.tfstate`) excluded.
- Disk encryption of the servers (network-bound: Clevis in the initrd + Tang): Tang on the rb4011 router, VLAN infra
  `192.168.244.253:7654` (`infra/network/rb4011/`) 🔧; pilot LUKS + Clevis on k3s-priv-01 (reinstall = phase 1
  rebuild test) ⬜; s3-01: `rpool/crypt` (root, `/var/lib`, `/home`) unlocked in the initrd by Clevis + Tang,
  passphrase over the initrd SSH otherwise (`just s3-unlock`), `/nix` and the Garage blocks in clear
  (machines/s3-01/README.md), reinstalled and unlocked by Tang ✅; SSH unlock tested with Tang stopped ✅. pve-01: encrypted dataset
  `rpool/encrypted` for every guest (storage `local-zfs-enc`), unlocked at boot by the same Tang (Ansible role
  `zfs_encryption`, docs/PROXMOX.md « Encrypted storage ») 🔧, applied without reinstall, VM 101 moved; boot tests to finish.
- Post-quantum sops 🔧: the repo is public, so the encrypted files can be harvested now and decrypted later. The admin
  key `badele` and the clan machine keys except s3-01 and k3s-priv-01 are X25519; a file is as weak as its weakest
  recipient, and `sops updatekeys` keeps the data key (`sops rotate` makes a new one). Done: post-quantum admin key
  `badele-pq` (pass `nix-homelab/age/badele-pq`), only recipient of `infra/proxmox/nodes/*` and `infra/network/*`
  (re-encrypted with `sops rotate` before `zfs_passphrase` and the Tang keys were first committed) ✅. Reduced plan,
  as hangar16, constellation, gagarin and later houston move to k3s (their secrets and machine keys retire with them,
  nothing to migrate):
  - clan user `badele` on `badele-pq` only (`clan secrets users add-key`, check with the PQ key alone,
    `remove-key`, then `sops rotate` on every `vars/**/secret` and `sops/secrets/*/secret`) ✅; the
    `kubernetes/…` rule of `.sops.yaml` on `badele-pq` + Flux, files re-encrypted (`updatekeys` + `rotate`) ✅;
  - soon ⬜: a **new Flux age key** on
    k3s-priv-01 (the current one is in the git history, encrypted for the X25519 `badele`), then the Kubernetes
    sops files re-encrypted for it;
  - at each app migration ⬜: **new** secret values in k3s, never a copy of the old ones (still in the git history);
  - s3-01: new post-quantum machine key and new Garage secrets at its reinstall (`just nixos-rotate-machine-key`) ✅;
  - remaining clan machines (k3s-priv-01, badxps, airlock, cab1e) ⬜: new machine keys (their private keys
    are in the git history encrypted for the X25519 `badele`, even the PQ one of k3s-priv-01) and new
    values for the secrets that matter (passwords, tokens). A new machine key is post-quantum: clan runs the
    `age-keygen` of age ≥ 1.4, post-quantum by default (`docs/ADD-MACHINE.md`, step 4);
  - OpenTofu rule on `badele-pq`, file re-encrypted ✅; new state passphrase (`just tofu-rotate-passphrase proxmox`,
    the old one is in the git history) ⬜;
  - later ⬜: new `root_password` and
    `tofu_api_token` for pve-01; then remove `badele` from `keys.txt` (kept in pass to read the old commits). Its
    anchor is gone from `.sops.yaml` ✅;
  - pre-commit hook `pq-recipients` (group security) ✅: every age recipient must be post-quantum; the classic
    machine keys still in use (houston, constellation, gagarin, airlock, badxps, cab1e) are listed with their reason
    in `.pre-commit-scripts/pq-exceptions.yaml` and give a warning (annotation in the PR), any other classic key
    fails, and so does an entry with no classic key left. It sees recipients only: a PQ key whose private part is in
    the git history encrypted for `badele` (k3s-priv-01) is not caught.
- Additions to s3-01: disk monitoring (`smartd`), ZFS snapshots of `crypt/var-lib`, Garage metrics in VictoriaMetrics.
- Remove `nixpkgs-master` and `nixpkgs-victoriametrics` from the flake, then the `features/*` modules that became
  useless, along phase 3.
- Admin access: today, badxps is on the LAN with a fixed IP (DHCP reservation), and the router opens the
  administration ports of MGMT and INFRA to this IP only. A LAN machine that takes this IP gets the same network
  rights (the SSH key on the YubiKey is still needed). Planned hardening:
  - Mikrotik: static DHCP lease (IP bound to the MAC of badxps) and ARP `reply-only` on the LAN, so that an IP set by
    hand gets no answer;
  - switch: port security on the port of badxps (allowed MAC, the other ports without the admin rights);
  - later if needed: administration WireGuard tunnel (admin access requires a key, no longer an IP; also works from
    outside).
- Pod access to Garage: `k3s-priv-01` lets **every pod** reach `192.168.244.32:443` (`podEgress.allowed`, nftables:
  filters by destination, not by pod); the S3 key of the bucket stays the access control. To restrict it to the
  VolSync movers (label `app.kubernetes.io/created-by: volsync`): egress NetworkPolicies in every namespace, through
  the shared kustomize component `kubernetes/components/volsync/` (docs/K3S-BACKUP.md), with the grist migration ⬜.
- k3s agent mode, once a second physical machine joins a trust level (see « Several physical machines later ») ⬜:
  - feature k3s: `role = "agent"` (today fixed to `server`), `serverAddr`, a join token **per cluster** (shared clan
    var, today one per machine), `nodeLabels` / `nodeTaints` options;
  - agent nodes on the same disko template `zfs-k3s-node` (their own `rpool/k3s`);
  - control plane: 1 server + agents (SQLite) until 3 physical machines; 3 servers (embedded etcd) only then.

### Consequences

- **No stateful app before the end of phase 2** (local and off-site restores proven). The k3s pilot is an assumed
  exception: it-tools has no data.
- **If s3-01 is lost too**: reinstall it (phase 0a), copy the buckets back from the off-site S3 with rclone, then
  resume at phase 1. The clusters never restore directly from the off-site S3 (see « Backup security »).
- DNS is part of the prerequisites as long as it stays on the router. If it moves to s3-01, it is installed with
  phase 0a.

## Choices and reasons

| Choice | Why | Rejected |
|---|---|---|
| **Single-node k3s** | Light (a few hundred MB), the whole Helm/Flux ecosystem, shared base provided (ingress, cert-manager, external-dns) | 3-node cluster: pointless on a single physical host. **Nomad**: BSL license, small ecosystem, no Helm equivalent |
| **Two clusters: public and private**, each in its own VM and VLAN | Strong boundary between what is exposed and the rest: a compromised public cluster has neither network access nor key for the private one | A single cluster with namespaces and NetworkPolicies: weaker isolation, a kernel or k3s flaw exposes everything |
| **OpenTofu** to create the machines | Declarative like Nix: a file says what must exist, `tofu plan` shows the changes before applying them. One provider per hoster, same workflow everywhere | Creation by hand or `qm create` / `hcloud server create` script: enough for 1 machine, but neither state nor plan, and nothing for the surrounding resources (firewall, DNS, S3) |
| **k3s installed by NixOS** (`services.k3s`) | Installation in one command with clan, version pinned in the repo, Flux bootstrap declared in Nix, secrets through clan vars | Talos: very good k8s OS, but one more tool while clan already knows how to install and rebuild |
| **Flux** | Light, native SOPS decryption, driven from the CLI, Renovate understands it | Argo CD: to reconsider if a web interface becomes important |
| **Application backups to S3** (VolSync/restic, CloudNativePG), off-site replication by rclone | Format independent of the hoster: restorable on any k3s, restore declared in Git | vzdump / PBS: data locked into Proxmox. rclone alone: no history. Shared storage (iSCSI): breaks the DMZ isolation. Velero: the objects are already in Git, conflict with Flux |
| **SOPS + age** for the k8s secrets | No infrastructure, same admin key as clan and Proxmox | **OpenBao**: later, only for dynamic secrets (see Security) |
| **Dokploy / Coolify** | — | PaaS based on root Docker, state in their database and not in Git, competing with the shared base. Possibly as a sandbox on a delegated subdomain |

## Layer 1: Proxmox (home hypervisor)

### Automated Proxmox installation (bare metal)

Proxmox officially provides the **automated installation** (since PVE 8.2):
- `infra/proxmox/nodes/<node>/answer.toml.tmpl` describes the keyboard, the timezone, the root password (hashed), the
  SSH keys, the bootstrap network (filter on the MAC), the disk and the filesystem (ZFS), and a `first-boot` hook.
- `just pve-iso <node> <version>` downloads the official ISO (`just pve-download-iso`), validates the answers and
  produces an ISO that installs unattended (`--fetch-from iso`, one ISO per node).
- The **first-boot hook** (`first-boot.sh`) configures the VLAN network, the repositories and the hardware-specific
  settings, with a guard that reverts the network change if the gateway does not answer.

Step-by-step procedure: [docs/PROXMOX.md](docs/PROXMOX.md).

### Node pve-01 (formerly hangar16)

| | |
|---|---|
| Hardware | Dell XPS 15 9530, i7-13700H (14c/20t), 32 GB, NVMe SK Hynix PC801 1 TB, nvidia GPU |
| Network | a single USB NIC Realtek r8152 `4c:ea:41:6a:9a:d1`, renamed `trunk` |
| Storage | single-disk ZFS `raid0` (`rpool`), lz4, ARC max 4 GiB |
| Admin | `192.168.240.16` (mgmt VLAN), web UI `https://192.168.240.16:8006` |

Files: `infra/proxmox/nodes/pve-01/` (`answer.toml.tmpl`, `first-boot.sh`, `secrets.sops.yaml`).

Network: **one Linux bridge per VLAN** on `trunk`, like on the NixOS hosts: `br-lan` (untagged traffic, 254),
`br-mgmt` (240), `br-dmz` (32), `br-infra` (244), `br-iot` (40), each on a `trunk.<id>` subinterface. The VMs choose
their network by the bridge name, without a VLAN tag. The host has a single IP, on `br-mgmt` (an IP on dmz or iot would
expose the UI and SSH there), and IPv6 is disabled (even the link-local addresses, that the kernel would otherwise put
on each bridge). The installation uses a bootstrap IP `192.168.254.16` (untagged), then the first-boot hook switches
to mgmt (`vmbr0.240`, bootstrap network) and reboots; the Ansible `network` role then sets the bridges. A
`pve-net-guard` service checks at the next boot that the mgmt gateway answers. Otherwise it restores the installer
config and reboots.

The first-boot hook also handles the laptop-specific points: it ignores the lid close, disables wifi and bluetooth,
and replaces the enterprise repository with `pve-no-subscription`.

Known limits:
- Single disk: no redundancy. Hence the importance of the backups outside pve-01 (see Data and backups).
- USB NIC: if the adapter is unplugged, the whole network goes down. When it is plugged back, a udev rule runs
  `ifreload -a`, which re-creates the VLAN interfaces in the bridges (tested on 2026-12-26).
- nvidia GPU (RTX 4050 mobile, `10de:28a1`): **dedicated to an ollama VM** (PCI passthrough, vfio-pci). Chosen over
  an LXC for the security of the host: an LXC shares the Proxmox kernel and loads the nvidia driver into it; a VM
  isolates ollama behind the hypervisor, and the host has no nvidia driver. The GPU is alone in its IOMMU group (17),
  passthrough is possible. Drawback: the GPU can no longer be shared with another guest.
- mgmt gateway: `192.168.240.254` (Mikrotik). The DNS (blocky on s3-01, `192.168.240.32`) does not route to the
  Internet.

### Node configuration: Ansible + OpenTofu

Proxmox is a Debian: no declarative configuration in the NixOS way. The configuration is split by level, and **an
object is managed by a single tool only**:

| Level | Examples | Tool | Pace |
|---|---|---|---|
| Bootstrap | minimal network (mgmt IP), repositories, network guard | `first-boot.sh` (ISO) | once, at installation |
| Debian system (files, packages, kernel) | network (one bridge per VLAN), packages, smartd, ZFS ARC, vfio-pci for the GPU, user and token `tofu@pve` | **Ansible** (`infra/proxmox/ansible/`, `just pve-configure <node>`) | at each change, idempotent |
| Proxmox API objects | storages, firewall, apt repositories, PCI mapping of the GPU, metrics export, VMs, LXCs | **OpenTofu**, provider `bpg/proxmox` (`infra/tofu/proxmox`) | `tofu plan` then `apply` |

Points of attention:
- **Token bootstrap**: OpenTofu cannot create the token it uses to connect. Ansible creates the user `tofu@pve`, its
  role and its token, and stores the secret in `infra/proxmox/nodes/<node>/secrets.sops.yaml` (`tofu_api_token`).
  Proxmox shows the secret only once: if it is lost, delete the token and run again.
- Some provider operations require `root@pam` with a password (devices and mounts of an LXC); the root password is
  already in the same sops file. The provider also uses SSH to upload files (cloud-init snippets).
- The `Tofu` role does not grant `Permissions.Modify` nor user management: the rights stay managed by Ansible.
- Rejected: **proxmox-nixos** (experimental, unofficial, for the hypervisor everything depends on), **everything in
  Ansible** (neither state nor plan for the VMs), **everything by reinstallation** (each setting would stop all the
  VMs).

## Layer 2: machines (OpenTofu)

OpenTofu creates the empty machines, whatever the hoster. It replaces the current `terraform/` folder (whose committed
`terraform.tfstate` must be moved out of the repo).

```
infra/tofu/
├── proxmox/               # provider bpg/proxmox: VM k3s-priv-01 (done), k3s-pub-01, VM dns-01, VM gpu-01, VM firewall
└── hetzner/               # provider hcloud: server k3s-cloud-01, firewall, S3 bucket (optional)
```

Each folder describes its machines in a table (`local.vms` for Proxmox: id, CPU, RAM, disk, IP), one entry per
machine. No shared module as long as there is a single hoster. Details:
[infra/tofu/proxmox/README.md](infra/tofu/proxmox/README.md).

| | Proxmox (home) | Hetzner (cloud) |
|---|---|---|
| Provider | `bpg/proxmox` (API token created on the node) | `hetznercloud/hcloud` (API token of the project) |
| Machine | UEFI VM, virtio disk on `local-zfs-enc` (encrypted), **a single** NIC, on the bridge of its VLAN (`br-<vlan>`), fixed MAC; the other VLANs go through the router; boots on a Debian cloud image (cloud-init: SSH key, fixed IP), replaced by clan | x86 cloud server, base Debian image (replaced by clan) |
| Around | VM `dns-01`, VM `gpu-01` (ollama), pools, VM firewall | Hetzner firewall, private network, public DNS, Object Storage / Storage Box for the backups |
| Output | IP of the machine (`just tofu proxmox output vms`) → `clan machines install` | same |

Rules:
- **OpenTofu state never in clear text**: `terraform.tfstate` is encrypted by OpenTofu itself (AES-GCM, passphrase in
  `infra/tofu/<hoster>/secrets.sops.yaml`) and committed. No S3 backend: the rebuild only depends on Git and the admin
  key. The provider tokens are in sops files (same admin key).
- Push only: `just tofu <hoster> plan` then `just tofu <hoster> apply`. A plan is reviewed before being applied.
- OpenTofu **only** creates and deletes machines and hoster resources. Everything inside the machine belongs to clan,
  everything inside the cluster belongs to Flux.

## Hosters: Proxmox or cloud

Only layer 2 changes. NixOS, k3s and Flux are identical. The cloud is **not** the main target (the public services
are on the fiber line, see Public and private clusters): it is used for **disaster recovery** and **off-site
backups**.

| Topic | Home Proxmox | Hetzner | How to absorb it |
|---|---|---|---|
| **Disk / boot** | UEFI VM, virtio disk | `/dev/sda`, BIOS or UEFI depending on the server type | One disko config per hoster, or a hybrid BIOS+EFI layout |
| **Network** | VLANs, private IP, behind the ISP box | exposed public IP | NixOS firewall + Hetzner firewall: only 80/443 public; **API 6443 and SSH through Tailscale/NetBird only** |
| **DNS** | blocky + internal DNS | public DNS | external-dns, one provider per cluster |
| **Certificates** | cert-manager DNS-01 | identical | No difference |
| **Load balancer** | Traefik + klipper (k3s) | identical, on the public IP | Hetzner load balancer useless with a single node |
| **Storage** | `local-path` on ZFS | `local-path` on the local disk | Identical; Hetzner CSI optional |
| **Backups** | VolSync (restic) → S3 | identical | No difference: same format, restorable from one hoster to the other |
| **GPU** | VM `gpu-01` (ollama, passthrough) | none | ollama stays at home |
| **CPU** | x86_64 | x86 or ARM | Stay on x86 at first (ARM: multi-arch images, aarch64 builder) |

Principles:
- **No cluster spread** between home and cloud (latency, network, etcd): each cluster lives on a single site.
- **Disaster recovery**: if pve-01 goes down, `public` and/or `private` can be brought back up on the cloud with the
  same manifests and the same backups. The cloud server may only exist for the time of the recovery.
- **Off-site backups**: the cloud (Object Storage, Storage Box) can host the backups of the home.

## Public and private clusters

Two independent single-node k3s, each in its own VM on pve-01, on different VLANs thanks to the per-VLAN bridges of
Proxmox (`br-dmz`, `br-infra`). Later, the public cluster can move to a dedicated physical machine without changing
anything after layer 2.

| | `k3s-pub-01` | `k3s-priv-01` |
|---|---|---|
| VLAN | 32 (dmz) | 244 (infra), reachable from the lan through the router (443) |
| Exposure | 80/443 from the Internet (port forwarding on the router) | None, reachable from the lan |
| Content | Published apps, crowdsec, SSO if public apps need it | Internal apps, monitoring, internal SSO |
| DNS | external-dns → **public DNS** (+ DDNS if the IP is not fixed) | external-dns → internal DNS |
| Certificates | cert-manager (DNS-01 or HTTP-01) | cert-manager DNS-01 (wildcard) |
| Protection | crowdsec (Traefik bouncer), rate limiting, security headers, forward-auth | Pod Security, NetworkPolicies |
| Data | Nothing sensitive | Everything else |
| age key | Its own: can **not** decrypt the secrets of the private one | Its own |
| VM size | Small (4–6 GB) | Bigger (12–16 GB) |

### Network plan

- **One NIC per machine, in the VLAN of its role** (`k3s-priv-01` in INFRA 244, `k3s-pub-01` in DMZ 32). The other
  VLANs are reached through the router (Mikrotik, `.254` in each VLAN), which filters between VLANs; each host also
  has its own firewall. A machine with several NICs is the exception (Proxmox, which carries every VLAN for its VMs).
- **Administration**: the admin workstation (badxps) is on the LAN with a fixed IP; the router opens the
  administration ports of MGMT and INFRA to this IP only, and the hosts accept SSH from it only (`adminSources`).
  Planned hardening: see « Ongoing ».
- Today constellation and badxps still have an IP in every VLAN; the target is a single IP each (router rules
  first).

### Network flows

| Flow | Allowed | Why |
|---|---|---|
| Internet → public 80/443 | ✓ | Only opening to the outside |
| Internet → private, mgmt, lan | ✗ | Nothing else is exposed |
| **public → private / lan / mgmt** | ✗ **never** | A compromised public cluster must not be able to bounce |
| private / mgmt → public | ✓ | Administration (SSH, API 6443) and monitoring |
| public → Internet | ✓ | Images, ACME, Git (Flux) |
| private → Garage (S3, 3900) | ✓ | Backups |
| **public → Garage (S3, 3900)** | ✓ **only exception** | Backups of the public one, with credentials limited to its bucket. Nothing else towards the inside |
| Garage → Internet | ✓ | Off-site copy (rclone) |

Enforced at three levels: **inter-VLAN firewall of the router** (the DMZ initiates nothing towards the other VLANs),
**Proxmox firewall** of the VM (declared in OpenTofu), **NixOS firewall** of the VM.

Consequences:
- **Monitoring in pull mode**: VictoriaMetrics (private) reads the metrics of the public one, never the other way.
- **Data**: if a public app needs internal data, the private one **pushes** them to the public one.
- The repo contains the manifests of both clusters. The Flux of the public one has a read-only Git key and cannot
  decrypt the secrets of the private one.

### Fiber side (to check)

- **Public IPv4 or CGNAT**: with CGNAT, port forwarding is impossible and a tunnel would be needed.
- **Fixed or dynamic IP**: if dynamic, DDNS (external-dns or a dedicated service).
- **Personal IP exposed** to scans and DDoS. Alternative not chosen for now: tunnel (Cloudflare Tunnel or a small
  VPS relaying through WireGuard).

### In the repo

```
machines/
├── k3s-pub-01/            # VM disko + VLAN 32 network + k3s feature
├── k3s-priv-01/           # VM disko + INFRA network + k3s feature
└── k3s-cloud-01/          # (optional) Hetzner disko + public network
modules/nixos/features/k3s/  # shared feature: k3s version, network ranges, isolation, token, Flux bootstrap
kubernetes/
├── infra/  apps/          # shared
└── clusters/
    ├── public/            # crowdsec, public external-dns, published apps
    └── private/           # monitoring (pull towards public), internal apps
```

Each cluster points Flux to its `clusters/<name>` folder. This folder uses `infra/` and `apps/` and applies kustomize
patches to them (domains, DNS provider, apps enabled or not). For a recovery on the cloud, `k3s-cloud-01` points to
`clusters/public` or `clusters/private`.

### Several physical machines later

Rule: **one cluster per site and per trust level**, never several single-node clusters for the same level. A new
local machine joins the cluster of its trust level as an **agent** (`role = "agent"`, `serverAddr`, `tokenFile`; agent
mode of the feature: « Ongoing » ⬜). To reserve a machine for a use (GPU, storage…), use **labels and taints**
(`services.k3s.nodeLabel` / `nodeTaint`), not one more cluster: the jobs choose their node (`nodeSelector`,
`tolerations`).

Storage without network storage: each node has its own `rpool/k3s` (ZFS LocalPV). A stateful app stays on the node
of its PVC; the stateless jobs run on any node. To move a stateful app, or to recover it when its node is down:
backup, then restore on the other node (VolSync, docs/K3S-BACKUP.md), losing at most what was written since the last
backup. Control plane: 1 server + agents until 3 physical machines (a 2-server etcd is worse than 1). Several nodes
on the same physical machine bring no resilience. A disposable **lab** cluster remains possible to test the
upgrades.

## Layer 3: NixOS base

- **Stable branch** (`nixos-26.11`) for every machine, with a `nixpkgs-unstable` overlay for the few packages that
  must move faster. Upgrade procedure: [docs/NIXOS-UPGRADE.md](docs/NIXOS-UPGRADE.md).
- `flake.lock` updated about once a month, in a PR, validated by the CI (`nix build` of the machines).
- The `nixpkgs-master` and `nixpkgs-victoriametrics` inputs disappear as the apps concerned move into k3s.
- **clan** stays the tool for installation and secret management. **comin** (GitOps pull for NixOS) is an option for
  the hosts that should update themselves (remote servers).

### NixOS machines and their role

| Machine | Role |
|---|---|
| VM `k3s-pub-01`, VM `k3s-priv-01` (on pve-01), `k3s-cloud-01` (optional) | Single k3s node of each cluster: OS, network, firewall, k3s version, Flux bootstrap |
| `s3-01` (HP MicroServer N40L, bare metal) | Garage (backups + capped test buckets) + off-site `rclone sync`. No application workload (see Data and backups). blocky (DNS, survives a pve-01 outage) and candidate for a gatus probe of pve-01 |
| `dns-01` (VM) | second blocky instance (the first on s3-01), outside the cluster so that name resolution survives a k3s outage |
| VM `gpu-01` | Dedicated nvidia GPU (passthrough), ollama (open-webui can go into k3s) |
| Remote servers | NixOS + clan (+ comin), apps in rootless podman (`mkRootlessPodmanService`, AGENTS.md) |
| Workstations | NixOS + home-manager, unchanged |

### comin and clan vars: how the host gets its secrets

The repo uses the **sops backend** of clan:
- The secrets are in `vars/per-machine/<m>/<generator>/<file>/secret`, encrypted for the public age key of the
  machine (`sops/machines/<m>/key.json`).
- The **private** age key is put on the machine by `clan machines install` (`/var/lib/sops-nix/key.txt`). It never
  goes over the network again.
- At activation, sops-nix decrypts locally.

Comin therefore has **nothing special to fetch**: it clones the repo, the encrypted secrets are in it, and the machine
decrypts them by itself. Three conditions:
1. **The generators do not run on the host.** They run on the admin workstation (`just nixos-install` /
   `just nixos-update` generate the missing vars before deploying), and the encrypted result is committed *before*
   the push. Safeguard: `clan vars check <m>` in CI or as a pre-commit hook.
2. **Shared vars** (`vars/shared/...`): each consuming machine must be listed in
   `vars/shared/<gen>/<file>/machines/`. `clan vars generate <m>` takes care of it.
3. **Stay on the sops backend.** The `password-store` backend requires a `clan vars upload` in push mode.

Private repo: comin (and Flux) need a read-only deploy key, declared as a clan var.

Proxmox is not NixOS, so it has no clan vars. Its secrets are in **sops + age**, one file per node
(`infra/proxmox/nodes/<node>/secrets.sops.yaml`), with the post-quantum admin key `badele-pq` (rule in `.sops.yaml`).

## Layers 4 and 5: k3s + Flux + Helm

### k3s installed by NixOS

The `services.k3s` module of nixos-26.11 provides everything needed (checked in the sources): `package` (`k3s_1_34`
to `k3s_1_37`, default `k3s_1_36`), `tokenFile`, `disable`, `extraFlags`, `nodeIP`, `manifests` (YAML applied
automatically), `autoDeployCharts` (Helm charts declared in Nix), `images` (preloaded images),
`gracefulNodeShutdown`.

Implemented by the [k3s](docs/features/k3s.md) feature (`modules/nixos/features/k3s/`):

```nix
# machines/k3s-priv-01/configuration.nix
homelab.features.k3s = {
  enable = true;                          # services.k3s, pinned k3s_1_36, token in clan vars
  clusterCidr = "10.42.0.0/16";           # ranges specific to each cluster
  serviceCidr = "10.43.0.0/16";
  apiAllowedSources = adminSources;       # 6443: admin workstation only
  ingressAllowedSources = [ "192.168.254.0/24" "192.168.244.0/24" ];
  flux = {                                # bootstrap: only Flux is installed by Nix
    enable = true;                        # manifests of `flux install --export` (fluxcd from nixpkgs)
    url = "https://github.com/badele/nix-homelab";
    path = "./kubernetes/clusters/private";
  };
};
```

Single node, so things are simplified:
- k3s database: **SQLite** (not etcd);
- storage: **`local-path`** (provided by k3s) on the VM disk, btrfs subvolume `@k3s-storage`, no Longhorn;
- load balancer and ingress: **klipper + Traefik** provided by k3s.

Rules:
1. **No secret in `manifests` or `values`**: they end up in the `/nix/store`, readable by everyone. The age key of
   Flux is created in the cluster by a systemd service started after k3s
   (`kubectl create secret generic sops-age --from-file=…` from the clan vars file).
2. **Nix only starts Flux.** cert-manager, the apps, etc. are managed by Flux. Otherwise Nix and Flux fight over the
   same resources and the coupling with `flake.lock` comes back.
3. **k3s upgrade**: change `package` in the repo, one minor version at a time (1.36 → 1.37), then deploy.
4. **Firewall**: 6443 (API) from the admin workstation only, 80/443 (ingress) from the allowed networks only; pods
   reach only 6443 and 10250 on the node (details: [docs/features/k3s.md](docs/features/k3s.md), « Network
   isolation »).

### Using a cluster

kubectl and k9s from the admin workstation, for reading and troubleshooting; the changes go through Git (Flux). One
kubeconfig per cluster in `~/.kube/<node>.yml` (`just k3s-kubeconfig <node>`). Procedure:
[docs/K3S-ACCESS.md](docs/K3S-ACCESS.md).

### What Flux manages

Tree (in place: `clusters/private`, `infra/base`, `components/volsync`, `features/{it-tools,grist}`; details and
procedures: [docs/FLUX.md](docs/FLUX.md)):

```
kubernetes/
├── clusters/<c>/    # Kustomizations infra then apps (dependsOn)
├── infra/           # shared base
│   ├── cert-manager/        # wildcard certificate *.ma-cabane.net (DNS-01)
│   ├── external-dns/        # DNS records from the Ingresses
│   ├── cloudnative-pg/      # Postgres operator
│   ├── volsync/             # PVC backups (restic → S3)
│   └── monitoring/          # VictoriaMetrics, Grafana, gatus
├── components/      # reusable parts of a feature: volsync (backup and restore of its data)
├── features/<app>/  # an application, like a NixOS feature: manifests + options.yaml
└── apps/<c>/<app>-<NN>/     # an instance: ks.yaml (options) + its secrets
```

Like `modules/nixos/features/<app>` and `homelab.features.<app> = { … }` in a machine: the feature is written once,
each cluster instantiates it (`grist-01`, `grist-02`… one namespace, one volume, one backup repository each).
`just k8s-check` (pre-commit) checks the instances against the options of their feature.

The **shared base** is provided by the ecosystem: ingress (Traefik), certificates (cert-manager), DNS (external-dns),
network isolation (NetworkPolicies, supported by k3s). An app declares its domain in its `Ingress`, the rest follows.

Charts: the **official** charts are used when they exist (cert-manager, CloudNativePG, VictoriaMetrics, Grafana,
authentik…). For the apps without an official chart or with an abandoned one, the generic **bjw-s `app-template`**
chart is used.

### Update chain of an app

| Step | What happens |
|---|---|
| 1. Renovate | Detects a new version (chart or image) and opens **one PR per app**. `flake.lock` is not touched. |
| 2. CI on the PR | `helm template` / `kustomize build` + `kubeconform` (manifest validation), `flux diff` if possible. |
| 3. Merge | Automatic for patches, manual review for minors and majors (read the release notes of the chart). |
| 4. Flux | Reconciles the cluster with `main`. Only the app concerned is redeployed. |
| 5. Check | Readiness probes, gatus probe. If there is a problem: `git revert`, Flux goes back to the previous version. |

Assumed limit: unlike Nix, many errors only show up at runtime. The CI (`kubeconform`) and the probes compensate part
of it.

### What stays outside the cluster

- **DNS (blocky)**: if k3s goes down, name resolution must keep working. Not a pod (not even a DaemonSet): the nodes
  are VMs of the same pve-01 (one failure domain), k3s needs DNS to start (images, ACME), and port 53 on the node needs
  `hostNetwork`. One NixOS feature `blocky` instead, enabled on heterogeneous hosts (VM `dns-01` on pve-01, bare metal
  `s3-01`, later any NixOS host): same config, distinct failure domains. The cluster only publishes its own names,
  through k8s-gateway.
- **ollama**: in a VM with the dedicated GPU (passthrough). The nvidia GPU plugin of k8s may come later.
- **Remote servers**: NixOS + rootless podman + comin, with images pinned as `tag@digest` and Renovate (regex on
  `appImage`).

### Splitting into instances: when to separate

Trade-off between the RAM of pve-01 and isolation: **one instance per domain (exposure, criticality, hardware),
several services per instance.** Neither a single machine (one update, one outage and one flaw shared by every
service, global rollback), nor one VM per service (~0.5 GB and one more clan machine each time). The density comes
from **k3s**: the apps of a cluster share a kernel, but are updated and rolled back one by one (Flux/Helm), with their
own RAM and CPU limits.

Separate only for a real reason:

| Reason to separate | Example |
|---|---|
| Different exposure (VLAN, Internet) | `k3s-pub-01` (dmz) / `k3s-priv-01` |
| Must survive the outage of the others | DNS, minimal monitoring (outside k3s) |
| Special hardware | ollama (GPU) |
| Very different or unpredictable resource needs | ollama (RAM, GPU) |
| Different life cycle | app updated every week, next to the base that moves every month |

Without any of these reasons, the app goes into the k3s cluster of its exposure. No new NixOS VM grouping
`modules/nixos/features/*` apps outside k3s: that would be the coupling of the single machine.

Planned instances on pve-01 (32 GB):

| Instance | Type | Content | RAM (indicative) |
|---|---|---|---|
| Proxmox host + ZFS ARC | — | — | ~6 GB |
| `k3s-priv-01` | NixOS VM (VLAN 244, INFRA) | every internal app | 8 to 10 GB |
| `k3s-pub-01` | NixOS VM (VLAN 32) | published apps | 3 to 4 GB |
| `gpu-01` | NixOS VM + GPU (passthrough) | ollama alone | 6 to 8 GB (the RTX 4050 has 6 GB of VRAM) |
| `dns-01` | NixOS VM (small) | blocky (DNS), possibly a gatus probe | 0.5 to 1 GB |

Total: 24 to 29 GB. Tight but workable: KSM (enabled by default on Proxmox) merges the identical pages of the NixOS
VMs, and ballooning allows adjustments. VM for `dns-01` too: same install path as every NixOS machine (OpenTofu, then
`clan machines install` by kexec, which an LXC cannot do), for a small memory cost.

## Data and backups

Detailed procedures (repository layout, restore, moving an app between nodes or clusters, Postgres, rebuild):
[docs/K3S-BACKUP.md](docs/K3S-BACKUP.md).

Principle: **no backup at the hypervisor level** (vzdump / Proxmox Backup Server). They would lock the data into
Proxmox. The backups are done **at the app level, to S3**, so that they can be restored on any k3s: Proxmox, Hetzner
or other. The k3s VMs are **disposable**: OpenTofu then clan recreate them, Git recreates the apps, S3 recreates the
data.

### Live storage: local to each cluster

- **`local-path`** (provided by k3s): each PVC is a folder on the VM disk. Simple, portable, no component to add.
- **No storage shared between the clusters**: an iSCSI from the Proxmox host would force the public cluster (DMZ) to
  connect towards the inside, and would tie the data to Proxmox again. Hetzner volumes are only reachable from
  Hetzner. Between home and cloud, the latency forbids it anyway.
- **Portability** comes from the backups, not from a shared storage.

Limit of `local-path`: no **snapshots**. VolSync would copy the volume while the app runs (`copyMethod: Direct`),
with no consistency for SQLite or embedded databases: `local-path` only holds data that is not backed up.

Data to back up: **OpenEBS ZFS LocalPV** (StorageClass `zfs`), one dataset per PVC under `rpool/k3s`, every k3s node
being root on ZFS on a single disk (disko template `zfs-k3s-node`, also on Hetzner or bare metal). CSI snapshots:
VolSync copies a frozen, crash-consistent state. Postgres still goes through CloudNativePG.

### Backups: restic, then rclone

```
k3s-priv-01 ──VolSync (restic)──► Garage (local S3) ──rclone sync──► off-site S3
k3s-pub-01  ──VolSync (restic)──►       │                                  │
Postgres    ──CloudNativePG─────►       │                                  │
                      fast restore ◄────┘           disaster recovery ◄────┘
```

| Role | Tool | Why |
|---|---|---|
| Back up the volumes | **VolSync, restic mover** | Snapshots (history), deduplication, encryption, retention (`keep-daily`, `keep-weekly`…), integrity check |
| Back up Postgres | **CloudNativePG** (Barman Cloud) | Continuous backup (WAL), point-in-time restore |
| Local S3 | **Garage** (NixOS `services.garage`) on **s3-01**, a machine separate from pve-01 | Fast day-to-day restores |
| Off-site copy | **rclone sync** (systemd timer on the Garage machine) to a remote S3 (Hetzner Object Storage, Backblaze B2…) | Survives the loss of the home, source of a recovery on the cloud |

Why **restic and not rclone** for the backup: rclone **copies the current state**. If an app corrupts its data, or if
a ransomware encrypts them, the next sync overwrites the healthy copy. restic keeps the history. rclone is used for
what it does well: replicating the restic repositories (immutable files) off-site. If a backend is not supported
natively by restic, restic can use rclone as a transport (`restic -r rclone:<remote>:<path>`).

No Velero: with GitOps, the manifests are already in Git. Only the data need to be backed up.

### Automatic restore on a new cluster

VolSync provides **volume populators**: a PVC declared with `dataSourceRef: { kind: ReplicationDestination, … }` is
filled from the last restic backup **before** the app starts. On a rebuilt cluster, Flux recreates the PVCs, which
restore themselves.

The populator relies on a snapshot of the restored volume: method of the `zfs` PVCs, validated by the pilot. The
direct restore into an existing PVC (`destinationPVC`) stays possible ([docs/K3S-BACKUP.md](docs/K3S-BACKUP.md)).

One condition for the restore to work: **no secret that data depends on is generated in the cluster** (database
password, app encryption key). They are all in Git (sops). Details in [docs/K3S-BACKUP.md](docs/K3S-BACKUP.md).

### Backup security

- **One bucket, one set of credentials and one restic password per cluster**, in the sops secrets of the cluster. The
  public one can neither read nor write the backups of the private one.
- The clusters do **not** have the credentials of the off-site S3. Only the Garage machine has them (clan vars). A
  compromised cluster cannot touch the off-site copy. Also during a recovery: Garage is rebuilt and its buckets copied
  back from the off-site S3, the clusters keep pointing to Garage (otherwise their backups would go to the off-site
  copy, deleted by the next `rclone sync`).
- If possible: **retention lock** (object lock) on the off-site S3.
- The public cluster (DMZ) needs a **precise network exception** to reach Garage: DMZ → Garage, S3 port only.
  Otherwise, the public one backs up directly to the off-site S3, with its own bucket.

### Testing

A backup that was never restored does not count: a full rebuild test (QEMU VM or test Proxmox) is to be done once or
twice a year, including a restore from the **off-site** S3.

### S3 storage machine: s3-01

| | |
|---|---|
| Hardware | HP ProLiant MicroServer **N40L (Gen7)**: AMD Turion II Neo (2 cores, 1.5 GHz), 8 GB DDR3, legacy BIOS only, 4 × 3.5" bays |
| OS | NixOS installed directly (`clan machines install`), without Proxmox. Root on ZFS (`templates/disko/zfs-root-mirrored-esp`), GRUB on each disk |
| Network | Trunk + lan/mgmt/infra bridges, IP `192.168.<vlan>.32` (`machines/s3-01/networking.nix`) |
| Services | Garage 2.x (single node, `replication_factor = 1`, [docs/features/garage.md](docs/features/garage.md)) behind Caddy; to come: off-site `rclone sync` timer, ZFS snapshots |
| Disks | 2 × 2 TB in a ZFS **mirror** (ST2000DM001 and ST2000DM008, the latter SMR: slow resilver), ARC limited to 3 GiB |

The CPU is slow: Garage compression is disabled (the restic repositories are already compressed) and the deployments
are preferably built on another machine (`--build-host`).

ZFS layout depending on the disks (single-node Garage does no redundancy: ZFS protects against a disk failure):

| Disks | Layout | Usable capacity | Tolerates |
|---|---|---|---|
| 2 identical | **mirror** | 1 disk | 1 failure |
| 4 identical | **RAIDZ2** (recommended for backups) | 2 disks | **any** 2 failures |
| 4 identical | 2 mirrors (« RAID10 ») | 2 disks | 1 failure per mirror. Faster, grows by pairs |
| 4 of different sizes | mirrors by pairs of the same size | sum of the smallest of each pair | 1 failure per mirror |

RAIDZ1 is rejected: with large disks, a second failure during the resilver loses everything. Before trusting old
disks: `smartctl -a` and a long test (`smartctl -t long`).

Reminder: RAID protects against a disk failure, not against a mistake or a disaster. The real second copy is the
off-site S3.

Rule: **the backup machine runs no application workload.** No k3s on it: Garage in k3s would create a circular
dependency (no backups anymore when the cluster is broken), and a k3s node would expose all the backups to a
compromised app. Only native NixOS services, light and without critical data (DNS, monitoring probe of pve-01), may
run next to it.

**Test buckets**: `s3-01` is also used as an S3 to test projects, without putting the backups at risk:

| Safeguard | How |
|---|---|
| Quota per test bucket | maximum size (e.g. 50 GB), total of the test quotas capped (e.g. 400 GB) to keep room for the backups |
| One key per project | a test key only has rights on its buckets, never on `backup-*` |
| Prefixes | `backup-*` for the backups; `test-<project>` for the rest (can be emptied without fear) |
| No off-site copy | `rclone sync` only copies `backup-*` |
| Fill alert | beyond 80 % usage, once the Garage metrics are in VictoriaMetrics |

If the tests become heavy or frequent: a disposable S3 in `k3s-priv-01` rather than on `s3-01`.

**To decide**: the off-site S3 provider. Move to 4 disks (RAIDZ2) if the capacity becomes insufficient.

## Rebuild

Same order as the build (see « Build phases »). To rebuild from scratch, only three things must exist outside pve-01:

| What | Where | Content |
|---|---|---|
| **Git** | GitHub or a forge outside pve-01 | Proxmox, OpenTofu, NixOS, k3s, Flux, every app |
| **Admin age keys** | Admin workstation + offline copy (paper, YubiKey, safe, pass) | `badele-pq` (post-quantum): every sops file (clan vars, Proxmox, network, OpenTofu, Flux); `badele` (X25519): kept to read the git history only |
| **Backups** | Storage outside pve-01 | App volumes, Postgres databases (and OpenTofu state if S3 backend) |

Crash recovery, by layer (README, « Stack »): a layer starts only once the previous one is checked.

| Layer | Action | Tool | Indicative duration |
|---|---|---|---|
| 0 | Admin workstation: clone the repo, devshell, age keys from pass (`badele`, `badele-pq`: [docs/INIT-CLAN-SETUP.md](docs/INIT-CLAN-SETUP.md)), YubiKey | git, pass | ~15 min |
| 0 | Network: Mikrotik routers (VLANs, firewall, DNS); configured by hand today, no RouterOS export in the repo yet ⬜ | RouterOS | depends |
| 0 | **Tang** on the rb4011: `container` package, `network.rsc`, `just mikrotik-tang-image` / `upload`, `tang.rsc` (same keys from sops: the servers unlock without being bound again) | RouterOS, just ([infra/network/rb4011](infra/network/rb4011/README.md)) | ~20 min |
| 1 | s3-01 (Garage), then its buckets from the off-site S3 if its disks are lost | `clan machines install`, rclone | depends on the volume |
| 1 | Proxmox: install, `pve-configure` (encrypted dataset, sealed against Tang) | Unattended ISO, Ansible ([docs/PROXMOX.md](docs/PROXMOX.md)) | ~15 min |
| 2 | Create the empty machines | OpenTofu (`bpg/proxmox` or `hcloud`) | ~2 min |
| 3 | Install NixOS + k3s | `clan machines install` (`just nixos-install`) | ~10 min |
| 4 | Flux redeploys the shared infrastructure from Git | `manifests` (Flux bootstrap) | ~10 min |
| 5 | Flux redeploys the apps; restore the data from Garage | VolSync (populator or direct restore), CloudNativePG `recovery` ([docs/K3S-BACKUP.md](docs/K3S-BACKUP.md)) | depends on the volume |

Tang down and no time to rebuild it: every encrypted server can be unlocked with its passphrase (sops), e.g.
`just pve-unlock <node>`.

Target: a `just rebuild <cluster>` recipe chaining layers 2 to 4 (`tofu apply` in the right folder, then
`clan machines install`).

## Security

- **Secrets**: SOPS + age everywhere (clan vars, Proxmox, Flux), a single admin key to protect.
- **OpenBao** (free fork of Vault): not at first. It is sealed at each restart (manual unseal or KMS), its own boot
  secrets must be stored elsewhere, and it is one more critical stateful service. To introduce (through External
  Secrets Operator) only for **dynamic secrets**: temporary database credentials, internal PKI (would replace
  step-ca), SSH certificate authority.
- **Public / private separation**: two clusters, two VLANs, two age keys, no flow from the public one towards the
  inside (see Public and private clusters).
- **Cluster**: Pod Security Standards (`baseline` enforced, `restricted` as a warning), NetworkPolicies, non-root
  `securityContext` in the Helm values. The k3s API and SSH are only reachable from the admin workstation.
- **Public cluster**: crowdsec, rate limiting, Renovate updates with priority.
- **Detection**: **Wazuh** (SIEM): logs, file integrity, vulnerabilities and configuration audit of the hosts, through
  an agent on each NixOS host and Proxmox node. Stateful and heavy (the indexer is OpenSearch, a few GB of RAM):
  in phase 3, once the PVC backups are proven. The trivy and kubescape scans stay for the manifests and images.
- **SSO**: authentik (or equivalent) as forward-auth on the ingress for the apps without their own authentication.

## Files involved

- New: `kubernetes/**` (Flux, infra, apps, public/private clusters), `modules/nixos/features/k3s/`,
  `machines/k3s-pub-01/`, `machines/k3s-priv-01/` (and optional `machines/k3s-cloud-01/`), `rclone sync` on
  `machines/s3-01/`, `infra/tofu/**` (modules, proxmox, hetzner), `renovate.json5`, CI workflow (build of the machines,
  `clan vars check`, `kubeconform`, `tofu validate`), `infra/proxmox/**` (already started).
- Changed: `flake.nix` (removal of the app nixpkgs inputs along the migration), `machines/flake-module.nix` (new
  machines), `.sops.yaml` (rule for `kubernetes/**/*.sops.yaml`).
- To remove along the migration: `terraform/`, the `modules/nixos/features/*` modules migrated into k3s.

## Verification

- **k3s pilot**: from a blank VM, `clan machines install` is enough to get a cluster where Flux is `Ready` and
  it-tools answers in HTTPS on its domain (valid cert-manager certificate).
- **GitOps**: a merged Renovate PR on it-tools is deployed without intervention, and no other app is redeployed
  (`flux get helmreleases -A`).
- **CI**: a PR with an invalid manifest fails before the merge.
- **Rebuild**: destruction of the VM, then steps 2 to 5. The apps come back with their data.
- **OpenTofu**: `tofu plan` without changes after an `apply` (no drift), and a machine destroyed then recreated gets
  the same IP / MAC.
- **Public cluster**: from outside, only 80/443 answer (`nmap`). From the VM `k3s-pub-01`, no connection to the lan,
  mgmt or `k3s-priv-01` succeeds. From the lan, the API 6443 of the public one is reachable.
- **Cloud**: from an empty Hetzner project, `just rebuild cloud` brings back a cluster where only 80/443 are publicly
  reachable.
- **Proxmox**: see [docs/PROXMOX.md](docs/PROXMOX.md).
