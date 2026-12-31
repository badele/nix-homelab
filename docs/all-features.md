# Features

nix-homelab provides modules that interact with each other, usually locally,
without requiring each service to be configured individually.

Below is the list of applications and services provided by nix-homelab. The
entries come from three sources:

| Source | What | Platforms |
|---|---|---|
| NixOS features: `homelab.features.<name>.appInfos` (`modules/nixos/features/`) | services deployed on the machines | `nixos`, `podman` |
| Catalog: `catalog/default.nix` | components that are not a NixOS feature: OpenTofu, Proxmox VE, Flux | `nixos`, `bare-metal`, `k8s` |
| `homelab/*` annotations of the `HelmRelease` (`kubernetes/`, see [flux](./features/flux.md)) | applications deployed by Flux | `k8s` |

The platform tells where the component runs:

- `nixos`: on NixOS, as a native service or a tool of the devshell (OpenTofu);
- `podman`: in a Podman container, on a NixOS machine;
- `bare-metal`: directly on the hardware, not NixOS (Proxmox VE);
- `k8s`: in a k3s cluster.

This documentation is documentation as code. It is generated with the following
command:

```shell
just doc-update
```

<!-- BEGIN SECTION all_features file=./.templates/generate_all_available_features_table.html -->

<h2 id="ai">AI</h2>
<table>
  <thead>
    <tr>
      <th>Icon</th>
      <th>Service Name</th>
      <th>Platform</th>
      <th>Version</th>
      <th>Description</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/ollama.png" width="48" height="48" alt="Ollama"/>
      </td>
      <td>
        <a href="https://ollama.com">Ollama</a>
      </td>
      <td>nixos</td>
      <td>0.40.17</td>
      <td>Local LLM inference server</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/open-webui.png" width="48" height="48" alt="Open WebUI"/>
      </td>
      <td>
        <a href="/docs/features/open-webui.md">Open WebUI 📚</a>
      </td>
      <td>nixos</td>
      <td>0.13.4</td>
      <td>Web interface for Ollama LLM management</td>
    </tr>
  </tbody>
</table>

