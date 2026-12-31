<div align="center">
<h1>
<img src="./docs/imgs/nix-homelab-logo.png"/>
</h1>
<h3 align="center"><strong>Centralize the configuration of your immutable NixOS machines</strong></h3>
<p>
My personal homelab infrastructure, fully managed from Git: machines with
<a href="https://nixos.org">NixOS</a> and <a href="./docs/clan.md"/>Clan</a>, applications with
Kubernetes (k3s + Flux). This repository contains all configurations for my
servers, desktops, and network devices.
</p>
<p align="center">
<a target="_blank" href="https://github.com/badele/nix-homelab">Home</a> | <a target="_blank" href="docs/all-features.md">All homelab features</a> | <a target="_blank" href="https://labrique.ma-cabane.eu/">Public Server</a> | <a target="_blank" href="https://lampiotes.ma-cabane.eu/d/2cd7b23e-e05f-4c13-99aa-bbc1e323337c/attack?var-interval=1h&orgId=1&from=now-24h&to=now&timezone=browser&refresh=1m">Grafana Dashboard</a>
</p>
</div>

---

### What is this?

This is a hybrid NixOS + Kubernetes homelab setup that manages:

- **Servers**: Public VPS (Hetzner, Infomaniak), physical servers, Raspberry Pi
- **Desktops**: Personal laptops and workstations

Everything is declarative, reproducible, and version-controlled whenever
possible.

### 🧱 Stack

<p align="center">
<img src="./docs/imgs/stack.svg" alt="Homelab stack, in rebuild order: prerequisites, bare metal, machines, operating system, platform, applications" width="800"/>
</p>

Read from top to bottom: it is the **rebuild order after a crash**. Each layer
is built by the tools of the layers above it, from Git:

| Layer | Tools | Depends on | Doc |
|---|---|---|---|
| **0. Prerequisites** | Git repository; admin workstation (age keys `badele` and `badele-pq`, YubiKey SSH key, devshell); Mikrotik routers (VLANs, firewall, DNS); **Tang** on the rb4011 router (disk unlock); off-site S3 | nothing: restored by hand (pass, offline copy, RouterOS scripts) | [INIT-CLAN-SETUP](./docs/INIT-CLAN-SETUP.md), [rb4011](./infra/network/rb4011/README.md) |
| **1. Bare metal** | Proxmox VE (unattended ISO, Ansible, encrypted dataset unlocked by Tang); **Garage** S3 backups on `s3-01` (NixOS); NixOS directly on servers, laptops, Raspberry Pi | 0 (Tang, keys, network); Garage from the off-site S3 | [PROXMOX](./docs/PROXMOX.md), [Garage](./docs/features/garage.md) |
| **2. Machines** | OpenTofu creates the empty VMs on Proxmox (later Hetzner Cloud) | 1 (Proxmox, storage `local-zfs-enc`) | [PROXMOX-VM](./docs/PROXMOX-VM.md) |
| **3. Operating system** | NixOS, clan (install and update), disko (disks), sops / age (secrets) | 2 | [ADD-MACHINE](./docs/ADD-MACHINE.md) |
| **4. Platform** | k3s (installed by NixOS), Flux (GitOps), Helm, Traefik, Renovate | 3 | [k3s](./docs/features/k3s.md), [K3S-ACCESS](./docs/K3S-ACCESS.md) |
| **5. Applications** | Helm charts deployed by Flux in k3s; NixOS services and rootless Podman on the other machines; data restored from Garage | 4, and 1 (Garage) for the data | [All features](./docs/all-features.md) |

Garage is in layer 1 on purpose: a NixOS machine on bare metal, independent of
Proxmox and k3s, so the restore can start from it when they are down. It
replicates to an off-site S3 with rclone.

How to build a stack, step by step: [docs/STACK.md](./docs/STACK.md). Crash
recovery, in this order: [INFRA.md](./INFRA.md), « Rebuild ». Full
architecture and roadmap: [INFRA.md](./INFRA.md). Diagram source:
[docs/stack.d2](./docs/stack.d2) (`just doc-diagrams`).

