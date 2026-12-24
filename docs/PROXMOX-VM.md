# Proxmox VE — créer une VM NixOS

Ce document explique comment créer une VM NixOS sur un nœud Proxmox, pour
n'importe quelle VM. **OpenTofu** crée la VM vide, **clan** y installe NixOS et
la met à jour. Exemple concret : la fiche de
[k3s-priv-01](../machines/k3s-priv-01/README.md).

Pour l'architecture d'ensemble, voir [INFRA.md](../INFRA.md) (« Couche 1 :
machines », « Où vit la configuration d'une machine »).

## Prérequis

- Le nœud est prêt ([PROXMOX.md](./PROXMOX.md)) : le token OpenTofu
  `tofu_api_token` est dans `infra/proxmox/nodes/<nœud>/secrets.sops.yaml`.
- Le devshell est à jour (`direnv reload` ou `nix develop`) : il fournit
  `tofu` avec le provider `bpg/proxmox`, rien n'est téléchargé par `tofu init`.
- La clé age admin est disponible (`~/.config/sops/age/keys.txt`) : les
  recettes déchiffrent le token et la phrase de passe de l'état avec sops.

## La recette `just tofu`

| Commande | Rôle |
|---|---|
| `just tofu proxmox plan [args]` | calcule les changements et les enregistre dans `tfplan` (chiffré, ignoré par git) ; les arguments sont passés tels quels à `tofu plan` (`-replace=…`, `-target=…`) |
| `just tofu proxmox apply` | applique **exactement** le `tfplan` relu, puis le supprime |
| `just tofu proxmox <commande>` | toute autre commande, passée telle quelle avec les secrets : `output vms`, `state list`, `show`. `destroy` est refusé : `plan -destroy` puis `apply` |

Après chaque `apply`, commiter `infra/tofu/proxmox/terraform.tfstate`
(chiffré) : c'est lui qui dit à OpenTofu ce qui existe déjà. Un état non commité
et perdu oblige à réimporter les VM (`tofu import`).

## Fichiers

| Fichier | Rôle | Outil |
|---|---|---|
| `infra/tofu/proxmox/vms.tf` | Matériel virtuel : id, CPU, RAM, disque, carte réseau, MAC fixe, IP donnée à cloud-init | OpenTofu |
| `infra/tofu/proxmox/images.tf` | Image cloud Debian de démarrage (téléchargée une fois sur le nœud) | OpenTofu |
| `infra/tofu/proxmox/terraform.tfstate` | État OpenTofu, **chiffré** (AES-GCM), commité | OpenTofu |
| `infra/tofu/proxmox/secrets.sops.yaml` | `state_passphrase` (chiffrement de l'état) | sops |
| `machines/<nom>/` | Tout ce qui est dans la VM : disque, réseau, services, fiche `README.md` | clan |

## Fonctionnement

1. `just tofu proxmox apply` crée la VM : UEFI, disque importé d'une image
   cloud Debian, **une seule** carte virtio, sur le VLAN de la VM, avec une MAC
   fixe. cloud-init dépose la clé SSH admin sur l'utilisateur `debian` (sudo
   sans mot de passe) et pose l'IP fixe.
2. `clan machines install` se connecte à cette Debian (nixos-anywhere, kexec),
   partitionne le disque avec disko et installe NixOS. cloud-init ne sert plus
   ensuite.
3. Mises à jour : `just nixos-update <nom>` (qui lance `clan machines update`), comme toute machine clan. OpenTofu ne
   sert plus que pour changer le matériel virtuel ou reconstruire la VM.

## Créer une VM

### 1. Choisir les valeurs

| Valeur | Règle |
|---|---|
| Nom | `<rôle>-<nn>`, deux chiffres (INFRA.md, « Nommage des machines ») |
| id de VM | libre sur le nœud (`qm list`), 100 ou plus |
| VLAN | celui du rôle de la VM, une seule carte (INFRA.md, « Plan réseau ») : les autres VLAN passent par le routeur, l'administration aussi |
| IP | une adresse libre du VLAN, hors plage DHCP ; passerelle `192.168.<id vlan>.254` (Mikrotik) |
| MAC | dérivée de l'id : `BC:24:11:<id / 256>:<id % 256>:00` (en hexadécimal) |
| Taille | INFRA.md, « Découpage en instances » (budget RAM du nœud) |

### 2. Déclarer la VM (`infra/tofu/proxmox/vms.tf`)

Ajouter une entrée dans `local.vms` :

```hcl
<nom> = {
  vm_id     = <id>
  cores     = 2
  memory    = 4096 # Mio
  disk_size = 32   # Gio
  tags      = ["<rôle>"]
  nics = [
    { bridge = "br-<vlan>", address = "192.168.<id vlan>.<n>/24", gateway = "192.168.<id vlan>.254" },
  ]
}
```

L'IP est déclarée deux fois : ici pour la Debian de démarrage (cloud-init), et
dans `machines/<nom>/configuration.nix` pour NixOS. Les deux doivent être
identiques.

Ne pas appliquer tout de suite : la machine clan se prépare d'abord, pour
installer NixOS juste après la création de la VM.

### 3. Créer la machine clan (`machines/<nom>/`)

Copier `machines/k3s-priv-01/` et adapter :

| Fichier | À changer |
|---|---|
| `configuration.nix` | commentaire d'en-tête, `homelab.host` (hostname, description, adresse, passerelle, `nproc` = nombre de vCPU), DNS, `adminSources` (qui peut ouvrir SSH), fonctionnalités |
| `networking.nix` | `mac` : la MAC de l'étape 1, en minuscules ; nom de l'interface = nom du VLAN |
| `disko.nix` | btrfs sur `/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0` (premier disque de toute VM). Nœud k3s : garder celui de k3s-priv-01 (template `btrfs-k3s-node`, avec le sous-volume `@k3s-storage` des PVC). Autre VM : `just nixos-apply-disko <nom> btrfs-single-disk-subvolumes scsi-0QEMU_QEMU_HARDDISK_drive-scsi0` |
| `README.md` | la fiche de la machine (valeurs, installation, mise à jour) |

Pas de ZFS dans la VM (le nœud range déjà son disque sur ZFS) ni de
`facter.json` : le matériel virtuel est décrit dans `vms.tf`, et le profil
`qemu-guest` charge les pilotes virtio.

Inscrire la machine dans `machines/flake-module.nix`, dans les mêmes instances
que `k3s-priv-01` (`inventory.machines`, `base`, `users-root`, `user-badele`,
`sshd-basic`, `tor`), avec son IP dans l'instance `internet` (adresse utilisée
par `clan machines update`).

