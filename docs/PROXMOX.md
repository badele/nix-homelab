# Proxmox VE — installation automatisée et configuration

Ce document explique comment installer un nœud Proxmox VE **sans intervention**
à partir du repo, puis le configurer avec **Ansible**.

- Pour installer une machine, suis
  [Installer une nouvelle machine](#installer-une-nouvelle-machine) étape par
  étape.
- La partie [Référence](#référence) détaille chaque mécanisme et le dépannage.

Pour l'architecture d'ensemble (Proxmox, NixOS et quadlets), voir
[INFRA.md](../INFRA.md).

## Fichiers

| Fichier                                          | Rôle                                                                                                   |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------ |
| `infra/proxmox/nodes/<nœud>/answer.toml.tmpl`  | Réponses de l'installeur : disque, réseau de bootstrap, clés SSH, fuseau horaire, etc.                 |
| `infra/proxmox/nodes/<nœud>/first-boot.sh`     | Script exécuté une fois après l'installation                                                           |
| `infra/proxmox/nodes/<nœud>/secrets.sops.yaml` | Secrets du nœud chiffrés (sops + age, même clé admin que clan) : `root_password`, `root_password_hash`, `tofu_api_token` (écrit par Ansible) |
| `infra/proxmox/ansible/`                         | Configuration du nœud après l'installation : `site.yml`, `inventory.yml` (IP mgmt), `host_vars/<nœud>.yml`, rôles `base`, `tofu_access`, `gpu_passthrough` |
| `.sops.yaml`                                     | Règle de chiffrement des `secrets.sops.yaml` de chaque nœud                                            |
| `infra/proxmox/build/`                           | ISO générées et disques de test (ignoré par git)                                                       |

Documentation officielle : <https://pve.proxmox.com/wiki/Automated_Installation>

## Prérequis

Sur le poste admin :

- `sops` et la clé age admin (`~/.config/sops/age/keys.txt`, la même que pour
  clan) ;
- `podman` pour générer l'ISO dans un conteneur Debian, car
  `proxmox-auto-install-assistant` n'est pas dans nixpkgs ;
- `openssl` pour hacher le mot de passe root ;
- `nix` pour le test QEMU (`nix shell nixpkgs#qemu`) ;
- `ansible` pour la configuration après l'installation (fourni par le devshell
  du repo) ;
- l'**ISO officielle** Proxmox VE 9.x, téléchargée depuis
  <https://www.proxmox.com/en/downloads> (vérifier son SHA256).

Sur le nœud :

- démarrage USB autorisé dans le BIOS/UEFI (Secure Boot accepté par Proxmox,
  mais plus simple désactivé) ;
- virtualisation (VT-x/VT-d) activée ;
- le port du switch configuré en **trunk** : lan (254) non tagué, VLAN
  32/40/240/244 tagués.

## Installer une nouvelle machine

Cette procédure est générique. Les valeurs propres à chaque nœud (matériel, IP,
MAC, disque, procédure concrète) sont dans sa fiche
`infra/proxmox/nodes/<nœud>/README.md`.

Dans la suite, `<nœud>` est le nom de la machine (ex. `pve-01`, voir « Nommage
des machines » dans INFRA.md), `<N>` son suffixe IP (ex. `16`, ce qui donne
`192.168.240.16`) et `<mac>` la MAC de sa carte
réseau trunk.

| Cas                                                                                        | Étapes |
| ------------------------------------------------------------------------------------------ | ------ |
| **Nouvelle installation** : le dossier `infra/proxmox/nodes/<nœud>/` n'existe pas encore | 1 à 10 |
| **Réinstallation** : le dossier existe déjà (Proxmox à réinstaller)                        | 3 à 9  |

Dans les deux cas, l'installeur **efface le disque**.

### Étape 1 — Relever les infos du matériel

Depuis un système live sur la machine, ou depuis l'OS actuel :

```bash
ip -br link                        # MAC de la carte réseau trunk
lsblk -d -o NAME,SIZE,MODEL        # disque(s) cible(s), ex. nvme0n1
```

Choisis aussi le **suffixe IP** `<N>` de la machine : `192.168.254.<N>` pour le
bootstrap, `192.168.240.<N>` pour l'admin.

### Étape 2 — Créer les fichiers du nœud

Copie le dossier d'un nœud existant (`<modèle>`), celui dont le matériel
ressemble le plus :

```bash
ls infra/proxmox/nodes/                  # nœuds existants
cp -r infra/proxmox/nodes/<modèle> infra/proxmox/nodes/<nœud>
rm -f infra/proxmox/nodes/<nœud>/secrets.sops.yaml   # secret du modèle, à ne pas réutiliser
```

Dans `infra/proxmox/nodes/<nœud>/answer.toml.tmpl`, modifie :

| Clé                          | Exemple                                                                             |
| ---------------------------- | ----------------------------------------------------------------------------------- |
| `fqdn`                       | `<nœud>.ma-cabane.net`                                                              |
| `cidr` (section `[network]`) | `192.168.254.<N>/24`                                                                |
| `filter.ID_NET_NAME_MAC`     | `*` suivi de la MAC sans les `:`, ex. `*aabbccddeeff`                               |
| `zfs.raid` et `disk-list`    | `raid0` et `["nvme0n1"]` pour un seul disque, `raid1` et `["sda", "sdb"]` pour deux |

Dans `infra/proxmox/nodes/<nœud>/first-boot.sh`, modifie les variables en tête
: `TRUNK_MAC` (`<mac>`), `MGMT_ADDR` (`192.168.240.<N>/24`), `FQDN`
(`<nœud>.ma-cabane.net`) et `HOST` (`<nœud>`). Si la machine n'est pas un
portable, retire le bloc « Laptop ».

### Étape 3 — Définir le mot de passe root du nœud

```bash
just pve-set-root-password <nœud>
```

Saisis un mot de passe, ou laisse vide pour en générer un aléatoire. Chaque nœud
a **son propre mot de passe**. Le mot de passe (`root_password`) et son hash
(`root_password_hash`, utilisé par l'installeur) sont chiffrés dans
`infra/proxmox/nodes/<nœud>/secrets.sops.yaml`. Pour le retrouver :
`just pve-decrypt <nœud>`. Si un hash fuit (par exemple via une clé USB
d'installation perdue), seul ce nœud est exposé.

Réinstallation : passe cette étape pour garder le mot de passe actuel, ou
relance-la pour le changer.

### Étape 4 — Générer l'ISO

```bash
just pve-iso <nœud> ~/Downloads/proxmox-ve_9.x-1.iso
```

La recette doit afficher que `answer.toml` est valide et produire
`infra/proxmox/build/proxmox-ve-auto-<nœud>.iso`.

### Étape 5 — Tester en VM (recommandé)

```bash
just pve-iso-test <nœud> <mac>
```

L'installation doit se dérouler seule. Il est normal que le réseau mgmt échoue
en VM : environ 2 minutes après le premier démarrage, le garde-fou remet la
config réseau d'origine et redémarre.

La VM **n'est pas joignable** en `192.168.254.<N>` depuis le poste (ni ping, ni
curl) : ce réseau n'existe qu'à l'intérieur de QEMU. Connecte-toi par les ports
redirigés :

```bash
curl -k https://127.0.0.1:8006/       # ou https://127.0.0.1:8006 dans le navigateur
ssh -p 2222 root@127.0.0.1
```

Détails : [Test en VM](#test-en-vm).

### Étape 6 — Écrire la clé USB

Une seule fois par poste admin (la même clé sert pour tous les nœuds), déclare
la clé USB qui a le droit d'être effacée :

```bash
just pve-usb-register
```

La recette liste les disques USB branchés. Celui que tu choisis est enregistré
par son identifiant matériel
(`/dev/disk/by-id/usb-<fabricant>_<modèle>_<n° de série>`) dans
`infra/proxmox/.usbkey-id`, un fichier unique pour tous les nœuds et ignoré par
git, car il est propre à ton poste. On n'utilise pas l'UUID de la clé : c'est
celui de son système de fichiers, que `dd` remplace à chaque écriture.

Puis, à chaque installation :

```bash
just pve-usb-write <nœud>
```

Avant d'écrire, la recette vérifie que :

- l'ISO du nœud existe ;
- la clé enregistrée est branchée. **Aucune autre clé ne sera écrite**, même si
  elle est branchée sur le même port ;
- c'est un disque entier, USB et amovible, qui ne porte aucun point de montage
  système ;
- tu confirmes en tapant le nom du nœud.

Elle démonte ensuite les partitions de la clé et lance `sudo dd`.

Pour changer de clé, relance `just pve-usb-register`.

> ⚠️ Cette clé **efface le disque** de la machine sur laquelle elle démarre,
> sans rien demander. Elle contient aussi le hash du mot de passe root. Range-la
> en lieu sûr.

### Étape 7 — Installer

1. Sauvegarde les données de la machine si elle était déjà utilisée.
2. Branche la clé USB et le câble réseau trunk.
3. Démarre sur la clé (F12 sur Dell) et laisse l'installeur choisir **Automated
   Installation**.
4. Retire la clé quand la machine redémarre.
5. Attends environ 10 minutes : installation, redémarrage, premier démarrage
   (`first-boot.sh`), puis nouveau redémarrage.

### Étape 8 — Vérifier

Réinstallation : le nœud a une **nouvelle clé SSH d'hôte**. Oublie d'abord
l'ancienne sur ton poste, sinon `ssh` et Ansible refusent de se connecter
(`REMOTE HOST IDENTIFICATION HAS CHANGED` ; `accept-new` ne remplace pas une
clé déjà connue) :

```bash
ssh-keygen -R 192.168.240.<N>
ssh-keygen -R 192.168.254.<N>   # IP de bootstrap, si tu t'y étais connecté
```

Puis :

```bash
ssh root@192.168.240.<N>
```

Puis ouvre `https://192.168.240.<N>:8006` (utilisateur `root`, realm _Linux
PAM_).

- **Rien ne répond sur `192.168.240.<N>` mais `192.168.254.<N>` répond** : le
  garde-fou a remis la config réseau d'origine, voir [Dépannage](#dépannage).
- **Ça répond** : lance les
  [vérifications complètes](#vérifications-après-installation).

### Étape 9 — Configurer avec Ansible

Nouvelle installation : déclare le nœud dans `infra/proxmox/ansible/inventory.yml`
(`ansible_host: 192.168.240.<N>`) et crée `infra/proxmox/ansible/host_vars/<nœud>.yml`
en copiant celui d'un nœud existant (ARC ZFS, GPU).

```bash
just pve-upgrade <nœud>                    # apt dist-upgrade, redémarre si nécessaire
just pve-configure <nœud> --check --diff   # à blanc
just pve-configure <nœud>                  # applique
```

`pve-upgrade` met le système à jour (`apt dist-upgrade`, la méthode recommandée
par Proxmox) et redémarre le nœud seulement si nécessaire (nouveau noyau ou
`/var/run/reboot-required`), puis attend son retour. Le playbook de configuration installe les paquets de base, active `smartd`, plafonne l'ARC ZFS,
puis crée l'accès d'OpenTofu (`tofu@pve` et son token, dont le secret est rangé
dans `secrets.sops.yaml`). Il peut être relancé sans risque. Détails :
[Configuration du nœud (Ansible)](#configuration-du-nœud-ansible).

Réinstallation : l'ancien token a disparu avec le système, mais son secret est
encore dans `secrets.sops.yaml`. Le playbook le détecte (le token n'existe pas)
et en crée un nouveau, qui remplace l'ancien secret.

### Étape 10 — Commiter (nouvelle installation)

Avant de commiter, complète la fiche `infra/proxmox/nodes/<nœud>/README.md`
(matériel, réseau, limites ; copie celle d'un nœud existant) et ajoute le nœud
au tableau « All Hosts » du `README.md`, dans le groupe Proxmox.

```bash
git add infra/proxmox/nodes/<nœud> infra/proxmox/ansible README.md
git commit -m "proxmox: add <nœud>"
```

---

## Déroulement de l'installation

L'installeur :

- repère la carte réseau dont la MAC correspond (`filter.ID_NET_NAME_MAC`) ;
- crée `rpool` en ZFS sur les disques de `disk-list` (**ils sont entièrement
  effacés**) ;
- configure l'IP de bootstrap (`192.168.254.<suffixe>/24`) ;
- redémarre.

Ensuite, premier démarrage : `first-boot.sh` puis redémarrage. Deuxième
démarrage : `pve-net-guard`.

## Configuration au premier démarrage (`first-boot.sh`)

Exécuté une seule fois par `proxmox-first-boot` (`ordering = "network-online"`).

| Étape           | Détail                                                                                                        |
| --------------- | ------------------------------------------------------------------------------------------------------------- |
| Sauvegarde      | `/etc/network/interfaces`, `/etc/hosts` et `/etc/resolv.conf` sont copiés dans `/root/first-boot-backup/`     |
| Dépôts APT      | Suppression de `pve-enterprise` et `ceph` (enterprise), ajout de `pve-no-subscription` (format deb822)        |
| Portable        | logind : fermeture du capot ignorée. Modules wifi (`iwlwifi`) et bluetooth (`btusb`) blacklistés              |
| Nom de la carte | `/etc/systemd/network/10-trunk.link` : la carte de MAC `TRUNK_MAC` s'appelle `trunk`, puis `update-initramfs` |
| Réseau          | amorçage : `vmbr0` VLAN-aware sur `trunk`, `vmbr0.240` → `MGMT_ADDR`, passerelle `192.168.240.254`. Remplacé ensuite par les bridges par VLAN du rôle Ansible `network` |
| `/etc/hosts`    | le nom du nœud pointe vers l'IP mgmt, indispensable à `pve-cluster`                                           |
| DNS             | `/etc/resolv.conf` → `192.168.240.1`, search `ma-cabane.net`                                                  |
| Garde-fou       | Installation et activation de `pve-net-guard.service`                                                         |
| Fin             | Redémarrage, pour appliquer le renommage de la carte et le réseau                                             |

Logs : `/var/log/first-boot-<nœud>.log` et
`journalctl -b -1 -u 'proxmox-first-boot*'`.

### Plan réseau

Après le rôle Ansible `network` (le first-boot ne pose qu'un réseau d'amorçage,
`vmbr0` VLAN-aware + `vmbr0.240`) : **un bridge Linux par VLAN**, comme sur les
hôtes NixOS. Les VM choisissent leur réseau par le nom du bridge, sans tag VLAN
dans leur configuration.

```
                switch (trunk) : non tagué = lan 254 ; tagués 32 40 240 244
                        │
                      trunk  (carte réseau)
       ┌──────────┬─────┴──────┬────────────┬────────────┐
       │      trunk.240    trunk.32     trunk.244     trunk.40
    br-lan     br-mgmt      br-dmz      br-infra      br-iot
   (VM lan)  192.168.240.x  (VM dmz)    (VM infra)    (VM iot)
             (admin PVE)
```

| VLAN          | Nom   | Réseau           | Usage côté Proxmox           |
| ------------- | ----- | ---------------- | ---------------------------- |
| — (non tagué) | lan   | 192.168.254.0/24 | `br-lan` : VM du lan, IP de bootstrap |
| 240           | mgmt  | 192.168.240.0/24 | `br-mgmt` : **seule IP de l'hôte** (UI, SSH) |
| 244           | infra | 192.168.244.0/24 | `br-infra` : VM d'infrastructure |
| 32            | dmz   | 192.168.32.0/24  | `br-dmz` : VM exposées |
| 40            | iot   | 192.168.40.0/24  | `br-iot` : VM domotique |

L'hôte n'a d'IP que sur `br-mgmt` : une IP sur la dmz ou l'iot y exposerait
l'interface Proxmox et SSH. Les bridges sont déclarés par nœud dans
`infra/proxmox/ansible/host_vars/<nœud>.yml` (`pve_bridges`).

Pour attacher une VM à un VLAN : _Hardware → Network Device → Bridge
`br-infra`_ (sans tag). Plus tard, ce sera fait par OpenTofu.

### Garde-fou réseau (`pve-net-guard`)

Au démarrage qui suit `first-boot.sh`, le service envoie un ping à la passerelle
mgmt toutes les 5 s pendant 2 min :

- **elle répond** : la config est conservée et le service se désactive ;
- **elle ne répond pas** : les fichiers sauvegardés sont restaurés, le `.link`
  est supprimé, l'initramfs régénéré, puis la machine redémarre. Le nœud
  redevient joignable sur son **IP de bootstrap** (`192.168.254.<suffixe>`, non
  taguée).

## Vérifications après installation

| Vérification     | Commande                                                                | Attendu                                       |
| ---------------- | ----------------------------------------------------------------------- | --------------------------------------------- |
| Interface web    | `https://192.168.240.<suffixe>:8006`                                    | page de connexion (realm _Linux PAM_, `root`) |
| Garde-fou        | `journalctl -b -1 -u pve-net-guard; systemctl is-enabled pve-net-guard` | « network config kept », `disabled`           |
| first-boot       | `cat /var/log/first-boot-<nœud>.log`                                    | se termine par « first-boot done »            |
| Nom de la carte  | `ip -br link show trunk`                                                | `trunk UP`                                    |
| VLAN             | `bridge vlan show dev trunk`                                            | 1 PVID, 32, 40, 240, 244                      |
| ZFS              | `zpool status rpool` ; `zfs get compression rpool`                      | `ONLINE`, `lz4`                               |
| ARC              | `cat /sys/module/zfs/parameters/zfs_arc_max`                            | `4294967296`                                  |
| Dépôts           | `apt update`                                                            | aucune erreur 401 enterprise                  |
| Capot (portable) | fermer l'écran                                                          | la machine reste joignable                    |
| Version          | `pveversion`                                                            | `pve-manager/9.x`                             |

## Dépannage

### L'installation automatique ne démarre pas ou s'arrête

- Message _no network interface matched_ : le filtre `ID_NET_NAME_MAC` ne trouve
  pas la carte. Vérifier que la carte est bien branchée. Dans le shell de
  l'installeur (Ctrl+Alt+F3 ou `debug`) :
  `udevadm info /sys/class/net/* | grep ID_NET_NAME_MAC`.
- Disque introuvable : `lsblk` dans le shell de l'installeur, puis ajuster
  `disk-list` ou utiliser `filter.ID_SERIAL`.
- `reboot-on-error = false` : en cas d'erreur, l'installeur reste affiché pour
  qu'on puisse lire le message.

### Le nœud n'est pas joignable sur son IP mgmt

1. Essayer l'IP de bootstrap (`192.168.254.<suffixe>`). Si elle répond, le
   garde-fou a remis la config d'origine :
   ```bash
   journalctl -b -1 -u pve-net-guard
   cat /var/log/first-boot-<nœud>.log
   ```
   Causes probables : mauvaise passerelle mgmt (`192.168.240.254`, le
   Mikrotik ; `192.168.240.1` répond au ping mais ne route pas vers Internet), VLAN 240 non tagué sur le port du switch, ou
   carte non renommée.
2. Si rien ne répond : console locale (écran et clavier) :
   ```bash
   ip -br addr; ip route; bridge vlan show
   cp /root/first-boot-backup/interfaces /etc/network/interfaces && ifreload -a
   ```

### Relancer la configuration à la main

`first-boot.sh` est conçu pour une seule exécution. Pour réappliquer la config
réseau, le plus simple est de réinstaller (une dizaine de minutes). Sinon,
copier le script sur le nœud et l'exécuter après avoir restauré les fichiers de
`/root/first-boot-backup/`.

## Configuration du nœud (Ansible)

Après l'installation, la configuration au niveau Debian est faite par Ansible
(`infra/proxmox/ansible/`). Le réseau reste géré par `first-boot.sh`, et les
objets de l'API Proxmox (stockages, pare-feu, VM…) par OpenTofu. Répartition
détaillée : [INFRA.md](../INFRA.md), « Configuration du nœud ».

```bash
just pve-configure <nœud> --check --diff   # à blanc : montre les changements
just pve-configure <nœud>                  # applique
just pve-configure <nœud> --tags tofu      # un seul rôle (base, tofu, gpu)
just pve-upgrade <nœud>                    # mise à jour + redémarrage si nécessaire
just pve-upgrade <nœud> -e pve_upgrade_reboot=false   # sans redémarrer
```

| Rôle | Ce qu'il fait |
|---|---|
| `base` | paquets (smartmontools, lm-sensors, htop, iotop-c, tmux), `smartd`, plafond de l'ARC ZFS (`pve_zfs_arc_max`) |
| `tofu_access` | rôle `Tofu`, utilisateur `tofu@pve`, droits sur `/`, token API `tofu@pve!tofu` ; le secret est rangé dans `infra/proxmox/nodes/<nœud>/secrets.sops.yaml` (`tofu_api_token`), puis testé sur l'API |
| `network` | `/etc/network/interfaces` : un bridge `br-<nom>` par VLAN (`pve_bridges`), IP sur le seul bridge mgmt, IPv6 désactivé sauf sur `lo` (`pve_disable_ipv6`). Validé par `ifquery`, appliqué par `ifreload -a` avec **retour arrière automatique** : un timer systemd restaure l'ancienne config au bout de 3 min si Ansible ne se reconnecte pas |
| `upgrade` | seulement via `just pve-upgrade` (tag `upgrade`, jamais lors d'un `pve-configure`) : `apt dist-upgrade`, puis redémarrage si un nouveau noyau est installé ou si `/var/run/reboot-required` existe (désactivable : `-e pve_upgrade_reboot=false`). Le redémarrage arrête les VM du nœud |
| `gpu_passthrough` | si `pve_gpu_passthrough_ids` est renseigné (`host_vars/<nœud>.yml`) : GPU réservé à vfio-pci, pilotes hôte bloqués ; redémarrage nécessaire |

Variables par nœud : `infra/proxmox/ansible/host_vars/<nœud>.yml`. Nouveau
nœud : l'ajouter dans `inventory.yml` (IP mgmt).

Token perdu (le secret n'est affiché qu'une fois par Proxmox) :

```bash
ssh root@192.168.240.<N> pveum user token remove tofu@pve tofu
just pve-configure <nœud> --tags tofu
```

Lire le token : `sops -d --extract '["tofu_api_token"]' infra/proxmox/nodes/<nœud>/secrets.sops.yaml`.

## Étapes suivantes (non implémentées)

- **OpenTofu** (provider `bpg/proxmox`) : configuration du nœud par l'API
  (dépôts, pare-feu, envoi des métriques, correspondance PCI du GPU), templates
  de VM (NixOS via `nixos-generators`, Debian cloud-init), VM/LXC avec leur tag
  VLAN, VM ollama avec le GPU.
- Remplacement du dossier `terraform/` actuel (son `terraform.tfstate` est
  commité, à sortir du repo).
