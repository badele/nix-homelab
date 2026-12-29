# OpenTofu: Proxmox VMs

Creates the empty VMs on the Proxmox nodes (provider `bpg/proxmox`). Everything
inside a VM is clan's job (`machines/<name>/`), everything inside a k3s cluster
is Flux's job. Architecture: [INFRA.md](../../../INFRA.md) (« Layer 1:
machines »).

| File | Content |
|---|---|
| `vms.tf` | `local.vms`: one entry per VM (id, CPU, RAM, disk, NICs/IPs) |
| `storage.tf` | storage `local-zfs-enc`: encrypted dataset `rpool/encrypted` (created by Ansible) |
| `images.tf` | Debian cloud image used to bootstrap a new VM |
| `versions.tf` | provider and state encryption |
| `env.sh` | secrets exported from sops for the `just tofu` recipe |
| `secrets.sops.yaml` | `state_passphrase` (state encryption) |
| `terraform.tfstate` | state, **encrypted** by OpenTofu (AES-GCM), committed |

## VMs

| VM | id | vCPU | RAM | Disk | NIC (one per VM) |
|---|---|---|---|---|---|
| `k3s-priv-01` | 101 | 4 | 10 GiB | 100 GiB | `br-infra`, `192.168.244.48` |

All VMs: q35 + UEFI (no Secure Boot), disks (system, EFI, cloud-init) on
`local-zfs-enc` (encrypted, thin; unlocked at boot by Tang, see
[docs/PROXMOX.md](../../../docs/PROXMOX.md) « Encrypted storage »), one virtio
NIC on the VLAN of the VM, with a fixed MAC (`BC:24:11:<vm id>:<NIC index>`), guest agent enabled (NixOS
`services.qemuGuest`), start at boot.

## Credentials

- API: token `tofu@pve!tofu`, created by Ansible (role `tofu_access`) in
  `infra/proxmox/nodes/pve-01/secrets.sops.yaml`. API calls only, no SSH to the
  node.
- State: encrypted with `state_passphrase` (OpenTofu `encryption` block, plans
  too). Without the passphrase the state is unreadable: it is only in
  `secrets.sops.yaml` (post-quantum admin key `badele-pq`). Never change it by
  hand: `just tofu-rotate-passphrase proxmox` generates a new one, decrypts the
  state with the old one and encrypts it again with the new one (clear state in
  RAM only), with a rollback if a step fails. Then check
  `just tofu proxmox plan` (No changes) and commit `secrets.sops.yaml` and
  `terraform.tfstate`. The states already in the git history stay readable
  with the old passphrase.

## Usage

From the repo root, in the devshell (it provides `tofu` with the provider):

```bash
just tofu proxmox plan        # plan saved to tfplan: read it
just tofu proxmox apply       # apply exactly that plan
git add infra/tofu/proxmox/terraform.tfstate
just tofu proxmox output vms  # any other command: output, state list, show…
```

The state must be committed after each apply: it is what tells OpenTofu what
already exists.

## Create, change, rebuild a VM

Procedure: [docs/PROXMOX-VM.md](../../../docs/PROXMOX-VM.md). Each VM has its
sheet in `machines/<name>/README.md`.

## Notes

- Debian image: `latest` URL, downloaded once (`overwrite = false`). Delete
  `proxmox_download_file.debian_cloud` from the node to get a newer one.
- Provider from the devshell (`opentofu.withPlugins`, nixpkgs): no
  `.terraform.lock.hcl` committed, the version follows `flake.lock`.
- Destroying a VM: remove its entry, plan, apply. The disk is deleted.
- Another hoster later (e.g. `infra/tofu/hetzner/`): same layout, its own
  `secrets.sops.yaml` (the `.sops.yaml` rule covers `infra/tofu/*/`) and
  `env.sh`; `just tofu <folder> …` takes the folder name.