Côté Mikrotik : la règle qui laisse le poste d'admin joindre la VM (22), et
celles des services qu'elle publie.

```bash
git add machines/<nom> machines/flake-module.nix
nix eval .#nixosConfigurations.<nom>.config.networking.hostName
```

Les vars de la machine (clés SSH, mots de passe, token k3s…) n'ont pas à être
générées à la main : `just nixos-install` et `just nixos-update` créent celles
qui manquent, posent les questions éventuelles et les commitent.

### 4. Créer la VM

```bash
just tofu proxmox plan         # relire : seulement la nouvelle VM (et l'image la première fois)
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate   # chiffré
just tofu proxmox output vms                   # IP et commande d'installation

ssh-keygen -R <IP>
ssh debian@<IP> 'hostname; ip -br addr'   # Debian, son IP
```

### 5. Installer NixOS

```bash
just nixos-install <nom> debian@<IP>
```

La VM redémarre sous NixOS, avec la même IP (posée maintenant par
`networking.nix`) et sa clé d'hôte clan : oublier celle de la Debian.

```bash
ssh-keygen -R <IP>
ssh root@<IP> 'hostname; ip -br addr; ip route; systemctl is-active qemu-guest-agent'
```

### 6. Documenter

- Fiche `machines/<nom>/README.md`.
- Une ligne dans le tableau « All Hosts » du [README](../README.md), groupe
  NixOS / clan.
