# Homelab Administration

## Initial Setup (first time only)

See the [INIT-CLAN-SETUP](./INIT-CLAN-SETUP.md) (age key, USB installer).

## Adding a New Machine

Order matters: the machine must be in the clan inventory before generating its
vars, and the hardware report (`facter.json`) must exist before choosing the
disk for disko.

### 1. Create the machine folder

```bash
just machine-add <MACHINE-NAME>   # clan machines create + git add
```

### 2. Write `machines/<MACHINE-NAME>/configuration.nix`

Copy an existing machine as a starting point (`constellation` for a server,
`airlock` for a desktop). `modules/nixos/base.nix` is injected by the `base`
inventory instance (step 3), do not import it again. Minimum to set:

```nix
{ ... }:
{
  homelab.host = {
    hostname = "<MACHINE-NAME>";
    description = "...";
    interface = "<nic>"; # from facter.json once available
    address = "<IP>";
    gateway = "<GATEWAY>";
    nproc = <threads>; # limits parallel builds
  };

  # ZFS only: required, 8 hex chars, unique per machine
  # (e.g. `head -c4 /dev/urandom | od -A none -t x4 | tr -d ' '`)
  # networking.hostId = "xxxxxxxx";
}
```

### 3. Register the machine in the inventory (`machines/flake-module.nix`)

`clan machines create` does not add the machine to the instances below. Add it
by hand:

| Instance | What it provides | Entry to add |
|---|---|---|
| `inventory.machines` | tags (desktop, audio, wifi-home…) | `<MACHINE-NAME>.tags = [ ];` |
| `base` | `modules/nixos/base.nix` + home-manager | `"<MACHINE-NAME>" = { };` |
| `users-root` | root user | `"<MACHINE-NAME>" = { };` |
| `user-badele` | admin user + SSH key | `"<MACHINE-NAME>" = { };` |
| `sshd-basic` | sshd + admin authorized key | `"<MACHINE-NAME>" = { };` |
| `emergency-access` | recovery password | `"<MACHINE-NAME>" = { };` |
| `tor` | fallback SSH transport | `"<MACHINE-NAME>" = { };` |
| `internet` | SSH address used by `clan machines update` | `roles.default.machines.<MACHINE-NAME>.settings.host = "<IP>";` |

Check that the machine evaluates:

```bash
nix eval .#nixosConfigurations.<MACHINE-NAME>.config.networking.hostName
```

### 4. Machine vars (automatic)

Nothing to run: `just nixos-install` and `just nixos-update` (`clan machines
install` / `update`) first generate the missing vars of the machine (keys,
passwords, tokens), ask the prompted ones, and commit them. A feature that adds
a new secret (e.g. the k3s token) gets it at the next update.

The first generation also creates the machine age key (`sops/machines/<MACHINE-NAME>`,
private key in `sops/secrets/<MACHINE-NAME>-age.key`, encrypted for the admin
`badele-pq`). It must be post-quantum: clan runs the `age-keygen` of its
bundled age, post-quantum by default since age 1.4. Check it before the
install:

```bash
clan vars generate <MACHINE-NAME>
jq -r '.[0].publickey' sops/machines/<MACHINE-NAME>/key.json | cut -c1-8  # age1pq1…, not age1…
```

Only when needed:

```bash
clan vars check <MACHINE-NAME>                                   # all vars present?
clan vars generate <MACHINE-NAME> --generator <name> --regenerate # replace a secret
```

### 5. Boot the target on the clan USB installer

Create it once with `clan flash write` (see
[INIT-CLAN-SETUP](./INIT-CLAN-SETUP.md)). Boot the target on it and note its
IP (shown on screen).

### 6. Gather the hardware report

```bash
clan machines update-hardware-config <MACHINE-NAME> \
    --backend nixos-facter \
    --target-host root@<IP-ADDRESS>
```

This writes `machines/<MACHINE-NAME>/facter.json` (NIC names, disks, kernel
modules). Report the NIC name in `homelab.host.interface` if needed.

### 7. Disk configuration (disko)

Templates are local, in `templates/disko/`:

```bash
ls templates/disko/
# btrfs-single-disk-subvolumes        one disk, btrfs
# btrfs-k3s-node                      one disk, btrfs + @k3s-storage (k3s nodes, before ZFS LocalPV)
# zfs-k3s-node                        one disk, root on ZFS + rpool/k3s (k3s nodes, PVCs with snapshots)
# luks-btrfs-single-disk-subvolumes   one disk, LUKS + btrfs
# zfs-root-mirrored-esp               several disks, root on ZFS (see below)
```