### Why Clan?

I'm using [Clan](./docs/clan.md) to simplify infrastructure management:

> Backbone of independent infrastructure

Or as I like to say:

> Kill the cloud, build your darkcloud ☁️

**[→ Learn more about Clan and why I use it](./docs/clan.md)**

#### Key benefits

- **Simple host management**: Easy inventory system
- **Automatic secrets**: Built-in secret generation and management
- **Backup made easy**: Integrated backup solution
- **Declarative**: Everything in code, no manual steps

### 🛠️ Deployment Strategy: why hybrid?

This project started as a full NixOS homelab: every application was a NixOS
service built from nixpkgs. It works, but all the applications share a single
`flake.lock`: updating one application means updating the lock, so rebuilding
and redeploying every host, and a regression in one package can block all the
others.

The homelab is now **hybrid**, each tool doing what it does best:

- **NixOS + Clan manage the machines**: OS, network, disks, secrets, and k3s
  itself. Declarative and reproducible, updated about once a month.
- **Kubernetes (k3s + Flux) runs the applications**: each one is a container
  whose version is pinned in its own manifest under `kubernetes/`, not in
  `flake.lock`.
- **NixOS services and rootless Podman** remain for what must stay outside a
  cluster (DNS, backups, remote servers).

What it brings:

- **One application updated at a time**: one pull request per new version
  (Renovate, being set up), merge = deployment, `git revert` = rollback, the rest of the
  homelab untouched.
- **A stable base**: `flake.lock` only concerns the machines.
- **The Helm ecosystem**: official charts, shared base for ingress,
  certificates and DNS.
- **Fast rebuilds**: Git, a key and the backups are enough to rebuild a
  machine or a whole cluster, at home or on a cloud hoster.

### 🔐 Disk Encryption

Disk encryption is enabled whenever possible across the homelab. It is
especially important on laptops because they are mobile devices and therefore
more exposed to loss or theft. The same principle also applies to servers,
since a stolen machine may still contain sensitive data.

`constellation` is the main exception to this rule. It is a critical private
server and provides core services such as DNS ad blocking for the local
network. After a power outage, it must be able to boot automatically without
requiring a manual passphrase entry.

Servers that must also come back alone after a power outage use network-bound
disk encryption: Clevis, in their initrd, unlocks the disk by asking the Tang
server of the bedroom router ([infra/network/rb4011](./infra/network/rb4011/README.md)).
At home the server boots unattended; away from the home network (stolen), Tang
cannot be reached and the passphrase is asked for, as on the desktops.

### 📦 Services & Applications

All Available homelab features :

<!-- BEGIN SECTION services_icon file=./.templates/generate_all_available_icons_features_table.html -->