- Le tableau « VMs » de [infra/tofu/proxmox/README.md](../infra/tofu/proxmox/README.md).

## Console de secours

La console série de la VM ne dépend pas de son réseau : c'est Proxmox qui
l'affiche.

```bash
ssh -t root@<nœud> qm terminal <id>   # Entrée pour l'invite, Ctrl+O pour quitter
```

- `ssh -t` est obligatoire : sans terminal, socat échoue
  (`tcgetattr … Inappropriate ioctl for device`).
- Login `root`, mot de passe : `clan vars get <nom> user-password-root/user-password`.
- Avant `clan machines install`, c'est la Debian de démarrage qui répond : son
  invite s'affiche, mais elle n'a pas de mot de passe.
- Côté NixOS, il faut `console=ttyS0,115200` dans `boot.kernelParams` (déjà dans
  `machines/k3s-priv-01/configuration.nix`) ; sinon la console série reste
  muette. La console web (écran) marche dans tous les cas.

## Mettre à jour

```bash
just nixos-update <nom>
```

## Changer le matériel virtuel

Modifier l'entrée dans `vms.tf`, puis `just tofu proxmox plan`,
`just tofu proxmox apply` et commiter `terraform.tfstate`.

- CPU et RAM : changés sur place, la VM redémarre.
- Disque : agrandi sur place (jamais réduit). Dans la VM, agrandir ensuite la
  partition puis le système de fichiers (`growpart /dev/sda 3`,
  `btrfs filesystem resize max /`).
- MAC ou IP : à changer aussi dans `machines/<nom>/`, et à déployer **avant**
  (sinon la VM redémarre sans réseau ; secours : console).

## Reconstruire

Le disque est effacé : les données doivent être ailleurs (sauvegardes sur
s3-01, Git).

```bash
just tofu proxmox plan -replace='proxmox_virtual_environment_vm.nixos["<nom>"]'
just tofu proxmox apply
git add infra/tofu/proxmox/terraform.tfstate
ssh-keygen -R <IP>
just nixos-install <nom> debian@<IP>
```

Les vars clan (clés SSH d'hôte, mots de passe, clé age) sont conservées : la
machine reconstruite garde son identité.

## Supprimer

Retirer l'entrée de `vms.tf`, puis `just tofu proxmox plan`,
`just tofu proxmox apply` (le disque est supprimé) et commiter
`terraform.tfstate`. Ensuite
`clan machines delete <nom>`, et retirer la machine de
`machines/flake-module.nix` et des tableaux du README.

## Dépannage

- **`tofu plan` échoue en 401** : le token manque ou a été recréé. Voir
  PROXMOX.md, puis `just pve-decrypt <nœud>`.
- **Erreur de déchiffrement de l'état** : `TF_VAR_state_passphrase` vide
  (clé age absente) ou différente de celle qui a chiffré l'état. Sans la bonne
  phrase de passe, l'état est illisible : ne jamais la changer à la main.
- **Pas de SSH sur l'image Debian** : la Debian n'a pas de mot de passe, la
  console ne permet pas de s'y connecter ; elle montre seulement le démarrage
  et les erreurs de cloud-init. Vérifier ce qui a été donné à cloud-init depuis
  le nœud : `qm cloudinit dump <id> network` et `qm cloudinit dump <id> user`.
- **`clan machines install` refuse l'utilisateur `debian`** : non testé encore.
  Essayer `username = "root"` dans le bloc `user_account` de `vms.tf`, puis
  reconstruire la VM.
- **`clan machines install` ne trouve pas le disque** : `ls /dev/disk/by-id/`
  dans la Debian. Le disque doit être `scsi-0QEMU_QEMU_HARDDISK_drive-scsi0`.
- **Pas de réseau après l'installation** : la MAC de `networking.nix` ne
  correspond pas à `vms.tf` (`ip -br link` depuis la console :
  `ssh -t root@<nœud> qm terminal <id>`, Entrée pour l'invite, Ctrl+O pour
  quitter).
- **SSH refusé alors que la VM répond** : l'IP source n'est pas dans
  `adminSources`, ou la règle du Mikrotik manque.
