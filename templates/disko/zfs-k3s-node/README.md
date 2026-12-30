---
description = "Single disk k3s node, root on ZFS, with a parent dataset for the ZFS LocalPV volumes"
---

One disk, the same layout on every k3s node (Proxmox VM, Hetzner Cloud, bare
metal), so the Kubernetes manifests are the same everywhere:

| Dataset | Mount point | Content |
|---|---|---|
| `rpool/local/root` | `/` | system, k3s cluster state and images (`/var/lib/rancher/k3s`) |
| `rpool/local/nix` | `/nix` | Nix store |
| `rpool/local/k3s-storage` | `/var/lib/rancher/k3s/storage` | `local-path` PVCs: data not backed up |
| `rpool/k3s` | (none) | **ZFS LocalPV PVCs** (StorageClass `zfs`, `poolname: rpool/k3s`): one dataset per PVC, snapshots, VolSync backups |
| `rpool/reserved` | (none) | 10G reservation, delete it if the pool is ever full |

Why ZFS: VolSync backs up a volume from a snapshot (`copyMethod: Snapshot`),
crash-consistent like after a power cut, which SQLite and the embedded
databases survive. `local-path` has no snapshots: its copy is taken while the
application writes. See [docs/K3S-BACKUP.md](../../../docs/K3S-BACKUP.md).

On a Proxmox VM the virtual disk is itself on ZFS (zvol): ZFS on ZFS, with the
ARC of the VM capped (`homelab.features.k3s.zfsStorage.arcMaxMiB`).

```bash
just nixos-apply-disko <MACHINE> zfs-k3s-node <disk id>
# k3s VM on Proxmox: scsi-0QEMU_QEMU_HARDDISK_drive-scsi0
```

Then in `machines/<MACHINE>/configuration.nix`: `networking.hostId` (8 hex
characters, unique) and `homelab.features.k3s.zfsStorage.enable = true`.
