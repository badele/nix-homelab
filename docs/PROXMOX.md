# Proxmox VE — unattended installation and configuration

This document explains how to install a Proxmox VE node **unattended** from
the repo, then configure it with **Ansible**.

- To install a machine, follow
  [Installing a new machine](#installing-a-new-machine) step by step.
- The sections from [Installation flow](#installation-flow) on detail each
  mechanism and the troubleshooting.

For the overall architecture (Proxmox, OpenTofu, NixOS, k3s), see
[INFRA.md](../INFRA.md).

## Files

| File | Role |
| --- | --- |
| `infra/proxmox/nodes/<node>/answer.toml.tmpl` | Installer answers: disk, bootstrap network, SSH keys, timezone, etc. |
| `infra/proxmox/nodes/<node>/first-boot.sh` | Script run once after the installation |
| `infra/proxmox/nodes/<node>/secrets.sops.yaml` | Encrypted node secrets (sops + age, post-quantum admin key `badele-pq`): `root_password`, `root_password_hash`, `zfs_passphrase` (encrypted dataset), `tofu_api_token` (written by Ansible) |
| `infra/proxmox/ansible/` | Node configuration after the installation: `site.yml`, `inventory.yml` (mgmt IP), `host_vars/<node>.yml`, roles `network`, `base`, `zfs_encryption`, `tofu_access`, `gpu_passthrough`, `upgrade` |
| `infra/proxmox/versions.json` | Proxmox VE version of the installed ISO (written by `just pve-iso`, shown in the feature docs) |
| `.sops.yaml` | Encryption rule of the `secrets.sops.yaml` of each node |
| `infra/proxmox/build/` | Official and generated ISOs, test disks (ignored by git) |

Official documentation: <https://pve.proxmox.com/wiki/Automated_Installation>

## Prerequisites

On the admin workstation:

- `sops` and the admin age keys in `~/.config/sops/age/keys.txt`: `badele`
  (clan, OpenTofu) and `badele-pq` (post-quantum, Proxmox and network secrets);
- `podman` to build the ISO in a Debian container, because
  `proxmox-auto-install-assistant` is not in nixpkgs;
- `openssl` to hash the root password;
- `nix` for the QEMU test (`nix shell nixpkgs#qemu`);
- `ansible` for the configuration after the installation (provided by the
  devshell of the repo).

The official Proxmox VE ISO is downloaded and checked by `just pve-iso`
(step 4).

On the node:

- USB boot allowed in the BIOS/UEFI (Secure Boot is accepted by Proxmox, but
  simpler disabled);
- virtualization (VT-x/VT-d) enabled;
- the switch port configured as **trunk**: lan (254) untagged, VLANs
  32/40/240/244 tagged.

## Installing a new machine

This procedure is generic. The values specific to each node (hardware, IP,
MAC, disk, concrete procedure) are in its sheet
`infra/proxmox/nodes/<node>/README.md`.

Below, `<node>` is the machine name (e.g. `pve-01`, see « Machine naming » in
INFRA.md), `<N>` its IP suffix (e.g. `16`, which gives `192.168.240.16`) and
`<mac>` the MAC of its trunk NIC.

| Case | Steps |
| --- | --- |
| **New installation**: the folder `infra/proxmox/nodes/<node>/` does not exist yet | 1 to 11 |
| **Reinstallation**: the folder already exists (Proxmox to reinstall) | 3 to 10 |

In both cases, the installer **wipes the disk**, VM disks included: back up
what is not rebuilt by OpenTofu and clan.

### Step 1 — Gather the hardware information

From a live system on the machine, or from the current OS:

```bash
ip -br link                        # MAC of the trunk NIC
lsblk -d -o NAME,SIZE,MODEL        # target disk(s), e.g. nvme0n1
```

Also choose the **IP suffix** `<N>` of the machine: `192.168.254.<N>` for the
bootstrap, `192.168.240.<N>` for the administration.

### Step 2 — Create the node files

Copy the folder of an existing node (`<template>`), the one with the most
similar hardware:

```bash
ls infra/proxmox/nodes/                  # existing nodes
cp -r infra/proxmox/nodes/<template> infra/proxmox/nodes/<node>
rm -f infra/proxmox/nodes/<node>/secrets.sops.yaml   # secret of the template, do not reuse it
```

In `infra/proxmox/nodes/<node>/answer.toml.tmpl`, change:

| Key | Example |
| --- | --- |
| `fqdn` | `<node>.ma-cabane.net` |
| `cidr` (section `[network]`) | `192.168.254.<N>/24` |
| `filter.ID_NET_NAME_MAC` | `*` followed by the MAC without the `:`, e.g. `*aabbccddeeff` |
| `zfs.raid` and `disk-list` | `raid0` and `["nvme0n1"]` for a single disk, `raid1` and `["sda", "sdb"]` for two |

In `infra/proxmox/nodes/<node>/first-boot.sh`, change the variables at the
top: `TRUNK_MAC` (`<mac>`), `MGMT_ADDR` (`192.168.240.<N>/24`), `FQDN`
(`<node>.ma-cabane.net`) and `HOST` (`<node>`). If the machine is not a
laptop, remove the « Laptop » block.

### Step 3 — Set the root password of the node

```bash
just pve-set-root-password <node>
```

Type a password, or leave it empty to generate a random one. Each node has
**its own password**. The password (`root_password`) and its hash
(`root_password_hash`, used by the installer) are encrypted in
`infra/proxmox/nodes/<node>/secrets.sops.yaml`. To read it back:
`just pve-decrypt <node>`. If a hash leaks (for example through a lost
install USB key), only this node is exposed.

Reinstallation: skip this step to keep the current password, or run it again
to change it.

### Step 4 — Build the ISO

```bash
just pve-iso <node> 9.3        # latest 9.3-N, or an exact version: 9.3-1
```

The recipe downloads the official ISO (`just pve-download-iso <version>`, into
`infra/proxmox/build/iso/`, same name as the remote file, checked against
`SHA256SUMS`, not downloaded again when already there). It must report that
`answer.toml` is valid and produce
`infra/proxmox/build/proxmox-ve-auto-<node>.iso`. The ISO version is written
to `infra/proxmox/versions.json` (shown in the feature docs): commit it after
the installation.

### Step 5 — Test in a VM (recommended)

```bash
just pve-iso-test <node> <mac>
```

The installation must run on its own. The mgmt network failing in the VM is
expected: about 2 minutes after the first boot, the network guard restores the
original network config and reboots.

The VM **cannot be reached** on `192.168.254.<N>` from the workstation (no
ping, no curl): this network only exists inside QEMU. Connect through the
forwarded ports:

```bash
curl -k https://127.0.0.1:8006/       # or https://127.0.0.1:8006 in the browser
ssh -p 2222 root@127.0.0.1
```

### Step 6 — Write the USB key

Once per admin workstation (the same key is used for every node), register the
USB key that may be wiped:

```bash
just pve-usb-register
```

The recipe lists the plugged USB disks. The one you choose is recorded by its
hardware id (`/dev/disk/by-id/usb-<vendor>_<model>_<serial>`) in
`infra/proxmox/.usbkey-id`, a single file for every node, ignored by git
because it is specific to your workstation. The key UUID is not used: it
belongs to its filesystem, which `dd` replaces at each write.

Then, at each installation:

```bash
just pve-usb-write <node>
```

Before writing, the recipe checks that:

- the ISO of the node exists;
- the registered key is plugged in. **No other key will be written**, even if
  it is plugged into the same port;
- it is a whole disk, USB and removable, holding no system mount point;
- you confirm by typing the node name.

It then unmounts the partitions of the key and runs `sudo dd`.

To use another key, run `just pve-usb-register` again.

> ⚠️ This key **wipes the disk** of the machine it boots on, without asking.
> It also contains the hash of the root password. Keep it in a safe place.

### Step 7 — Install

1. Back up the data of the machine if it was already in use.
2. Plug the USB key and the trunk network cable.
3. Boot on the key (F12 on Dell) and let the installer choose **Automated
   Installation**.
4. Remove the key when the machine reboots.
5. Wait about 10 minutes: installation, reboot, first boot
   (`first-boot.sh`), then another reboot.

### Step 8 — Check

Reinstallation: the node has a **new SSH host key**. First forget the old one
on your workstation, otherwise `ssh` and Ansible refuse to connect
(`REMOTE HOST IDENTIFICATION HAS CHANGED`; `accept-new` does not replace an
already known key):

```bash
ssh-keygen -R 192.168.240.<N>
ssh-keygen -R 192.168.254.<N>   # bootstrap IP, if you had connected to it
```

Then:

```bash
ssh root@192.168.240.<N>
```

Then open `https://192.168.240.<N>:8006` (user `root`, realm _Linux PAM_).

- **Nothing answers on `192.168.240.<N>` but `192.168.254.<N>` does**: the
  network guard restored the original network config, see
  [Troubleshooting](#troubleshooting).
- **It answers**: run the [full checks](#checks-after-installation).

### Step 9 — Configure with Ansible

New installation: declare the node in `infra/proxmox/ansible/inventory.yml`
(`ansible_host: 192.168.240.<N>`) and create
`infra/proxmox/ansible/host_vars/<node>.yml` by copying the one of an
existing node (bridges, ZFS ARC, GPU).

Encrypted dataset (`pve_zfs_encryption_tang_url` set): Tang must answer from
the node (`curl <url>/adv`) before `pve-configure`, see
[Encrypted storage](#encrypted-storage-zfs--clevistang).

```bash
just pve-set-zfs-passphrase <node>        # once, if the node has an encrypted dataset (kept across reinstalls)
just pve-upgrade <node>                    # apt dist-upgrade, reboots if needed
just pve-configure <node> --check --diff   # dry run
just pve-configure <node>                  # apply
```

`pve-upgrade` updates the system (`apt dist-upgrade`, the method recommended
by Proxmox) and reboots the node only when needed (new kernel or
`/var/run/reboot-required`), then waits for it to come back. The
configuration playbook sets up the network bridges, installs the base
packages, enables `smartd`, caps the ZFS ARC, creates the encrypted dataset
(if enabled), then creates the OpenTofu access
(`tofu@pve` and its token, whose secret is stored in `secrets.sops.yaml`). It
can be run again safely. Details:
[Node configuration (Ansible)](#node-configuration-ansible).

Reinstallation: the old token disappeared with the system, but its secret is
still in `secrets.sops.yaml`. The playbook detects it (the token does not
exist) and creates a new one, which replaces the old secret.

### Step 10 — Storage and VMs (OpenTofu)

```bash
just tofu proxmox plan    # storage local-zfs-enc, then the VMs on it
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate   # encrypted
```

Reinstallation: the state still lists the VMs of the old system. The plan
shows them to **create** again (they no longer exist on the node): read it
before applying. Then install NixOS on each VM again
(`just nixos-install <name> debian@<IP>`, see [PROXMOX-VM.md](./PROXMOX-VM.md)).

### Step 11 — Commit (new installation)

Before committing, fill in the sheet `infra/proxmox/nodes/<node>/README.md`
(hardware, network, limits; copy the one of an existing node) and add the node
to the « All Hosts » table of `README.md`, in the Proxmox group.

```bash
git add infra/proxmox/nodes/<node> infra/proxmox/ansible infra/proxmox/versions.json README.md
git commit -m "proxmox: add <node>"
```

---

## Installation flow

The installer:

- finds the NIC whose MAC matches (`filter.ID_NET_NAME_MAC`);
- creates `rpool` on ZFS on the disks of `disk-list` (**they are entirely
  wiped**);
- configures the bootstrap IP (`192.168.254.<suffix>/24`);
- reboots.

Then, first boot: `first-boot.sh` then reboot. Second boot: `pve-net-guard`.

## First-boot configuration (`first-boot.sh`)

Run only once by `proxmox-first-boot` (`ordering = "network-online"`).

| Step | Detail |
| --- | --- |
| Backup | `/etc/network/interfaces`, `/etc/hosts` and `/etc/resolv.conf` are copied to `/root/first-boot-backup/` |
| APT repositories | `pve-enterprise` and `ceph` (enterprise) removed, `pve-no-subscription` added (deb822 format) |
| Laptop | logind: lid close ignored. Wifi (`iwlwifi`) and bluetooth (`btusb`) modules blacklisted |
| NIC name | `/etc/systemd/network/10-trunk.link`: the NIC whose permanent MAC is `TRUNK_MAC` is named `trunk`, then `update-initramfs` |
| Network | bootstrap: VLAN-aware `vmbr0` on `trunk`, `vmbr0.240` → `MGMT_ADDR`, gateway `192.168.240.254`. Then replaced by the per-VLAN bridges of the Ansible `network` role |
| `/etc/hosts` | the node name points to the mgmt IP, required by `pve-cluster` |
| DNS | `/etc/resolv.conf` → `192.168.240.1`, search `ma-cabane.net` |
| Network guard | `pve-net-guard.service` installed and enabled |
| End | Reboot, to apply the NIC rename and the network |

Logs: `/var/log/first-boot-<node>.log` and
`journalctl -b -1 -u 'proxmox-first-boot*'`.

### Network plan

After the Ansible `network` role (the first boot only sets a bootstrap
network, VLAN-aware `vmbr0` + `vmbr0.240`): **one Linux bridge per VLAN**,
like on the NixOS hosts. The VMs choose their network by the bridge name,
without a VLAN tag in their configuration.

```
                switch (trunk): untagged = lan 254; tagged 32 40 240 244
                        │
                      trunk  (NIC)
       ┌──────────┬─────┴──────┬────────────┬────────────┐
       │      trunk.240    trunk.32     trunk.244     trunk.40
    br-lan     br-mgmt      br-dmz      br-infra      br-iot
   (lan VM)  192.168.240.x  (dmz VM)    (infra VM)    (iot VM)
             (PVE admin)
```

| VLAN | Name | Network | Use on Proxmox |
| --- | --- | --- | --- |
| — (untagged) | lan | 192.168.254.0/24 | `br-lan`: lan VMs, bootstrap IP |
| 240 | mgmt | 192.168.240.0/24 | `br-mgmt`: **only IP of the host** (UI, SSH) |
| 244 | infra | 192.168.244.0/24 | `br-infra`: infrastructure VMs |
| 32 | dmz | 192.168.32.0/24 | `br-dmz`: exposed VMs |
| 40 | iot | 192.168.40.0/24 | `br-iot`: home automation VMs |

The host only has an IP on `br-mgmt`: an IP on the dmz or the iot would expose
the Proxmox UI and SSH there. The bridges are declared per node in
`infra/proxmox/ansible/host_vars/<node>.yml` (`pve_bridges`).

A VM is attached to a VLAN by its bridge (`br-infra`, no tag), in
`infra/tofu/proxmox/vms.tf` ([PROXMOX-VM.md](./PROXMOX-VM.md)).

### Network guard (`pve-net-guard`)

At the boot following `first-boot.sh`, the service pings the mgmt gateway
every 5 s for 2 min:

- **it answers**: the config is kept and the service disables itself;
- **it does not answer**: the backed-up files are restored, the `.link` is
  removed, the initramfs regenerated, then the machine reboots. The node can
  be reached again on its **bootstrap IP** (`192.168.254.<suffix>`,
  untagged).

### USB NIC unplugged and plugged back (`pve-trunk-reload`)

When the USB trunk NIC is unplugged, the kernel deletes it with its VLAN
interfaces (`trunk.240`…), which leave their bridges. When it comes back
(renamed `trunk` by the `.link` file), nothing re-creates them by itself. The
Ansible `network` role installs a udev rule
(`/etc/udev/rules.d/90-pve-trunk-reload.rules`) that starts
`pve-trunk-reload.service` (`ifreload -a`) when `trunk` appears. Check:
`journalctl -u pve-trunk-reload -b`.

## Checks after installation

| Check | Command | Expected |
| --- | --- | --- |
| Web interface | `https://192.168.240.<suffix>:8006` | login page (realm _Linux PAM_, `root`) |
| Network guard | `journalctl -b -1 -u pve-net-guard; systemctl is-enabled pve-net-guard` | « network config kept », `disabled` |
| first-boot | `cat /var/log/first-boot-<node>.log` | ends with « first-boot done » |
| NIC name | `ip -br link show trunk` | `trunk UP` |
| Bridges | `ip -br addr` | `br-mgmt` with the mgmt IP, the other `br-*` without IP |
| ZFS | `zpool status rpool`; `zfs get compression rpool` | `ONLINE`, `lz4` |
| ARC | `cat /sys/module/zfs/parameters/zfs_arc_max` | `4294967296` |
| Encrypted dataset | `zfs get -H keystatus rpool/encrypted; systemctl is-active zfs-unlock-tang; pvesm status` | `available`, `active`, `local-zfs-enc` active (after step 10) |
| Repositories | `apt update` | no enterprise 401 error |
| Lid (laptop) | close the screen | the machine stays reachable |
| Version | `pveversion` | `pve-manager/9.x` |

## Troubleshooting

### The automated installation does not start or stops

- Message _no network interface matched_: the `ID_NET_NAME_MAC` filter does
  not find the NIC. Check that the NIC is plugged in. In the installer shell
  (Ctrl+Alt+F3 or `debug`):
  `udevadm info /sys/class/net/* | grep ID_NET_NAME_MAC`.
- Disk not found: `lsblk` in the installer shell, then adjust `disk-list` or
  use `filter.ID_SERIAL`.
- `reboot-on-error = false`: on error, the installer stays on screen so that
  the message can be read.

### The node cannot be reached on its mgmt IP

0. If the USB NIC was unplugged and plugged back: the kernel deleted
   `trunk.240`… and `br-mgmt` stayed empty (only a bridge with a VM looks UP).
   The Ansible `network` role installs a udev rule that runs `ifreload -a`
   when the NIC comes back (see « USB NIC unplugged and plugged back »).
   Without it (node not configured by Ansible yet), on the local console:
   `ifreload -a`.
1. Try the bootstrap IP (`192.168.254.<suffix>`). If it answers, the network
   guard restored the original config:
   ```bash
   journalctl -b -1 -u pve-net-guard
   cat /var/log/first-boot-<node>.log
   ```
   Likely causes: wrong mgmt gateway (`192.168.240.254`, the Mikrotik;
   `192.168.240.1` answers the ping but does not route to the Internet), VLAN
   240 not tagged on the switch port, or NIC not renamed.
2. If nothing answers: local console (screen and keyboard):
   ```bash
   ip -br addr; ip route; bridge vlan show
   cp /root/first-boot-backup/interfaces /etc/network/interfaces && ifreload -a
   ```

### Running the first-boot configuration again by hand

`first-boot.sh` is designed to run once. To apply the bootstrap network again,
the simplest is to reinstall (about ten minutes). Otherwise, copy the script
to the node and run it after restoring the files of
`/root/first-boot-backup/`. Once the node is configured, the network belongs
to the Ansible `network` role: `just pve-configure <node> --tags network`.

## Node configuration (Ansible)

After the installation, the configuration at the Debian level (network,
packages, OpenTofu access) is done by Ansible (`infra/proxmox/ansible/`), and
the Proxmox API objects (storages, firewall, VMs…) by OpenTofu. Detailed
split: [INFRA.md](../INFRA.md), « Node configuration ».

```bash
just pve-configure <node> --check --diff   # dry run: shows the changes
just pve-configure <node>                  # apply
just pve-configure <node> --tags tofu      # a single role (network, base, zfs-encryption, tofu, gpu)
just pve-upgrade <node>                    # update + reboot if needed
just pve-upgrade <node> -e pve_upgrade_reboot=false   # without rebooting
```

| Role | What it does |
|---|---|
| `network` | `/etc/network/interfaces`: one `br-<name>` bridge per VLAN (`pve_bridges`), IP on the mgmt bridge only, IPv6 disabled except on `lo` (`pve_disable_ipv6`). Validated by `ifquery`, applied by `ifreload -a` with an **automatic rollback**: a systemd timer restores the old config after 3 min if Ansible cannot reconnect. Also `ifreload -a` when the USB trunk NIC is plugged back (udev rule) |
| `base` | packages (smartmontools, lm-sensors, htop, iotop-c, tmux), `smartd`, ZFS ARC cap (`pve_zfs_arc_max`) |
| `tofu_access` | role `Tofu`, user `tofu@pve`, rights on `/`, API token `tofu@pve!tofu`; the secret is stored in `infra/proxmox/nodes/<node>/secrets.sops.yaml` (`tofu_api_token`), then tested on the API |
| `upgrade` | only through `just pve-upgrade` (tag `upgrade`, never during a `pve-configure`): `apt dist-upgrade`, then reboot if a new kernel is installed or if `/var/run/reboot-required` exists (can be disabled: `-e pve_upgrade_reboot=false`). The reboot stops the VMs of the node |
| `zfs_encryption` | if `pve_zfs_encryption_tang_url` is set (`host_vars/<node>.yml`): encrypted dataset `rpool/encrypted` for the guests, passphrase sealed against Tang, unlocked at boot by `zfs-unlock-tang.service`. See « Encrypted storage » |
| `gpu_passthrough` | if `pve_gpu_passthrough_ids` is set (`host_vars/<node>.yml`): GPU reserved for vfio-pci, host drivers blocked; reboot needed |

Updates: `just pve-upgrade <node>` regularly (minor versions included). After
the reboot, the guests start only once `zfs-unlock-tang` has unlocked the
dataset: Tang must be up, otherwise [unlock by hand](#encrypted-storage-zfs--clevistang).
A major version (e.g. 9 → 10) follows the official Proxmox upgrade guide, or
is a reinstall with the new ISO (steps 3 to 10).

Per-node variables: `infra/proxmox/ansible/host_vars/<node>.yml`. New node:
add it to `inventory.yml` (mgmt IP).

Token lost (Proxmox shows the secret only once):

```bash
ssh root@192.168.240.<N> pveum user token remove tofu@pve tofu
just pve-configure <node> --tags tofu
```

Read the token: `sops -d --extract '["tofu_api_token"]' infra/proxmox/nodes/<node>/secrets.sops.yaml`.

## Encrypted storage (ZFS + Clevis/Tang)

The Proxmox installer cannot encrypt ZFS. The root of the node stays in clear
(Proxmox, its configuration, the ISOs); the guests live on an encrypted
dataset created after the install:

| Piece | Where |
|---|---|
| Dataset `rpool/encrypted` (aes-256-gcm, `keyformat=passphrase`) | Ansible, role `zfs_encryption` |
| Passphrase | `infra/proxmox/nodes/<node>/secrets.sops.yaml`, key `zfs_passphrase` (`just pve-set-zfs-passphrase <node>`) |
| Passphrase sealed against Tang | `/etc/zfs/encrypted.jwe` on the node (useless without Tang) |
| Boot unlock | `zfs-unlock-tang.service`: after the network, before `pve-guests`; retries for 10 min (router and Tang slower to boot after a power cut) |
| Manual unlock | `just pve-unlock <node>` → `/usr/local/sbin/pve-zfs-unlock` on the node (Ansible) |
| Proxmox storage `local-zfs-enc` (images, rootdir) | OpenTofu, `infra/tofu/proxmox/storage.tf`; every VM disk goes there |
| Tang | rb4011 router, `pve_zfs_encryption_tang_url` (pve-01: `http://192.168.240.253:7654`, [infra/network/rb4011](../infra/network/rb4011/README.md)) |

At home the node boots and starts its guests unattended. Stolen, Tang cannot
be reached: Proxmox boots, but the dataset stays locked and the guests do not
start. The passphrase never touches the node disk: Ansible passes it on stdin
(`zfs create`, `clevis encrypt`). The role checks that the signing key
advertised by Tang is one of the keys of the router sops file (its key names are
the thumbprints), so no trust on first use.

Install order (new node or reinstall):

```bash
just pve-set-zfs-passphrase <node>   # once (kept across reinstalls)
just pve-configure <node>            # creates the dataset, seals the passphrase
just tofu proxmox plan               # storage local-zfs-enc, then the VMs on it
just tofu proxmox apply
```

Manual unlock, when the boot unlock gave up (Tang down at boot; the node
itself is reachable, its root is in clear):

```bash
just pve-unlock <node>
```

The recipe sends `zfs_passphrase` from sops to `/usr/local/sbin/pve-zfs-unlock`
on the node (stdin, never shown). The script tries Tang first, then the
passphrase, mounts the dataset, marks `zfs-unlock-tang` as done and starts the
onboot guests that are not running (`pvesh create /nodes/<node>/startall`;
`pve-guests` refuses a manual start). Without the workstation: run
`pve-zfs-unlock` on the node (console or SSH), it asks for the passphrase.

Checks:

```bash
ssh root@192.168.240.<N> 'zfs get -H keystatus,encryption rpool/encrypted; systemctl status zfs-unlock-tang; pvesm status'
```

Expected: `available`, `aes-256-gcm`, the service `active (exited)`,
`local-zfs-enc` active.

Notes:

- Change the passphrase: `zfs change-key rpool/encrypted` (only the wrapping
  key changes, the data is not encrypted again), update `zfs_passphrase` in
  sops (`just pve-edit-secrets <node>`), remove `/etc/zfs/encrypted.jwe`, then
  `just pve-configure <node> --tags zfs-encryption` to seal it again.
- New Tang URL or keys: change the variable or upload the keys, then run the
  role again; it seals the passphrase again when the binding changes.
- No VM snapshot with RAM and no hibernation on this storage: the RAM state
  would be written in clear on the node disk.
- Proxmox updates keep everything (ZFS, Debian packages, systemd unit in
  `/etc`). After a major update, check `zfs-unlock-tang` and run
  `just pve-configure <node>` again.

## Next steps

- **NixOS VMs** (OpenTofu + clan): [PROXMOX-VM.md](./PROXMOX-VM.md).
- Not implemented: node configuration through the API with OpenTofu
  (repositories, firewall, metrics export, PCI mapping of the GPU), LXC
  `dns-01`, VM `gpu-01` with the GPU, replacement of the current `terraform/`
  folder (its `terraform.tfstate` is committed, to be moved out of the repo).