Without `DISKID`, the recipe lists the disk IDs found in `facter.json`:

```bash
just nixos-apply-disko <MACHINE-NAME> btrfs-single-disk-subvolumes
```

Then generate `machines/<MACHINE-NAME>/disko.nix` with the chosen disk:

```bash
just nixos-apply-disko <MACHINE-NAME> btrfs-single-disk-subvolumes wwn-0x5002538d428f282d
just nixos-apply-disko <MACHINE-NAME> luks-btrfs-single-disk-subvolumes wwn-0x5002538d428f282d
```

#### Multi-disk: root on ZFS (`zfs-root-mirrored-esp`)

Everything (system + data) in one ZFS pool `rpool` spread over all disks, with
a boot partition on each disk (GRUB for legacy BIOS **and** UEFI) so the
machine still boots when a disk is dead. Pass the
disk IDs as one space-separated argument:

```bash
just nixos-apply-disko <MACHINE-NAME> zfs-root-mirrored-esp "<id1> <id2>"               # mirror
just nixos-apply-disko <MACHINE-NAME> zfs-root-mirrored-esp "<id1> <id2> <id3> <id4>"   # raidz2
```

| Disks | Layout |
|---|---|
| 1 | single (tests only) |
| 2–3 | n-way mirror |
| ≥ 4 | raidz2 (any 2 disks can fail) |

Datasets: `local/{root,nix}` (rebuilt from git), `safe/{home,var-lib}` (to
snapshot / back up), `reserved` (10G `refreservation`, delete it if the pool
is ever full). Requires `networking.hostId` in `configuration.nix`.

### 8. Stage the machine files

Nix flakes only see files tracked by git:

```bash
git add machines/<MACHINE-NAME> machines/flake-module.nix vars/ sops/
```

### 9. Install

Choose one installation path. Do not run both.

#### Local / USB target

```bash
just nixos-install <MACHINE-NAME> root@<IP-ADDRESS>
```

Phases run by default: `kexec,disko,install,reboot`. **The disks listed in
`disko.nix` are wiped.**

#### Hetzner Cloud target

Enter the development shell, ensure the `hetzner-homelab-token` Clan secret
exists, then create the server and install NixOS:

```bash
just hcloud-create-machine <MACHINE-NAME>
```

The Hetzner recipe creates the server, gets its public IPv4, then runs
`clan machines install` / `nixos-anywhere`. It does not create DNS records.

Do not run the local install step after `hcloud-create-machine`; it already
installs NixOS.

The machine name is required. Optional defaults are `cpx12`, `nbg1`,
`debian-12`, and SSH key `badele`. Override them when needed:

```bash
just hcloud-create-machine <MACHINE-NAME> cpx12 nbg1 debian-12 badele
```

Get the assigned public IPv4:

```bash
just hcloud-machine-ip <MACHINE-NAME>
```

If the assigned IP differs from the machine configuration, update
`machines/<MACHINE-NAME>/configuration.nix` and the `internet` role entry in
`machines/flake-module.nix`.

### 10. Commit

`clan machines install` records the install date in `inventory.json`. Write
the host sheet `machines/<MACHINE-NAME>/README.md` (hardware, network,
services; see `machines/s3-01/README.md`) and add the host to the « All
Hosts » table of `README.md`, in the clan group. Commit everything (in a
branch, then PR):

```bash
git add inventory.json machines/<MACHINE-NAME> machines/flake-module.nix vars/ sops/ README.md
git commit -m "feat: add <MACHINE-NAME> machine"
```

### Update

```bash
just nixos-update "<MACHINE-NAME>"

# machine without internet
just nixos-update "<MACHINE-NAME>" --upload-inputs --host-key-check accept-new

# build on other host
just nixos-update "<MACHINE-NAME>" --build-host "<USERNAME@MACHINE-NAME>"

# fallback when the target machine has a broken or incomplete network setup
# Example for constellation: build on gagarin, upload the flake inputs,
# and force the LAN target instead of any alternate SSH transport.
just nixos-update constellation --target-host root@192.168.254.1 --build-host badele@192.168.254.179 --upload-inputs --host-key-check accept-new
```
