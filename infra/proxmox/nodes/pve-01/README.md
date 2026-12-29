# pve-01

Proxmox VE hypervisor of the homelab. It hosts the k3s VMs (`k3s-priv-01`,
`k3s-pub-01`), the ollama VM (`gpu-01`, GPU) and the infrastructure LXCs
(`dns-01`). Architecture: [INFRA.md](../../../../INFRA.md) (phase 0b, « Layer 0:
Proxmox »). Generic procedure for any node:
[docs/PROXMOX.md](../../../../docs/PROXMOX.md). This page holds what is specific
to pve-01.

> Formerly `hangar16`, a NixOS host, reinstalled in Proxmox on 2026-12-24 and
> renamed `pve-01` (role-based naming, see INFRA.md « Machine naming »).

## Hardware

|           |                                                                                                        |
| --------- | ------------------------------------------------------------------------------------------------------ |
| Model     | Dell XPS 15 9530 (laptop, runs lid closed)                                                             |
| CPU       | Intel i7-13700H (14 cores / 20 threads)                                                                |
| RAM       | 32 GiB                                                                                                 |
| Disk      | 1 TB NVMe SK Hynix PC801 (`nvme0n1`, single disk)                                                      |
| GPU       | NVIDIA RTX 4050 mobile (`10de:28a1`, `01:00.0`, alone in IOMMU group 17), reserved for the `gpu-01` VM |
| NIC       | USB Realtek r8152, MAC `4c:ea:41:6a:9a:d1`, renamed `trunk`                                            |
| Boot menu | F12                                                                                                    |

## Node values

| Setting                                   | Value                                                                         | Where                                                    |
| ----------------------------------------- | ----------------------------------------------------------------------------- | -------------------------------------------------------- |
| FQDN                                      | `pve-01.ma-cabane.net`                                                        | `answer.toml.tmpl`, `first-boot.sh`                      |
| Bootstrap IP (install only, untagged lan) | `192.168.254.16/24`, gw `192.168.254.254`                                     | `answer.toml.tmpl`                                       |
| Management IP                             | `192.168.240.16/24` on `br-mgmt`, gw `192.168.240.254`, DNS `192.168.240.1`   | `first-boot.sh` (bootstrap), `../../ansible/host_vars/pve-01.yml` |
| NIC selection                             | `filter.ID_NET_NAME_MAC = "*4cea416a9ad1"`                                    | `answer.toml.tmpl`                                       |
| Disk / ZFS                                | `nvme0n1`, `raid0`, lz4, ashift 12                                            | `answer.toml.tmpl`                                       |
| ZFS ARC                                   | 4 GiB                                                                         | `answer.toml.tmpl`, `../../ansible/host_vars/pve-01.yml` |
| Encrypted storage                         | `rpool/encrypted` → storage `local-zfs-enc` (all VM disks), unlocked at boot by Tang `http://192.168.240.253:7654` | `../../ansible/host_vars/pve-01.yml`, `infra/tofu/proxmox/storage.tf` |
| GPU passthrough                           | off (`pve_gpu_passthrough_ids: []`) until `gpu-01` exists                     | `../../ansible/host_vars/pve-01.yml`                     |
| Laptop block                              | lid switch ignored, wifi (`iwlwifi`) and bluetooth (`btusb`) blacklisted      | `first-boot.sh`                                          |

Secrets: [secrets.sops.yaml](./secrets.sops.yaml) (`root_password`,
`root_password_hash`, `tofu_api_token`, `zfs_passphrase`). Show them with
`just pve-decrypt pve-01`.

## Network

One Linux bridge per VLAN, like the former NixOS hangar16 (Ansible role
`network`, `pve_bridges` in `../../ansible/host_vars/pve-01.yml`). VMs pick
their network by bridge name, without VLAN tag.

| Bridge | Port | VLAN | Host address |
|---|---|---|---|
| `br-lan` | `trunk` | 254 (untagged) | — |
| `br-mgmt` | `trunk.240` | 240 | `192.168.240.16/24`, gw `192.168.240.254` |
| `br-dmz` | `trunk.32` | 32 | — |
| `br-infra` | `trunk.244` | 244 | — |
| `br-iot` | `trunk.40` | 40 | — |

The host only has the mgmt address: an IP on dmz or iot would expose the
Proxmox UI and SSH there. IPv6 is disabled (except `lo`): otherwise the kernel
puts an IPv6 link-local address on every bridge, and SSH / the UI (listening
on `::`) would be reachable from dmz and iot anyway. After a (re)install, first-boot.sh sets a bootstrap
network (`vmbr0` VLAN-aware + `vmbr0.240`), replaced by these bridges at the
first `just pve-configure pve-01`.

Apply or change the bridges (validated by `ifquery`, automatic rollback after
3 min if Ansible cannot reconnect):

```bash
just pve-configure pve-01 --tags network --check   # show the diff
just pve-configure pve-01 --tags network
```

Web UI: `https://192.168.240.16:8006` (user `root`, realm _Linux PAM_).

## (Re)install