<h2 id="core-services">Core Services</h2>
<table>
  <thead>
    <tr>
      <th>Icon</th>
      <th>Service Name</th>
      <th>Platform</th>
      <th>Version</th>
      <th>Description</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/lets-encrypt.webp" width="48" height="48" alt="ACME"/>
      </td>
      <td>
        <a href="/docs/features/acme.md">ACME 📚</a>
      </td>
      <td>nixos</td>
      <td>5.6.0</td>
      <td>Let's Encrypt client and ACME library written in Go</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/blocky.png" width="48" height="48" alt="Blocky"/>
      </td>
      <td>
        <a href="/docs/features/blocky.md">Blocky 📚</a>
      </td>
      <td>nixos</td>
      <td>0.38.0</td>
      <td>Fast and lightweight DNS proxy as ad-blocker for local network with many features</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/caddy.webp" width="48" height="48" alt="Caddy"/>
      </td>
      <td>
        <a href="/docs/features/caddy.md">Caddy 📚</a>
      </td>
      <td>nixos</td>
      <td>2.11.9</td>
      <td>Fast and extensible multi-platform HTTP/1-2-3 web server with automatic HTTPS</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/cert-manager.png" width="48" height="48" alt="cert-manager"/>
      </td>
      <td>
        <a href="https://cert-manager.io">cert-manager</a>
      </td>
      <td>k8s</td>
      <td></td>
      <td>Certificates for the cluster (Let's Encrypt, DNS-01)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/flux.svg" width="48" height="48" alt="Flux"/>
      </td>
      <td>
        <a href="/docs/features/flux.md">Flux 📚</a>
      </td>
      <td>k8s</td>
      <td>2.10.0</td>
      <td>GitOps: each k3s cluster applies its folder of kubernetes/clusters (installed by the k3s feature)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/garage.png" width="48" height="48" alt="Garage"/>
      </td>
      <td>
        <a href="/docs/features/garage.md">Garage 📚</a>
      </td>
      <td>nixos</td>
      <td>2.6.0</td>
      <td>S3-compatible object storage (backups)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/goaccess.png" width="48" height="48" alt="GoAccess"/>
      </td>
      <td>
        <a href="/docs/features/goaccess.md">GoAccess 📚</a>
      </td>
      <td>nixos</td>
      <td>1.12</td>
      <td>Real-time web log analyzer and interactive viewer that runs in a terminal in *nix systems</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/k3s.png" width="48" height="48" alt="k3s"/>
      </td>
      <td>
        <a href="/docs/features/k3s.md">k3s 📚</a>
      </td>
      <td>nixos</td>
      <td>1.36.7+k3s1</td>
      <td>Lightweight Kubernetes (single-node cluster)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/mikrotik.png" width="48" height="48" alt="MikroTik"/>
      </td>
      <td>
        <a href="/docs/features/mikrotik.md">MikroTik 📚</a>
      </td>
      <td>nixos</td>
      <td>2.1.0</td>
      <td>MikroTik RouterOS management helpers</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/netbird.png" width="48" height="48" alt="NetBird"/>
      </td>
      <td>
        <a href="/docs/features/netbird.md">NetBird 📚</a>
      </td>
      <td>nixos</td>
      <td>0.82.0</td>
      <td>WireGuard-based private mesh network with access controls</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/homebox.png" width="48" height="48" alt="Nix homelab summary"/>
      </td>
      <td>
        <a href="https://github.com/badele/nix-homelab">Nix homelab summary</a>
      </td>
      <td>nixos</td>
      <td></td>
      <td>Generate a static HTML summary of your Nix homelab instance</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/openssh.webp" width="48" height="48" alt="OpenSSH"/>
      </td>
      <td>
        <a href="https://www.openssh.com/">OpenSSH</a>
      </td>
      <td>nixos</td>
      <td>10.6p2</td>
      <td>Implementation of the SSH protocol</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/opentofu.svg" width="48" height="48" alt="OpenTofu"/>
      </td>
      <td>
        <a href="/docs/features/opentofu.md">OpenTofu 📚</a>
      </td>
      <td>nixos</td>
      <td>1.13.12</td>
      <td>Creates the VMs on Proxmox (provider bpg/proxmox 0.123.1)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/proxmox.png" width="48" height="48" alt="Proxmox VE"/>
      </td>
      <td>
        <a href="https://github.com/SaumonNet/proxmox-nixos">Proxmox VE</a>
      </td>
      <td>nixos</td>
      <td>9.2.10</td>
      <td>Virtualization host with Proxmox VE on NixOS</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/proxmox.png" width="48" height="48" alt="Proxmox VE"/>
      </td>
      <td>
        <a href="/docs/features/proxmox-ve.md">Proxmox VE 📚</a>
      </td>
      <td>bare-metal</td>
      <td>9.3-1</td>
      <td>Hypervisor of the homelab: VMs (k3s, gpu) and LXC</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/tailscale.png" width="48" height="48" alt="Tailscale"/>
      </td>
      <td>
        <a href="/docs/features/tailscale.md">Tailscale 📚</a>
      </td>
      <td>nixos</td>
      <td>1.106.3</td>
      <td>Node agent for Tailscale, a mesh VPN built on WireGuard</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/restic.png" width="48" height="48" alt="VolSync"/>
      </td>
      <td>
        <a href="https://volsync.readthedocs.io">VolSync</a>
      </td>
      <td>k8s</td>
      <td>0.17.0</td>
      <td>Backups of the volumes to S3 (restic)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/Templarian/MaterialDesign/svg/harddisk.svg" width="48" height="48" alt="ZFS LocalPV"/>
      </td>
      <td>
        <a href="https://github.com/openebs/zfs-localpv">ZFS LocalPV</a>
      </td>
      <td>k8s</td>
      <td>2.11.2</td>
      <td>ZFS volumes with snapshots for the PVCs to back up</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/zitadel.png" width="48" height="48" alt="ZITADEL"/>
      </td>
      <td>
        <a href="/docs/features/zitadel.md">ZITADEL 📚</a>
      </td>
      <td>nixos</td>
      <td>2.71.7</td>
      <td>Identity and access management platform</td>
    </tr>
  </tbody>
</table>

<h2 id="essentials">Essentials</h2>
<table>
  <thead>
    <tr>
      <th>Icon</th>
      <th>Service Name</th>
      <th>Platform</th>
      <th>Version</th>
      <th>Description</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/dokuwiki.png" width="48" height="48" alt="DokuWiki"/>
      </td>
      <td>
        <a href="/docs/features/dokuwiki.md">DokuWiki 📚</a>
      </td>
      <td>podman</td>
      <td>version-2025-05-14b</td>
      <td>Simple to use and highly versatile wiki software</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/dvinyl.webp" width="48" height="48" alt="DVinyl"/>
      </td>
      <td>
        <a href="/docs/features/dvinyl.md">DVinyl 📚</a>
      </td>
      <td>k8s</td>
      <td>4.0.1</td>
      <td>Catalog of physical collections (vinyls, CDs, books, games)</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/grist.png" width="48" height="48" alt="grist"/>
      </td>
      <td>
        <a href="/docs/features/grist.md">grist 📚</a>
      </td>
      <td>k8s</td>
      <td>1.7.23</td>
      <td>Next generation of spreadsheets</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/it-tools.png" width="48" height="48" alt="it-tools"/>
      </td>
      <td>
        <a href="/docs/features/it-tools.md">it-tools 📚</a>
      </td>
      <td>k8s</td>
      <td>2026.11.22</td>
      <td>Collection of handy online tools for developers, with great UX</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/linkding.png" width="48" height="48" alt="Linkding"/>
      </td>
      <td>
        <a href="/docs/features/linkding.md">Linkding 📚</a>
      </td>
      <td>podman</td>
      <td>1.41.0-plus</td>
      <td>Bookmark manager designed to be minimal, fast, and easy to set up</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/miniflux.png" width="48" height="48" alt="Miniflux"/>
      </td>
      <td>
        <a href="/docs/features/miniflux.md">Miniflux 📚</a>
      </td>
      <td>nixos</td>
      <td>2.3.6</td>
      <td>Minimalist and opinionated feed reader</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://raw.githubusercontent.com/pinpox/radio/4ebb907732a165dfd80b4147884536add4ee1384/static/icon-192.png" width="48" height="48" alt="Radio"/>
      </td>
      <td>
        <a href="/docs/features/radio.md">Radio 📚</a>
      </td>
      <td>nixos</td>
      <td>20260407</td>
      <td>Internet Radio</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/podman.png" width="48" height="48" alt="Sample Podman application"/>
      </td>
      <td>
        <a href="https://github.com/badele/nix-homelab">Sample Podman application</a>
      </td>
      <td>podman</td>
      <td>2025-09-28-alpine</td>
      <td>Sample podman application with hardening options.</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/shaarli.png" width="48" height="48" alt="Shaarli"/>
      </td>
      <td>
        <a href="https://github.com/shaarli/Shaarli">Shaarli</a>
      </td>
      <td>podman</td>
      <td>v0.12.2</td>
      <td>Personal, minimalist, super-fast, database free, bookmarking service - community repo</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/wastebin.webp" width="48" height="48" alt="Wastebin"/>
      </td>
      <td>
        <a href="https://github.com/matze/wastebin">Wastebin</a>
      </td>
      <td>nixos</td>
      <td>3.9.0</td>
      <td>Pastebin service</td>
    </tr>
  </tbody>
</table>

<h2 id="system-health">System Health</h2>
<table>
  <thead>
    <tr>
      <th>Icon</th>
      <th>Service Name</th>
      <th>Platform</th>
      <th>Version</th>
      <th>Description</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/gatus.png" width="48" height="48" alt="Gatus"/>
      </td>
      <td>
        <a href="https://gatus.io">Gatus</a>
      </td>
      <td>nixos</td>
      <td>5.38.0</td>
      <td>Automated developer-oriented status page</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/grafana.png" width="48" height="48" alt="Grafana"/>
      </td>
      <td>
        <a href="https://grafana.com">Grafana</a>
      </td>
      <td>nixos</td>
      <td>13.3.3</td>
      <td>Gorgeous metric viz, dashboards & editors for Graphite, InfluxDB & OpenTSDB</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/homepage.png" width="48" height="48" alt="Homepage"/>
      </td>
      <td>
        <a href="https://gethomepage.dev">Homepage</a>
      </td>
      <td>nixos</td>
      <td>2.8.0</td>
      <td>Highly customisable dashboard with Docker and service API integrations</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/netdata.png" width="48" height="48" alt="Netdata"/>
      </td>
      <td>
        <a href="https://www.netdata.cloud">Netdata</a>
      </td>
      <td>nixos</td>
      <td>2.12.3</td>
      <td>Real-time performance and health monitoring</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/vector.webp" width="48" height="48" alt="Vector"/>
      </td>
      <td>
        <a href="/docs/features/vector.md">Vector 📚</a>
      </td>
      <td>nixos</td>
      <td>0.63.0</td>
      <td>High-performance observability data pipeline</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/victoriametrics.png" width="48" height="48" alt="VictoriaLogs"/>
      </td>
      <td>
        <a href="/docs/features/victorialogs.md">VictoriaLogs 📚</a>
      </td>
      <td>nixos</td>
      <td>1.54.0</td>
      <td>User friendly log database from VictoriaMetrics</td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/victoriametrics.png" width="48" height="48" alt="Victoriametrics"/>
      </td>
      <td>
        <a href="/docs/features/victoriametrics.md">Victoriametrics 📚</a>
      </td>
      <td>nixos</td>
      <td>1.158.0</td>
      <td>Fast, cost-effective and scalable time series database, long-term remote storage for Prometheus</td>
    </tr>
  </tbody>
</table>


---

<h2 id="legacy-nixos-recipes">Legacy NixOS recipes</h2>
<p>NixOS recipes replaced by an app of the k3s cluster (Flux), kept for now as a fallback (<a href="/docs/FLUX.md#migrating-a-nixos-recipe">Migrating a NixOS recipe</a>).</p>
<table>
  <thead>
    <tr>
      <th>Icon</th>
      <th>Service Name</th>
      <th>From</th>
      <th>To</th>
      <th>Migrated to</th>
      <th>Source</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/grist.png" width="48" height="48" alt="grist"/>
      </td>
      <td><a href="/docs/features/grist.md#legacy-nixos-recipe">grist 📚</a></td>
      <td>podman(1.7.7)</td>
      <td>k3s(1.7.23)</td>
      <td><a href="/kubernetes/features/grist">kubernetes/features/grist</a></td>
      <td><a href="/modules/nixos/features/grist">modules/nixos/features/grist</a></td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/it-tools.png" width="48" height="48" alt="it-tools"/>
      </td>
      <td><a href="/docs/features/it-tools.md#legacy-nixos-recipe">it-tools 📚</a></td>
      <td>podman(2025.10.12)</td>
      <td>k3s(2026.11.22)</td>
      <td><a href="/kubernetes/features/it-tools">kubernetes/features/it-tools</a></td>
      <td><a href="/modules/nixos/features/it-tools">modules/nixos/features/it-tools</a></td>
    </tr>
  </tbody>
</table>

---

<h2 id="deprecated-services">Deprecated Services</h2>
<table>
  <thead>
    <tr>
      <th>Icon</th>
      <th>Service Name</th>
      <th>Category</th>
      <th>Platform</th>
      <th>Version</th>
      <th>Description</th>
      <th>Deprecation Notice</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/authelia.png" width="48" height="48" alt="Authelia"/>
      </td>
      <td>
        <a href="/docs/features/authelia.md">Authelia 📚</a>
      </td>
      <td>Core Services</td>
      <td>nixos</td>
      <td>4.39.28</td>
      <td>Single Sign-On multi-factor portal for web apps</td>
      <td><em>Migrated to Authentik. While Authentik requires some manual configuration, it offers more features and better integration capabilities.
// https://github.com/badele/nix-homelab/docs/features/authentik.md
</em></td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/authentik.png" width="48" height="48" alt="authentik"/>
      </td>
      <td>
        <a href="/docs/features/authentik.md">authentik 📚</a>
      </td>
      <td>Core Services</td>
      <td>nixos</td>
      <td>2026.5.6</td>
      <td>The authentication glue you need. </td>
      <td><em>Migrated to Zitadel. I migrated from Authentik to Zitadel because I encountered a migration issue from version 2025.10 to 2026.02. I found it unacceptable not to be able to migrate from a version only 4 months old (see the issue → [https://github.com/goauthentik/authentik/issues/20634](https://github.com/goauthentik/authentik/issues/20634)).
// https://github.com/badele/nix-homelab/docs/features/zitadel.md
</em></td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/kanidm.png" width="48" height="48" alt="Kanidm"/>
      </td>
      <td>
        <a href="/docs/features/kanidm.md">Kanidm 📚</a>
      </td>
      <td>Core Services</td>
      <td>nixos</td>
      <td>1.12.4</td>
      <td>Simple, secure and fast identity management platform</td>
      <td><em>While lightweight and performant, Kanidm requires manual configuration for some operations. Migrated to Authentik for better web UI.
</em></td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/lldap.png" width="48" height="48" alt="LLDAP"/>
      </td>
      <td>
        <a href="/docs/features/lldap.md">LLDAP 📚</a>
      </td>
      <td>Core Services</td>
      <td>nixos</td>
      <td>0.6.4</td>
      <td>Lightweight authentication server that provides an opinionated, simplified LDAP interface for authentication</td>
      <td><em>Previously used LLDAP with Authelia, now migrated to Authentik. Authentik provides built-in user management and more integrated features, eliminating the need for a separate LDAP server.
</em></td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://prahec.com/projects/pawtunes/demo/assets/img/apple-touch-icon.png" width="48" height="48" alt="Pawtunes"/>
      </td>
      <td>
        <a href="/docs/features/pawtunes.md">Pawtunes 📚</a>
      </td>
      <td>Essentials</td>
      <td>podman</td>
      <td>1.0.6</td>
      <td>The Ultimate HTML5 Internet Radio Player</td>
      <td><em>This feature is deprecated due to Docker image initialization complexity.

Recommended alternative: Use the simpler Radio application which provides
a lightweight internet radio player without the Docker initialization overhead
// https://github.com/badele/nix-homelab/docs/features/radio.md

</em></td>
    </tr>
    <tr>
      <td align="center">
        <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/step-ca.png" width="48" height="48" alt="Step CA"/>
      </td>
      <td>
        <a href="/docs/features/step-ca.md">Step CA 📚</a>
      </td>
      <td>Core Services</td>
      <td>nixos</td>
      <td>0.30.2</td>
      <td>Private certificate authority (X.509 & SSH) & ACME server for secure automated certificate management, so you can use TLS everywhere & SSO for SSH</td>
      <td><em>This feature is deprecated. While it works fine, it has significant limitations:
it's difficult to add the self-signed CA to all devices. For example, Firefox
on Android doesn't use the Android root CA store.

Recommended alternative: Use public domain names (with private IPs) and DNS-01
challenge for automated certificate management with Let's Encrypt.
</em></td>
    </tr>
  </tbody>
</table>

<!-- END SECTION all_features -->
