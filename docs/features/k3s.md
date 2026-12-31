<!-- BEGIN SECTION feature_informations file=./.templates/feature_k3s.html -->

<div class="feature-detail">
  <h1 id="k3s">
    <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/k3s.png" width="64" height="64" alt="k3s" style="vertical-align: middle; margin-right: 10px;"/>
    k3s
  </h1>
  <h2>Basic Information</h2>
  <p>Lightweight Kubernetes (single-node cluster)</p>
  <table>
    <tbody>
      <tr>
        <th>Category</th>
        <td>
<a href="/docs/all-features.md#core-services">Core Services</a>
        </td>
      </tr>
      <tr>
        <th>Platform</th>
        <td>nixos</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>1.36.7+k3s1</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://k3s.io">https://k3s.io</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../modules/nixos/features/k3s">modules/nixos/features/k3s</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is k3s?

[k3s](https://k3s.io) is a lightweight Kubernetes distribution. In this homelab
each cluster is a **single node** k3s server in its own VM: `k3s-priv-01`
(internal applications, INFRA VLAN), later `k3s-pub-01` (DMZ). NixOS installs
and configures k3s; the applications are deployed by Flux from `kubernetes/`
(see [INFRA.md](../../INFRA.md), « Layers 4 and 5: k3s + Flux + Helm »). Daily use
(kubectl, k9s): [K3S-ACCESS.md](../K3S-ACCESS.md).

## How it is deployed

- `services.k3s` from nixpkgs, role `server`, k3s defaults: SQLite datastore,
  flannel CNI, Traefik ingress, klipper load balancer (`servicelb`),
  `local-path` storage, metrics-server, CoreDNS.
- **Pinned minor version** (`package`, default `pkgs.k3s_1_36`): upgrade one
  minor at a time.
- Cluster token in clan vars (generator `k3s`), Kubernetes Secrets encrypted at
  rest (`--secrets-encryption`), kubeconfig `/etc/rancher/k3s/k3s.yaml` readable
  by root only. `KUBECONFIG` is set for root on the node: `kubectl` and `k9s`
  work from SSH or the Proxmox console.
- Graceful node shutdown: pods are stopped cleanly when the VM shuts down.

## Storage

Three StorageClasses, the same on every cluster (disko template
[zfs-k3s-node](../../templates/disko/zfs-k3s-node/README.md): root on ZFS on
every node, Proxmox VM, Hetzner or bare metal):

| StorageClass | Volume | For |
|---|---|---|
| `zfs` | one ZFS dataset per PVC under `rpool/k3s` (OpenEBS ZFS LocalPV, deployed by Flux) | data to back up: VolSync copies it from a snapshot ([K3S-BACKUP.md](../K3S-BACKUP.md)) |
| `zfs-volsync` | same, `reclaimPolicy: Delete` | internal volumes of VolSync (clone of a backup, volume of a restore), deleted after use with their dataset |
| `local-path` (default) | a directory under `/var/lib/rancher/k3s/storage` (dataset `rpool/local/k3s-storage`) | data not backed up: caches, scratch |

NixOS side: `zfsStorage.enable = true` (ZFS module, ARC cap `arcMaxMiB`,
1 GiB by default) and `networking.hostId`. ZFS LocalPV runs the `zfs` binary
of the host: always the version of the kernel module. k3s only starts once
`/var/lib/rancher/k3s/storage` is mounted (`RequiresMountsFor`).

The `zfs` class is `reclaimPolicy: Retain`: deleting a PVC keeps its dataset
(PV `Released`). To really delete a volume, switch its PV to `Delete`, the
driver then destroys the dataset:

```bash
kubectl patch pv <pv> -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
```

Never `kubectl delete pv` on a `zfs` PV: the dataset stays, with its
`ZFSVolume` (`kubectl -n zfs-localpv get zfsvolumes,zfssnapshots`); deleting
the `ZFSVolume` then destroys it. A PVC restored from a snapshot is a ZFS
clone: delete it before the snapshot, and the snapshot before its source.

`just k3s-app-reset <app>-<NN>` does all of this for an instance (and forgets
its backups): [K3S-BACKUP.md](../K3S-BACKUP.md).

## Network isolation

The node has a single NIC (INFRA.md, « Network plan »). Four mechanisms, all
declared by the feature:

| What                                                                      | Rule                                                                         | Mechanism                                                                                                                                                               |
| ------------------------------------------------------------------------- | ---------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| API (6443)                                                                | only from `apiAllowedSources` (admin workstation)                            | NixOS firewall                                                                                                                                                          |
| Ingress (Traefik, 80/443 on the node IP)                                  | only from `ingressAllowedSources` (and the pods)                             | nftables table `k3s-isolation`: klipper forwards these ports to Traefik with DNAT, the INPUT firewall never sees them                                                   |
| Pods → private networks (`192.168.0.0/16`, `172.16.0.0/12`, `10.0.0.0/8`) | denied, except `podEgress.allowed` (default: DNS to the node's name servers) | nftables table `k3s-isolation`, FORWARD hook, before the NAT: host processes (restic, k3s) are not concerned                                                            |
| Pods → the node itself                                                    | only 6443 (API) and 10250 (kubelet, metrics-server); no SSH                  | nftables table `k3s-isolation`, INPUT hook: the k3s network policy controller (kube-router) accepts pod traffic in INPUT before the NixOS firewall, which never sees it |
| Pods that would bypass the above (`hostNetwork`, privileged…)             | refused                                                                      | Pod Security Admission, `baseline` on every namespace except `kube-system`                                                                                              |

Pods keep Internet access, the other pods and the cluster services.

Among the pods, who may use an exception (`podEgress.allowed`) is decided by
NetworkPolicies, applied by the k3s embedded controller.

The nftables table is loaded by `k3s-isolation.service`, before k3s. A drop in
this table is final, whatever k3s/flannel accept in their own iptables chains.

## Configuration

```nix
homelab.features.k3s = {
  enable = true;
  # One plan per cluster (INFRA.md): 10.42/10.43 private, 10.52/10.53 public
  clusterCidr = "10.42.0.0/16";
  serviceCidr = "10.43.0.0/16";
  clusterDns = "10.43.0.10";
  apiAllowedSources = [ "192.168.254.224" ];  # admin workstation
  ingressAllowedSources = [
    "192.168.254.0/24"  # LAN
    "192.168.244.0/24"  # INFRA
  ];
  # An exception: pods may reach Garage (then restrict with a NetworkPolicy)
  # podEgress.allowed = [ { address = "192.168.244.32"; port = 443; } ];
};
```

`nodeIP` and `flannelIface` default to `homelab.host.address` and
`homelab.host.interface`. Then:

```bash
just nixos-update <MACHINE>       # also generates the k3s token (clan vars)
just k3s-kubeconfig <MACHINE>     # kubeconfig on the admin workstation
```

## Flux (optional)

`flux.enable` installs [Flux](https://fluxcd.io) and connects it to a folder of
a Git repository. Nix only starts Flux; everything else in the cluster (infra,
applications) is declared in that folder and applied by Flux.

- **Install**: the manifests come from `flux install --export`, run at build
  time with the `fluxcd` CLI of nixpkgs (no network, Flux version =
  `pkgs.fluxcd.version`, follows `flake.lock`). k3s applies them from its
  manifests folder (`services.k3s.manifests`), at start and on change.
- **Sync**: a `GitRepository` (`url`, `branch`) and a `Kustomization` (`path`,
  `prune = true`), both named `flux-system`. Public repository: no credentials.
- **SOPS** (`flux.sops.enable`, default on): an age key in clan vars (generator
  `k3s-flux-age`), put in the cluster as the secret `flux-system/sops-age` by
  `k3s-flux-sops.service`, never through the Nix store. The Kustomization
  decrypts the SOPS files with it.

```nix
homelab.features.k3s.flux = {
  enable = true;
  url = "https://github.com/badele/nix-homelab";
  branch = "main";
  path = "./kubernetes/clusters/private";
};
```

```bash
just nixos-update <MACHINE>                          # also generates the age key of Flux
clan vars get <MACHINE> k3s-flux-age/pub             # public key → .sops.yaml
ssh root@<IP> 'flux check; flux get all -A'
```

Flux follows `branch` on the remote repository: a change is seen once it is
**pushed** (and merged, for `main`). To test a branch before merging, set
`branch` to it temporarily.

Encrypting a secret for this cluster: add a rule to `.sops.yaml` for the cluster
folder, with the public key of its Flux:

```yaml
- path_regex: kubernetes/(clusters|infra|apps)/private/.*\.sops\.yaml$
  encrypted_regex: ^(data|stringData)$
  key_groups:
    - age:
        - *badele
        - age1… # clan vars get k3s-priv-01 k3s-flux-age/pub
```

Upgrading Flux: it follows nixpkgs (`flake.lock`). After a nixpkgs update, the
new manifests are applied at the next deployment.

Managing what Flux applies (layout of `kubernetes/`, adding an app or a secret,
troubleshooting): [FLUX.md](../FLUX.md).

### Publishing the apps (DNS, menu)

Flux deploys the apps; their name is published by Nix, with the same registries
as the NixOS features. `apps.<name>` adds a DNS entry (`publish.dns`, collected
by blocky) and a menu entry (`publish.menu`, collected by homepage), both
pointing to the node IP, where Traefik routes by host:

```nix
homelab.features.k3s.apps.it-tools = {
  # serviceDomain = "it-tools.${config.homelab.domain}";  # default
  publish.dns = [ "private" ];
  publish.menu = [ "private" ];
  category = "Essentials";
  description = "Handy online tools for developers";
};
```

The blocky and homepage hosts must be redeployed to see a change. A name
published by two machines resolves to both addresses: when an app moves from a
NixOS host to k3s, unpublish it there in the same commit.

## Administration

On the node (root):

```bash
kubectl get nodes -o wide
kubectl get pods -A
k9s
nft list table inet k3s-isolation      # the isolation rules
journalctl -u k3s -e
```

Aliases: `@service-k3s-{journal,status,restart,nodes,pods,isolation}`, and with
Flux `@service-k3s-flux` (`flux get all -A`) and `@service-k3s-flux-reconcile`
(apply the last commit now).

## Upgrading k3s

Change `package` to the next minor (`pkgs.k3s_1_37`), deploy, check
`kubectl get nodes` (VERSION column). Never skip a minor, never downgrade.

## Validation

Run on `k3s-priv-01` (2026-12-26), from badxps, all passed. Rerun them after a
change of the feature or a k3s upgrade.

| #   | Test                                              | Command                                                                                                                                                                                                                                  | Expected                                                                      |
| --- | ------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| 1   | Cluster up, secrets encrypted, kubeconfig private | `kubectl get nodes`; on the node: `k3s secrets-encrypt status`, `stat -c %a /etc/rancher/k3s/k3s.yaml`                                                                                                                                   | `Ready`; `Enabled`; `600`                                                     |
| 2   | API refused from another source                   | from constellation (INFRA, not in `apiAllowedSources`): `curl -m5 -sk https://<node>:6443/livez`                                                                                                                                         | timeout (`rc=28`), while `ping` answers                                       |
| 3   | Pod egress                                        | `kubectl run nettest --rm -it --restart=Never --image=docker.io/nicolaka/netshoot -- bash`, then `curl -sI https://github.com`, `nslookup github.com`, `curl -m5 http://192.168.244.1`, `nc -zv -w3 <node> 22`, `nc -zv -w3 <node> 6443` | Internet and DNS OK; private network and SSH of the node: timeout; API: OK    |
| 4   | Ingress                                           | `curl http://<node>` from the LAN; the same from pve-01 (MGMT)                                                                                                                                                                           | `404 page not found` (Traefik); timeout from MGMT, while `ping` answers       |
| 5   | Pod Security                                      | `kubectl run hn --image=docker.io/library/busybox --restart=Never --dry-run=server --overrides='{"apiVersion":"v1","spec":{"hostNetwork":true}}' -- true`, then the same with `-n kube-system`                                           | `Forbidden … baseline … host namespaces`; created in `kube-system` (exempted) |
| —   | Nothing broken                                    | `kubectl get pods -A`, `kubectl top nodes`, `flux check`                                                                                                                                                                                 | all Running, metrics shown, all checks passed                                 |

Test 3 found that the k3s network policy controller accepts pod traffic in INPUT
before the NixOS firewall (a pod could reach SSH on the node): pods → node is
now filtered by the nftables `input` chain (see « Network isolation »).
