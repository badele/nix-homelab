# s3-01

S3 storage of the homelab (formerly `blackbox`): Garage storing the backups of
the k3s clusters (`backup-*` buckets), plus quota-limited buckets to test
projects that use S3 (`test-*`). Kept on a dedicated machine so backups survive
a failure of pve-01 or of the clusters. No application workload runs here. Architecture and backup
strategy: [INFRA.md](../../INFRA.md) (phase 0a, « S3 storage machine: s3-01 »),
[docs/K3S-BACKUP.md](../../docs/K3S-BACKUP.md).

## Hardware

| | |
|---|---|
| Model | HP ProLiant MicroServer **N40L (Gen7)**, formerly `bootstore` |
| CPU | AMD Turion II Neo N40L, 2 cores, 1.5 GHz |
| RAM | 8 GiB DDR3 (2 × 4 GiB, ECC capable) |
| Firmware | Legacy BIOS only (no UEFI) |
| Disks | 2 × 2 TB: ST2000DM001 (bay 1), ST2000DM008 (bay 3, SMR) |
| NIC | Broadcom tg3, MAC `e8:39:35:ee:20:1c`, renamed `trunk` |

## System

- NixOS 26.11, installed with `clan machines install`.
- Root on ZFS: pool `rpool`, 2-disk **mirror**
  ([`templates/disko/zfs-root-mirrored-esp`](../../templates/disko/zfs-root-mirrored-esp/default.nix)).
  - Datasets: `local/{root,nix}` (rebuilt from git), `safe/{home,var-lib}`
    (data), `reserved` (10G reservation, delete it if the pool is ever full).
  - A BIOS boot partition + an ESP (`/boot0`, `/boot1`) on each disk: GRUB is
    installed on both, the machine boots with either disk missing.
  - ZFS ARC capped to 3 GiB; monthly scrub, weekly TRIM.
- `networking.hostId = "7bed59d3"` (never change it).

## Network

Trunk NIC with one bridge per VLAN, see
[`networking.nix`](./networking.nix):

| Bridge | VLAN | Address |
|---|---|---|
| `br-lan` | 254 (untagged) | `192.168.254.32` (default route) |
| `br-mgmt` | 240 | `192.168.240.32` (administration: SSH, clan deployments) |
| `br-infra` | 244 | `192.168.244.32` (Garage S3 endpoint) |

The switch port is a trunk (lan untagged, 240/244 tagged). clan deploys
through mgmt (`internet` instance in `machines/flake-module.nix`).

## Services

- 📑 **[Garage](../../docs/features/garage.md)**: single-node S3,
  `https://garage.ma-cabane.net` (Caddy, ACME DNS-01). Buckets
  `backup-private` / `backup-public`, one key per cluster (clan vars).

Planned: `rclone sync` to the offsite S3, `smartd`, ZFS snapshots of
`safe/var-lib`, Garage metrics in VictoriaMetrics.

## Installation

Procedure: [docs/ADD-MACHINE.md](../../docs/ADD-MACHINE.md). Specific to this
machine:

```bash
just nixos-apply-disko s3-01 zfs-root-mirrored-esp \
  "wwn-0x5000c500793393e0 wwn-0x5000c500c8683834"
just nixos-install s3-01 root@<installer IP>
```

- The disko template waits for the `/dev/disk/by-partlabel` links before
  formatting: udev is slow on the N40L and plain disko failed with
  `mkfs.vfat: … No such file or directory`.
- Disks previously used by another ZFS pool: wipe them first (`wipefs -a`,
  `sgdisk --zap-all`, zero the first and last 16 MiB).

## Update

The N40L is slow (a full build took ~6 min, vs 45 s on badxps): build elsewhere.

```bash
just nixos-update s3-01 --build-host <user>@<fast machine>
```

The build host connects to s3-01 itself (`192.168.240.32`): it needs

- its host key: `--host-key-check accept-new` the first time a machine
  connects to this IP. The host key is the same on every s3-01 address (it
  comes from the clan vars), only the IP is new;
- an SSH key authorized on s3-01, or agent forwarding (`ForwardAgent yes` for
  the build host in `~/.ssh/config`).

## Checks

```bash
ssh root@192.168.240.32 'zpool status rpool; findmnt /boot0 /boot1'
ssh root@192.168.240.32 'garage status; garage bucket list; garage key list'
curl -sI https://garage.ma-cabane.net | head -1   # HTTP/2 403 = OK (unsigned request)
```

## History

| Date       | Event                                                                                 |
| ---------- | ------------------------------------------------------------------------------------- |
| 2026-12-24 | Renamed `blackbox` → `s3-01` (hostname and SSH certificate only, Garage data kept)    |
