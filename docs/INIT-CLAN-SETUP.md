# Homelab Administration

## Initial Setup (first time only)

### Create Clan USB Installer

Get the USB device path with the following command:

```bash
lsblk
```

Create the bootable USB installer:

```bash
#clan flash list keymaps
#clan flash list languages

export USBDISK="/dev/sdx"

ssh-add -L | head -n 1 > /tmp/ssh_key.pub
clan flash write --flake git+https://git.clan.lol/clan/clan-core \
  --ssh-pubkey /tmp/ssh_key.pub \
  --keymap fr \
  --language fr_FR.UTF-8 \
  --disk main ${USBDISK} \
  flash-installer
```

### Key Initialization

Before administering a host, you need to create age public/private keys.

If you don't have an [age](https://github.com/FiloSottile/age) key, you can
create one with the following command:

```bash
clan secrets key generate
```

#### Add Your Public Key

You can add your public key to your user keyring:

```bash
clan secrets users add badele --age-key <your_public_key>
```

#### Post-quantum admin key

A second admin key, post-quantum (ML-KEM-768 + X25519), is the only recipient
of the secrets read by the admin workstation alone: Proxmox nodes
(`infra/proxmox/nodes/*`) and network devices (`infra/network/*`). The repo is
public: a file encrypted today for an X25519 key could be decrypted later by a
quantum computer (INFRA.md, « Post-quantum sops »). Create it once, straight
into pass (no clear file on disk):

```bash
age-keygen -pq 2>/dev/null | pass insert -m nix-homelab/age/$USERNAME-pq
pass show nix-homelab/age/$USERNAME-pq | grep -o 'age1pq1[a-z0-9]*'   # public key, for .sops.yaml (&badele-pq)
```

Then add the public key to `.sops.yaml` and re-encrypt the files of the rules
that use it, with a new data key:

```bash
sops updatekeys -y <file> && sops rotate -i <file>
```

#### Install the keys on the admin desktop

`keys.txt` holds **both** private keys (sops tries each of them):

```bash
mkdir -p ~/.config/sops/age
( pass show nix-homelab/age/$USERNAME
  pass show nix-homelab/age/$USERNAME-pq ) | grep '^AGE-SECRET-KEY' > ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt
grep -c '^AGE-SECRET-KEY' ~/.config/sops/age/keys.txt   # 2
```

Keep an offline copy of both keys: the post-quantum one is the only key of the
Proxmox and network secrets.
