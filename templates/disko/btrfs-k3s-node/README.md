---
description = "Single disk Btrfs layout for a k3s node: btrfs-single-disk-subvolumes + @k3s-storage"
---

Same layout as [btrfs-single-disk-subvolumes](../btrfs-single-disk-subvolumes/README.md),
plus one subvolume for the application data of k3s:

| Subvolume | Mount point | Content |
|---|---|---|
| `@root` | `/` | system, k3s cluster state and images (`/var/lib/rancher/k3s`) |
| `@nix` | `/nix` | Nix store |
| `@home` | `/home` | home directories (btrbk snapshots) |
| `@k3s-storage` | `/var/lib/rancher/k3s/storage` | **PVC data** (`local-path`) |

Why a dedicated subvolume: a btrfs snapshot covers one subvolume. With the PVC
data alone in `@k3s-storage`, a snapshot holds only the application data
(not the OS, not the re-downloadable images), and a backup can be taken from
that frozen snapshot while the applications run (crash-consistent, like after
a power cut).

Used by the k3s VMs (e.g. `machines/k3s-priv-01/`), whose first disk is
`scsi-0QEMU_QEMU_HARDDISK_drive-scsi0`:

```bash
just nixos-apply-disko <MACHINE> btrfs-k3s-node scsi-0QEMU_QEMU_HARDDISK_drive-scsi0
```
