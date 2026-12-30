# s3-01

S3 storage of the homelab (formerly `blackbox`): Garage storing the backups of
the k3s clusters (`backup-*` buckets), plus quota-limited buckets to test
projects that use S3 (`test-*`). Kept on a dedicated machine so backups survive
a failure of pve-01 or of the clusters. It is also the private DNS (blocky),
for the same reason. No application workload runs here. Architecture and backup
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
  ([`disko.nix`](./disko.nix), rendered from
  [`templates/disko/zfs-root-mirrored-esp`](../../templates/disko/zfs-root-mirrored-esp/default.nix)
  then changed by hand for the encryption: never render it again).
  - Datasets:

    | Dataset | Mounted on | Encrypted |
    |---|---|---|
    | `crypt/root`, `crypt/var-lib`, `crypt/home` | `/`, `/var/lib`, `/home` | ✅ (encryption root `crypt`) |
    | `local/nix` | `/nix` | ❌ public, rebuilt from git |
    | `garage-data` | `/var/lib/garage/data` | ❌ blocks encrypted by the clients |
    | `reserved` | | 10G reservation, delete it if the pool is ever full |

  - A BIOS boot partition + an ESP (`/boot0`, `/boot1`) on each disk: GRUB is
    installed on both, the machine boots with either disk missing.
  - ZFS ARC capped to 3 GiB; monthly scrub, weekly TRIM.
- `networking.hostId = "7bed59d3"` (never change it).

## Disk encryption

`rpool/crypt` (AES-256-GCM, passphrase) holds everything that must not leak
from a stolen disk: machine age key, Garage metadata and S3 keys, TLS key,
logs. See [`disk-encryption.nix`](./disk-encryption.nix).

- **At home**: the initrd brings up the infra VLAN (`192.168.244.32` on
  `trunk`), waits up to 10 min for Tang (`192.168.244.253:7654`, on the
  RB4011: [infra/network/rb4011](../../infra/network/rb4011/README.md)), then
  Clevis unlocks `rpool/crypt`. No action needed.
- **Tang down for more than 10 min, or disks taken away**: the initrd asks
  for the passphrase. No screen on s3-01: give it over SSH (initrd SSH on
  `192.168.244.32:2222`, own host key, root's keys), from the workstation:

  ```bash
  just s3-unlock     # passphrase from clan, never shown
  ```

  Or type it on a console (`fr` keymap): `clan vars get s3-01 zfs-crypt/passphrase`.
- Clan vars: `zfs-crypt/passphrase` (given to disko during the install only),
  `zfs-crypt-tang/jwe` (the passphrase sealed against Tang) and
  `zfs-crypt-ssh` (initrd SSH host key), both copied into the initrd on the
  ESPs. New Tang keys: `clan vars generate s3-01 --generator
  zfs-crypt-tang --regenerate`, then `just nixos-update s3-01`.
- Garage blocks are not encrypted on disk (no AES-NI on the N40L, ~25 MB/s
  with ZFS encryption): every client encrypts its data
  ([garage.md](../../docs/features/garage.md)).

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
- 📑 **[blocky](../../docs/features/blocky.md)**: private DNS of the homelab
  (names of every machine, ad blocking), moved from constellation. Answers on
  `192.168.<vlan>.32` (lan, mgmt, infra), given by the DHCP of the router; DMZ
  and IoT use the router. Second instance planned on `dns-01`.

Planned: `rclone sync` to the offsite S3, `smartd`, ZFS snapshots of
`crypt/var-lib`, Garage metrics in VictoriaMetrics.

## Installation

Procedure: [docs/ADD-MACHINE.md](../../docs/ADD-MACHINE.md). `disko.nix` is
already written (do not run `just nixos-apply-disko`, it would drop the
encryption). Specific to this machine:

```bash
# Passphrase, and its seal against Tang: paste the advertisement given by
#   ssh root@192.168.240.32 curl -s http://192.168.244.253:7654/adv
# (any host of the infra VLAN, Tang only answers there)
clan vars generate s3-01

# Reinstall only: new machine key (the old one is in the git history)
just nixos-rotate-machine-key s3-01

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
ssh root@192.168.240.32 'zfs get -r encryption,keystatus rpool | grep -v "@"'
ssh root@192.168.240.32 'journalctl -b -u wait-for-tang -u zfs-import-rpool'   # unlock at boot
ssh root@192.168.240.32 'garage status; garage bucket list; garage key list'
curl -sI https://garage.ma-cabane.net | head -1   # HTTP/2 403 = OK (unsigned request)
```

## History

| Date       | Event                                                                                 |
| ---------- | ------------------------------------------------------------------------------------- |
| 2026-12-24 | Renamed `blackbox` → `s3-01` (hostname and SSH certificate only, Garage data kept)    |
| 2026-12-29 | Reinstalled (nixos-anywhere kexec): `rpool/crypt` encrypted, unlocked by Clevis + Tang; new post-quantum machine key, new Garage secrets |