The disk is wiped, VM disks included (k3s-priv-01): OpenTofu and clan rebuild
the VMs, but what lives only on their disk is lost. Tang must answer on
`http://192.168.240.253:7654` before step 5.

```bash
# 1. ISO with the current answer.toml / first-boot.sh, then the USB key
just pve-iso pve-01 9.3                # downloads the ISO, writes infra/proxmox/versions.json
just pve-iso-test pve-01                 # optional: unattended install in QEMU
just pve-usb-write pve-01

# 2. Plug the key and the trunk cable, boot on the key (F12),
#    remove the key at the first reboot, wait ~10 min (install, first-boot, reboot)

# 3. Forget the previous SSH host key (new one at each install)
ssh-keygen -R 192.168.240.16
ssh-keygen -R 192.168.254.16

# 4. Check
ssh root@192.168.240.16 'hostname -f; pveversion; ip route | head -1'
#    expected: pve-01.ma-cabane.net, pve-manager/9.x, default via 192.168.240.254

# 5. Update (reboots if a new kernel is installed), then configure
#    (creates the encrypted dataset; zfs_passphrase set once, kept across reinstalls)
just pve-set-zfs-passphrase pve-01      # first time only
just pve-upgrade pve-01
just pve-configure pve-01 --check --diff
just pve-configure pve-01

# 6. Storage local-zfs-enc and the VMs (infra/tofu/proxmox)
#    the state still lists the old VMs: the plan creates them again
just tofu proxmox plan
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate

# 7. NixOS on each VM again (docs/PROXMOX-VM.md)
just nixos-install k3s-priv-01 debian@192.168.244.48
```

The root password is kept across reinstalls (it lives in `secrets.sops.yaml`);
`just pve-set-root-password pve-01` changes it (then rebuild the ISO). The
OpenTofu token disappears with the old system: the playbook sees it is missing
and creates a new one, replacing `tofu_api_token` in `secrets.sops.yaml`.

## Updates

```bash
just pve-upgrade pve-01                              # dist-upgrade + reboot if needed
just pve-upgrade pve-01 -e pve_upgrade_reboot=false  # no reboot (VMs keep running)
```

A reboot stops the VMs of the node: upgrade when a short outage is acceptable.
They start again only once the encrypted dataset is unlocked by Tang (router
rb4011); Tang down → manual unlock, see docs/PROXMOX.md « Encrypted storage ».

## Checks

```bash
ssh root@192.168.240.16 'pveversion; zpool status -x; ip -br addr; ip route'
ssh root@192.168.240.16 'systemctl show -p Result pve-net-guard proxmox-first-boot'
ssh root@192.168.240.16 'zfs get -H keystatus rpool/encrypted; systemctl is-active zfs-unlock-tang; pvesm status'
sops -d --extract '["tofu_api_token"]' infra/proxmox/nodes/pve-01/secrets.sops.yaml >/dev/null && echo "token stored"
```

Expected: `rpool` healthy, `br-lan`, `br-mgmt` (`192.168.240.16/24`),
`br-dmz`, `br-infra`, `br-iot` UP with **no** address (not even `fe80::`),
default route via `192.168.240.254`, both units `Result=success`.

## Enabling the GPU passthrough (when creating `gpu-01`)

In `infra/proxmox/ansible/host_vars/pve-01.yml`:

```yaml
pve_gpu_passthrough_ids:
  - "10de:28a1"
```

```bash
just pve-configure pve-01 --tags gpu
ssh root@192.168.240.16 reboot          # vfio-pci claims the GPU at boot
ssh root@192.168.240.16 'lspci -k -s 01:00.0 | grep "in use"'   # expected: vfio-pci
```

## Troubleshooting specific to this node

- **Nothing answers on `.240.16` but `.254.16` does**: the network guard
  restored the installer config. Check the switch port is a trunk (lan untagged,
  240 tagged) and see the generic troubleshooting in docs/PROXMOX.md.
- **No Internet but the gateway pings**: check the default route is
  `192.168.240.254`. `192.168.240.1` (DNS) answers ping but does not route (it
  was the case on the first install, fixed in `first-boot.sh`). ICMP to the
  Internet is blocked by the router: test with
  `curl -sI http://download.proxmox.com/debian/`.
- **Network gone after unplugging the USB NIC**: plug it back, the `.link` file
  renames it `trunk` again; `ifreload -a` if needed.

## History

| Date       | Event                                                                                                           |
| ---------- | --------------------------------------------------------------------------------------------------------------- |
| 2026-12-24 | First Proxmox install (as `hangar16`). Mgmt gateway was wrong (`.240.1`), fixed by hand then in `first-boot.sh` |
| 2026-12-24 | Renamed `pve-01` in the repo; reinstall with the new ISO                                                        |

## Known limits

- Single disk: no redundancy. VMs are disposable, data is backed up to s3-01.
- USB NIC: unplugging it takes the whole network down.
- Laptop: the battery acts as a small UPS, but thermals are limited under
  sustained load (GPU + CPU).
