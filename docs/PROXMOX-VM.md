# Proxmox VE — creating a NixOS VM

This document explains how to create a NixOS VM on a Proxmox node, for any VM.
**OpenTofu** creates the empty VM, **clan** installs NixOS in it and updates
it. Concrete example: the sheet of
[k3s-priv-01](../machines/k3s-priv-01/README.md).

For the overall architecture, see [INFRA.md](../INFRA.md) (« Layer 2:
machines », « Where a machine's configuration lives »).

## Prerequisites

- The node is ready ([PROXMOX.md](./PROXMOX.md)): the OpenTofu token
  `tofu_api_token` is in `infra/proxmox/nodes/<node>/secrets.sops.yaml`.
- The devshell is up to date (`direnv reload` or `nix develop`): it provides
  `tofu` with the `bpg/proxmox` provider, nothing is downloaded by `tofu init`.
- The admin age key is available (`~/.config/sops/age/keys.txt`): the recipes
  decrypt the token and the state passphrase with sops.

## The `just tofu` recipe

| Command | Role |
|---|---|
| `just tofu proxmox plan [args]` | computes the changes and saves them in `tfplan` (encrypted, ignored by git); the arguments are passed as is to `tofu plan` (`-replace=…`, `-target=…`) |
| `just tofu proxmox apply` | applies **exactly** the reviewed `tfplan`, then deletes it |
| `just tofu proxmox <command>` | any other command, passed as is with the secrets: `output vms`, `state list`, `show`. `destroy` is refused: `plan -destroy` then `apply` |

After each `apply`, commit `infra/tofu/proxmox/terraform.tfstate`
(encrypted): it tells OpenTofu what already exists. A state that is not
committed and gets lost forces you to re-import the VMs (`tofu import`).

## Files

| File | Role | Tool |
|---|---|---|
| `infra/tofu/proxmox/vms.tf` | Virtual hardware: id, CPU, RAM, disk, NIC, fixed MAC, IP given to cloud-init | OpenTofu |
| `infra/tofu/proxmox/images.tf` | Debian cloud boot image (downloaded once on the node) | OpenTofu |
| `infra/tofu/proxmox/terraform.tfstate` | OpenTofu state, **encrypted** (AES-GCM), committed | OpenTofu |
| `infra/tofu/proxmox/secrets.sops.yaml` | `state_passphrase` (state encryption) | sops |
| `machines/<name>/` | Everything inside the VM: disk, network, services, `README.md` sheet | clan |

## How it works

1. `just tofu proxmox apply` creates the VM: UEFI, disk imported from a Debian
   cloud image, **a single** virtio NIC, on the VLAN of the VM, with a fixed
   MAC. cloud-init puts the admin SSH key on the `debian` user (passwordless
   sudo) and sets the fixed IP.
2. `clan machines install` connects to this Debian (nixos-anywhere, kexec),
   partitions the disk with disko and installs NixOS. cloud-init is not used
   afterwards.
3. Updates: `just nixos-update <name>` (which runs `clan machines update`),
   like any clan machine. OpenTofu is then only used to change the virtual
   hardware or to rebuild the VM.

## Creating a VM

### 1. Choose the values

| Value | Rule |
|---|---|
| Name | `<role>-<nn>`, two digits (INFRA.md, « Machine naming ») |
| VM id | free on the node (`qm list`), 100 or more |
| VLAN | the one of the VM role, a single NIC (INFRA.md, « Network plan »): the other VLANs go through the router, administration too |
| IP | a free address of the VLAN, outside the DHCP range; gateway `192.168.<vlan id>.254` (Mikrotik) |
| MAC | derived from the id: `BC:24:11:<id / 256>:<id % 256>:00` (hexadecimal) |
| Size | INFRA.md, « Splitting into instances » (RAM budget of the node) |

### 2. Declare the VM (`infra/tofu/proxmox/vms.tf`)

Add an entry in `local.vms`:

```hcl
<name> = {
  vm_id     = <id>
  cores     = 2
  memory    = 4096 # MiB
  disk_size = 32   # GiB
  tags      = ["<role>"]
  nics = [
    { bridge = "br-<vlan>", address = "192.168.<vlan id>.<n>/24", gateway = "192.168.<vlan id>.254" },
  ]
}
```

The IP is declared twice: here for the boot Debian (cloud-init), and in
`machines/<name>/configuration.nix` for NixOS. Both must be identical.

Do not apply yet: prepare the clan machine first, to install NixOS right after
the VM is created.

### 3. Create the clan machine (`machines/<name>/`)

Copy `machines/k3s-priv-01/` and adapt:

| File | To change |
|---|---|
| `configuration.nix` | header comment, `homelab.host` (hostname, description, address, gateway, `nproc` = number of vCPUs), DNS, `adminSources` (who may open SSH), features |
| `networking.nix` | `mac`: the MAC of step 1, lowercase; interface name = VLAN name |
| `disko.nix` | btrfs on `/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0` (first disk of any VM). k3s node: `just nixos-apply-disko <name> zfs-k3s-node scsi-0QEMU_QEMU_HARDDISK_drive-scsi0` (root on ZFS, `rpool/k3s` for the PVCs), plus `networking.hostId` and `homelab.features.k3s.zfsStorage.enable`. Other VM: `just nixos-apply-disko <name> btrfs-single-disk-subvolumes scsi-0QEMU_QEMU_HARDDISK_drive-scsi0` |
| `README.md` | the machine sheet (values, install, update) |

No ZFS inside the VM (the node already stores its disk on ZFS) and no
`facter.json`: the virtual hardware is described in `vms.tf`, and the
`qemu-guest` profile loads the virtio drivers.

Register the machine in `machines/flake-module.nix`, in the same instances as
`k3s-priv-01` (`inventory.machines`, `base`, `users-root`, `user-badele`,
`sshd-basic`, `tor`), with its IP in the `internet` instance (address used by
`clan machines update`).

On the Mikrotik: the rule letting the admin workstation reach the VM (22), and
the rules of the services it publishes.

```bash
git add machines/<name> machines/flake-module.nix
nix eval .#nixosConfigurations.<name>.config.networking.hostName
```

The machine vars (SSH keys, passwords, k3s token…) do not have to be generated
by hand: `just nixos-install` and `just nixos-update` create the missing ones,
ask the prompted ones and commit them.

### 4. Create the VM

```bash
just tofu proxmox plan         # review: only the new VM (and the image the first time)
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate   # encrypted
just tofu proxmox output vms                   # IP and install command

ssh-keygen -R <IP>
ssh debian@<IP> 'hostname; ip -br addr'   # Debian, its IP
```

### 5. Install NixOS

```bash
just nixos-install <name> debian@<IP>
```

The VM reboots into NixOS, with the same IP (now set by `networking.nix`) and
its clan host key: forget the Debian one.

```bash
ssh-keygen -R <IP>
ssh root@<IP> 'hostname; ip -br addr; ip route; systemctl is-active qemu-guest-agent'
```

### 6. Document

- Sheet `machines/<name>/README.md`.
- A row in the « All Hosts » table of the [README](../README.md), NixOS /
  clan group.
- The « VMs » table of [infra/tofu/proxmox/README.md](../infra/tofu/proxmox/README.md).

## Emergency console

The serial console of the VM does not depend on its network: Proxmox displays
it.

```bash
ssh -t root@<node> qm terminal <id>   # Enter for the prompt, Ctrl+O to quit
```

- `ssh -t` is mandatory: without a terminal, socat fails
  (`tcgetattr … Inappropriate ioctl for device`).
- Login `root`, password: `clan vars get <name> user-password-root/user-password`.
- Before `clan machines install`, the boot Debian answers: its prompt shows,
  but it has no password.
- On the NixOS side, `console=ttyS0,115200` is needed in `boot.kernelParams`
  (already in `machines/k3s-priv-01/configuration.nix`); otherwise the serial
  console stays silent. The web console (screen) works in every case.

## Updating

```bash
just nixos-update <name>
```

## Changing the virtual hardware

Change the entry in `vms.tf`, then `just tofu proxmox plan`,
`just tofu proxmox apply` and commit `terraform.tfstate`.

- CPU and RAM: changed in place, the VM reboots.
- Disk: grown in place (never shrunk). Inside the VM, then grow the partition
  and the filesystem (`growpart /dev/sda 3`, `btrfs filesystem resize max /`).
- MAC or IP: also change them in `machines/<name>/`, and deploy that
  **first** (otherwise the VM reboots without network; fallback: console).

## Rebuilding

The disk is wiped: the data must be elsewhere (backups on s3-01, Git).

```bash
just tofu proxmox plan -replace='proxmox_virtual_environment_vm.nixos["<name>"]'
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate
ssh-keygen -R <IP>
just nixos-install <name> debian@<IP>
```

The clan vars (SSH host keys, passwords, age key) are kept: the rebuilt
machine keeps its identity.

## Deleting

Remove the entry from `vms.tf`, then `just tofu proxmox plan`,
`just tofu proxmox apply` (the disk is deleted) and commit
`terraform.tfstate`. Then `clan machines delete <name>`, and remove the
machine from `machines/flake-module.nix` and from the README tables.

## Troubleshooting

- **`tofu plan` fails with 401**: the token is missing or was recreated. See
  PROXMOX.md, then `just pve-decrypt <node>`.
- **State decryption error**: `TF_VAR_state_passphrase` empty (age key
  missing) or different from the one that encrypted the state. Without the
  right passphrase the state cannot be read: never change it by hand.
- **No SSH on the Debian image**: the Debian has no password, the console
  cannot log into it; it only shows the boot and the cloud-init errors. Check
  what was given to cloud-init from the node: `qm cloudinit dump <id> network`
  and `qm cloudinit dump <id> user`.
- **`clan machines install` refuses the `debian` user**: not tested yet. Try
  `username = "root"` in the `user_account` block of `vms.tf`, then rebuild
  the VM.
- **`clan machines install` cannot find the disk**: `ls /dev/disk/by-id/` in
  the Debian. The disk must be `scsi-0QEMU_QEMU_HARDDISK_drive-scsi0`.
- **No network after the install**: the MAC of `networking.nix` does not match
  `vms.tf` (`ip -br link` from the console: `ssh -t root@<node> qm terminal
  <id>`, Enter for the prompt, Ctrl+O to quit).
- **SSH refused while the VM answers**: the source IP is not in
  `adminSources`, or the Mikrotik rule is missing.