<table align="center">
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Let's Encrypt client and ACME library written in Go">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/lets-encrypt.webp" width="48" height="48" alt="ACME"/>
        <br/>ACME
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#deprecated-services" title="Single Sign-On multi-factor portal for web apps">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/authelia.png" width="48" height="48" alt="Authelia"/>
        <br/>Authelia
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#deprecated-services" title="The authentication glue you need. ">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/authentik.png" width="48" height="48" alt="authentik"/>
        <br/>authentik
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Fast and lightweight DNS proxy as ad-blocker for local network with many features">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/blocky.png" width="48" height="48" alt="Blocky"/>
        <br/>Blocky
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Fast and extensible multi-platform HTTP/1-2-3 web server with automatic HTTPS">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/caddy.webp" width="48" height="48" alt="Caddy"/>
        <br/>Caddy
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Certificates for the cluster (Let's Encrypt, DNS-01)">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/cert-manager.png" width="48" height="48" alt="cert-manager"/>
        <br/>cert-manager
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Simple to use and highly versatile wiki software">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/dokuwiki.png" width="48" height="48" alt="DokuWiki"/>
        <br/>DokuWiki
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Catalog of physical collections (vinyls, CDs, books, games)">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/dvinyl.webp" width="48" height="48" alt="DVinyl"/>
        <br/>DVinyl
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="GitOps: each k3s cluster applies its folder of kubernetes/clusters (installed by the k3s feature)">
        <img src="https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/flux.svg" width="48" height="48" alt="Flux"/>
        <br/>Flux
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="S3-compatible object storage (backups)">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/garage.png" width="48" height="48" alt="Garage"/>
        <br/>Garage
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="Automated developer-oriented status page">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/gatus.png" width="48" height="48" alt="Gatus"/>
        <br/>Gatus
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Real-time web log analyzer and interactive viewer that runs in a terminal in *nix systems">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/goaccess.png" width="48" height="48" alt="GoAccess"/>
        <br/>GoAccess
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="Gorgeous metric viz, dashboards & editors for Graphite, InfluxDB & OpenTSDB">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/grafana.png" width="48" height="48" alt="Grafana"/>
        <br/>Grafana
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Next generation of spreadsheets">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/grist.png" width="48" height="48" alt="grist"/>
        <br/>grist
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="Highly customisable dashboard with Docker and service API integrations">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/homepage.png" width="48" height="48" alt="Homepage"/>
        <br/>Homepage
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Collection of handy online tools for developers, with great UX">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/it-tools.png" width="48" height="48" alt="it-tools"/>
        <br/>it-tools
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Lightweight Kubernetes (single-node cluster)">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/k3s.png" width="48" height="48" alt="k3s"/>
        <br/>k3s
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#deprecated-services" title="Simple, secure and fast identity management platform">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/kanidm.png" width="48" height="48" alt="Kanidm"/>
        <br/>Kanidm
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Bookmark manager designed to be minimal, fast, and easy to set up">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/linkding.png" width="48" height="48" alt="Linkding"/>
        <br/>Linkding
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#deprecated-services" title="Lightweight authentication server that provides an opinionated, simplified LDAP interface for authentication">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/lldap.png" width="48" height="48" alt="LLDAP"/>
        <br/>LLDAP
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="MikroTik RouterOS management helpers">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/mikrotik.png" width="48" height="48" alt="MikroTik"/>
        <br/>MikroTik
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Minimalist and opinionated feed reader">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/miniflux.png" width="48" height="48" alt="Miniflux"/>
        <br/>Miniflux
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="WireGuard-based private mesh network with access controls">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/netbird.png" width="48" height="48" alt="NetBird"/>
        <br/>NetBird
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="Real-time performance and health monitoring">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/netdata.png" width="48" height="48" alt="Netdata"/>
        <br/>Netdata
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Generate a static HTML summary of your Nix homelab instance">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/homebox.png" width="48" height="48" alt="Nix homelab summary"/>
        <br/>Nix homelab summary
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#ai" title="Local LLM inference server">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/ollama.png" width="48" height="48" alt="Ollama"/>
        <br/>Ollama
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#ai" title="Web interface for Ollama LLM management">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/open-webui.png" width="48" height="48" alt="Open WebUI"/>
        <br/>Open WebUI
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Implementation of the SSH protocol">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/openssh.webp" width="48" height="48" alt="OpenSSH"/>
        <br/>OpenSSH
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Creates the VMs on Proxmox (provider bpg/proxmox 0.123.1)">
        <img src="https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/opentofu.svg" width="48" height="48" alt="OpenTofu"/>
        <br/>OpenTofu
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#deprecated-services" title="The Ultimate HTML5 Internet Radio Player">
        <img src="https://prahec.com/projects/pawtunes/demo/assets/img/apple-touch-icon.png" width="48" height="48" alt="Pawtunes"/>
        <br/>Pawtunes
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Virtualization host with Proxmox VE on NixOS">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/proxmox.png" width="48" height="48" alt="Proxmox VE"/>
        <br/>Proxmox VE
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Hypervisor of the homelab: VMs (k3s, gpu) and LXC">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/proxmox.png" width="48" height="48" alt="Proxmox VE"/>
        <br/>Proxmox VE
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Internet Radio">
        <img src="https://raw.githubusercontent.com/pinpox/radio/4ebb907732a165dfd80b4147884536add4ee1384/static/icon-192.png" width="48" height="48" alt="Radio"/>
        <br/>Radio
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Sample podman application with hardening options.">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/podman.png" width="48" height="48" alt="Sample Podman application"/>
        <br/>Sample Podman application
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Personal, minimalist, super-fast, database free, bookmarking service - community repo">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/shaarli.png" width="48" height="48" alt="Shaarli"/>
        <br/>Shaarli
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#deprecated-services" title="Private certificate authority (X.509 & SSH) & ACME server for secure automated certificate management, so you can use TLS everywhere & SSO for SSH">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/step-ca.png" width="48" height="48" alt="Step CA"/>
        <br/>Step CA
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Node agent for Tailscale, a mesh VPN built on WireGuard">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/tailscale.png" width="48" height="48" alt="Tailscale"/>
        <br/>Tailscale
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="High-performance observability data pipeline">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/vector.webp" width="48" height="48" alt="Vector"/>
        <br/>Vector
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="User friendly log database from VictoriaMetrics">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/victoriametrics.png" width="48" height="48" alt="VictoriaLogs"/>
        <br/>VictoriaLogs
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#system-health" title="Fast, cost-effective and scalable time series database, long-term remote storage for Prometheus">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/victoriametrics.png" width="48" height="48" alt="Victoriametrics"/>
        <br/>Victoriametrics
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Backups of the volumes to S3 (restic)">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/restic.png" width="48" height="48" alt="VolSync"/>
        <br/>VolSync
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#essentials" title="Pastebin service">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/wastebin.webp" width="48" height="48" alt="Wastebin"/>
        <br/>Wastebin
      </a>
    </td>
  </tr>
  <tr>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="ZFS volumes with snapshots for the PVCs to back up">
        <img src="https://cdn.jsdelivr.net/gh/Templarian/MaterialDesign/svg/harddisk.svg" width="48" height="48" alt="ZFS LocalPV"/>
        <br/>ZFS LocalPV
      </a>
    </td>
    <td align="center" width="16%">
      <a href="/docs/all-features.md#core-services" title="Identity and access management platform">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/zitadel.png" width="48" height="48" alt="ZITADEL"/>
        <br/>ZITADEL
      </a>
    </td>
    <td width="16%"></td>
    <td width="16%"></td>
    <td width="16%"></td>
    <td width="16%"></td>
  </tr>
</table>

<!-- END SECTION services_icon -->

### 💻 Desktop Environment

My workstations run a customized NixOS setup with i3 window manager and various
productivity tools.

#### Desktop Applications

| Logo                                                                                                                                         | Application | Description                                                                 |
| -------------------------------------------------------------------------------------------------------------------------------------------- | ----------- | --------------------------------------------------------------------------- |
| [<img width="32" src="https://cdn.jsdelivr.net/gh/selfhst/icons@main/webp/borg.webp">](./docs/borgbackup/README.md)                          | borgbackup  | [Deduplication backup tool](./docs/borgbackup/README.md)                    |
| <img width="32" src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/firefox.webp">                                                           | Firefox     | Web browser                                                                 |
| <img width="32" src="https://cdn.jsdelivr.net/gh/selfhst/icons@main/webp/gimp.webp">                                                         | Gimp        | Raster graphics editor                                                      |
| <img width="32" src="https://raw.githubusercontent.com/i3/i3/next/docs/logo-30.png">                                                         | i3          | [Tiling window manager](./nix/home-manager/features/desktop/xorg/wm/i3.nix) |
| <img width="32" src="https://cdn.jsdelivr.net/gh/selfhst/icons@main/webp/inkscape.webp">                                                     | Inkscape    | Vector graphics editor                                                      |
| <img width="32" src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/webp/libreoffice-colibre-text.webp">                            | LibreOffice | Office suite                                                                |
| <img width="32" src="https://meldmerge.org/images/meld.svg">                                                                                 | Meld        | Visual diff tool                                                            |
| [<img width="32" src="https://raw.githubusercontent.com/denisidoro/navi/master/assets/icon.png">](./nix/home-manager/features/term/base.nix) | Navi        | [Interactive cheatsheet tool](https://github.com/badele/vide)               |
| [<img width="32" src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/webp/neovim.webp">](https://github.com/badele/vide)            | Neovim      | [**VIDE** - My customized Neovim config](https://github.com/badele/vide)    |

#### Floating TUI Panels

Quick access to system controls via i3 floating terminals:

| Bluetooth Manager                                     | Disk Manager                                     |
| ----------------------------------------------------- | ------------------------------------------------ |
| <img width="320" src="./docs/floating_bluetooth.png"> | <img width="320" src="./docs/floating_disk.png"> |
| `bluetuith`                                           | `bashmount`                                      |

| Audio Mixer                                       | Network Manager                                     |
| ------------------------------------------------- | --------------------------------------------------- |
| <img width="320" src="./docs/floating_mixer.png"> | <img width="320" src="./docs/floating_network.png"> |
| `pulsemixer`                                      | `nmtui`                                             |

### 🌐 Infrastructure

#### 🚀 [Houston Server](./machines/houston/README.md)

My main public VPS running on [Hetzner Cloud](https://www.hetzner.com/cloud/)
(CX32: 4 vCPU, 8GB RAM, 80GB SSD).

**What it does:**

- **🔐 Authentication Hub**: Authelia + LLDAP for SSO across all services
- **📊 Full Observability Stack**: Grafana, VictoriaMetrics, Telegraf, Vector
- **📱 Self-Hosted Apps**: DokuWiki, Linkding, Miniflux, Shaarli, and more

**[→ See complete service list and details](./machines/houston/README.md)**

#### 💻 [Gagarin Workstation](./machines/gagarin/README.md)

My main desktop workstation for daily development and productivity.

**Setup:**

- **🪟 i3 Tiling WM**: Efficient workspace management with custom keybindings
- **🛠️ Full Dev Environment**: VIDE (Neovim), VS Code, Git, Docker, and more
- **🎨 Creative Tools**: GIMP, Inkscape, LibreOffice
- **⚙️ System Management**: TUI panels for quick access to system controls

**[→ See complete configuration and tools](./machines/gagarin/README.md)**

#### All Hosts

Where a host's configuration lives depends on the tool that manages it.
**`machines/` is reserved to clan**: clan declares a machine for every
directory under `machines/`, so hosts managed by other tools live elsewhere
(see [INFRA.md](./INFRA.md), « Where a machine's configuration lives »).

List maintained by hand:

[comment]: (>>HOSTS)

<table>
    <tr>
        <th>Logo</th>
        <th>Name</th>
        <th>OS</th>
        <th>Description</th>
    </tr>
    <tr>
        <th colspan="4" align="left">NixOS, managed by clan — <code>machines/&lt;name&gt;/</code></th>
    </tr>
    <tr>
        <td><a href="./machines/constellation/"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/constellation/">constellation</a>&nbsp;(192.168.244.1)</td>
        <td>NixOS</td>
        <td>Private server (DNS, dashboards, monitoring)</td>
    </tr>
    <tr>
        <td><a href="./machines/k3s-priv-01/README.md"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/k3s-priv-01/README.md">k3s-priv-01</a>&nbsp;(192.168.244.48)</td>
        <td>NixOS</td>
        <td>Private k3s cluster (VM on pve-01, created by OpenTofu)</td>
    </tr>
    <tr>
        <td><a href="./machines/s3-01/README.md"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/s3-01/README.md">s3-01</a>&nbsp;(192.168.240.32)</td>
        <td>NixOS</td>
        <td>HP MicroServer N40L, S3 storage (Garage): backups + test buckets</td>
    </tr>
    <tr>
        <td><a href="./machines/houston/README.md"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/houston/README.md">houston</a>&nbsp;(91.99.130.127)</td>
        <td>NixOS</td>
        <td>Main public server (Hetzner)</td>
    </tr>
    <tr>
        <td><a href="./machines/cab1e/README.md"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/cab1e/README.md">cab1e</a>&nbsp;(46.224.53.176)</td>
        <td>NixOS</td>
        <td>VPN server</td>
    </tr>
    <tr>
        <td><a href="./machines/gagarin/README.md"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/gagarin/README.md">gagarin</a>&nbsp;(192.168.254.147)</td>
        <td>NixOS</td>
        <td>Main desktop workstation</td>
    </tr>
    <tr>
        <td><a href="./machines/badxps/"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/badxps/">badxps</a>&nbsp;(192.168.254.179)</td>
        <td>NixOS</td>
        <td>Main laptop</td>
    </tr>
    <tr>
        <td><a href="./machines/airlock/"><img width="32" src="https://distrosea.com/distro-icons/nixos.svg"></a></td>
        <td><a href="./machines/airlock/">airlock</a>&nbsp;(192.168.254.200)</td>
        <td>NixOS</td>
        <td>Family shared laptop</td>
    </tr>
    <tr>
        <th colspan="4" align="left">Proxmox VE, managed by ISO + Ansible + OpenTofu — <code>infra/proxmox/nodes/&lt;name&gt;/</code></th>
    </tr>
    <tr>
        <td><a href="./infra/proxmox/nodes/pve-01/README.md"><img width="32" src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/proxmox.png"></a></td>
        <td><a href="./infra/proxmox/nodes/pve-01/README.md">pve-01</a>&nbsp;(192.168.240.16)</td>
        <td>Proxmox VE</td>
        <td>Dell XPS 15 9530, hypervisor (k3s VMs, ollama GPU VM)</td>
    </tr>
    <tr>
        <th colspan="4" align="left">Network and appliances, configured by hand</th>
    </tr>
    <tr>
        <td><img width="32" src="https://logos-marques.com/wp-content/uploads/2022/03/SFR-Logo-1994.png"></td>
        <td>box&nbsp;(192.168.0.1)</td>
        <td>Sagem</td>
        <td>SFR internet box</td>
    </tr>
    <tr>
        <td><img width="32" src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/mikrotik.png"></td>
        <td>router-living&nbsp;(192.168.254.254)</td>
        <td>MikroTik</td>
        <td>Livingroom mikrotik router</td>
    </tr>
    <tr>
        <td><img width="32" src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/mikrotik.png"></td>
        <td><a href="./infra/network/rb4011/README.md">router-ladbedroom</a>&nbsp;(192.168.254.253)</td>
        <td>MikroTik</td>
        <td>Bedroom mikrotik router (RB4011), Tang server for the disk encryption</td>
    </tr>
    <tr>
        <td><img width="32" src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/mikrotik.png"></td>
        <td>router-homeoffice&nbsp;(192.168.254.252)</td>
        <td>MikroTik</td>
        <td>Office mikrotik router</td>
    </tr>
</table>

[comment]: (<<HOSTS)

#### Network Topology

![Network diagram](./docs/network.png)

#### Common Commands

![Available commands](docs/commands.png)

### ❤️ Thanks

A big thank to the contributors of OpenSource projects in particular :

- [clan project](https://clan.lol/) Simplest way to re-enter independent
  computing with our framework
- [doctor-cluster-config](https://github.com/TUM-DSE/doctor-cluster-config) from
  German TUM School of Computation
- [Mic92](https://github.com/Mic92/dotfiles) and for his some nix contributions
- [Misterio77](https://github.com/Misterio77/nix-config) and for his some nix
  contributions
- [longerHV](https://github.com/LongerHV/nixos-configuration) nix configuration
  file
- [wikipedia](https://www.wikipedia.org) for logos inventories

```

```
