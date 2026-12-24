# Architecture GitOps : (Proxmox ou cloud) + OpenTofu + NixOS + k3s (Flux / Helm)

## Contexte

Aujourd'hui tout vit dans un seul flake (`flake.nix`, un seul `flake.lock`, plus de 15 inputs) : OS, réseau, et
applications (`modules/nixos/features/*`). Les applis prises dans nixpkgs (ollama, open-webui, victoriametrics…)
dépendent du lock commun : en mettre une à jour oblige à toucher le lock, donc tous les hôtes. Les applis déjà en
conteneur (`mkRootlessPodmanService` dans `modules/nixos/homelab/helpers.nix`) ont des images non épinglées, que
Renovate ne peut pas suivre.

Objectifs :
- un fonctionnement **GitOps** à la manière de k8s ou Netlify : une PR par mise à jour, merge = déploiement, en
  **pull** ; mise à jour **d'une seule appli** sans toucher au reste ;
- une **base commune** pour les domaines, certificats, load balancer, DNS, sans la réécrire pour chaque appli ;
- profiter de l'**écosystème Helm** (charts officiels, Renovate, Flux) ;
- **pas d'infra surdimensionnée** : pas de cluster 3 nœuds pour quelques services. La haute disponibilité n'est pas
  un objectif (elle n'existait pas avec hangar16) ;
- en revanche, **pouvoir reconstruire l'infra rapidement** à partir de Git, d'une clé et des sauvegardes ;
- **publier des services directement sur la fibre**, dans un cluster **public** isolé (DMZ), séparé du cluster
  **privé** qui porte les applis internes ;
- **indépendance vis-à-vis de l'hébergeur** : la même infra doit pouvoir monter sur **Proxmox + NixOS + k3s**
  (maison) ou sur **un hébergeur cloud (ex. Hetzner) + NixOS + k3s** (reprise après sinistre).

## Vue d'ensemble

```
OpenTofu                       clan                           Flux
crée la machine vide      →    installe NixOS + k3s      →    déploie infra commune + applis
(VM Proxmox ou serveur         (nixos-anywhere, disko,        (depuis Git)
 cloud, disque, IP, DNS…)       services.k3s)
```

```
                 Internet (fibre)
                      │ 80/443 seulement (redirection sur le routeur)
                      ▼
Proxmox (pve-01)                 ISO auto-install ; VM/LXC créés par OpenTofu ; VM jetables (pas de vzdump)
├── VM k3s-pub-01 (VLAN 32 dmz)  k3s mono-nœud, Flux → kubernetes/clusters/public : applis publiées
├── VM k3s-priv-01 (VLAN 244)    k3s mono-nœud, Flux → kubernetes/clusters/private : applis internes
├── LXC dns-01, VM gpu-01        DNS et ollama (GPU) : ce qui doit rester hors des clusters
└── hôte Proxmox (VLAN 240 mgmt)
s3-01, N40L (VLAN 244)           NixOS bare metal : Garage (S3 : sauvegardes + buckets de test) → rclone → S3 hors site ;
                                 candidat pour DNS et sonde gatus qui survivent à une panne de pve-01
Cloud (ex. Hetzner, optionnel)   reprise après sinistre (même module k3s, mêmes manifestes) + sauvegardes hors site
Serveurs distants                NixOS + clan + comin (podman rootless pour les applis)
```

| Couche | Outil | Rôle | Rythme | Déploiement |
|---|---|---|---|---|
| 0. Hyperviseur maison | Proxmox : ISO auto-install, **Ansible** (système), OpenTofu (API) | Installer et configurer le nœud physique | très rare | push manuel (`just`) |
| 1. Machines | **OpenTofu** (`bpg/proxmox`, `hcloud`…) | Créer les machines vides et leurs ressources (disque, réseau, IP, pare-feu cloud, DNS public, bucket S3) | rare | push manuel (`tofu plan` puis `apply`) |
| 2. Socle NixOS | flake + **clan**, branche stable | Installer et configurer NixOS **et k3s** | lent (lock ~ mensuel) | `clan machines install/update` ou comin |
| 3. Plateforme et applis | k3s + **Flux** + Helm, Renovate | Tout ce qui tourne dans le cluster | rapide, par appli | pull (Flux) |
| S. Sauvegardes (transverse) | **Garage** (S3) sur s3-01 (HP MicroServer N40L), NixOS + clan en bare metal, **rclone** vers le S3 hors site | Stocker les sauvegardes de tous les clusters, indépendamment de pve-01 et de k3s | rare | `clan machines update` |

La couche **S** est transverse : elle n'utilise ni Proxmox (couche 0) ni OpenTofu (couche 1), seulement NixOS + clan
directement sur la machine physique, et ne dépend d'aucun cluster. C'est volontaire : elle doit continuer de
fonctionner quand pve-01 ou k3s sont en panne, puisque c'est d'elle que part la restauration. Détails : section
« Machine de stockage S3 : s3-01 ».

OpenTofu **n'installe pas k3s** : il crée la machine sur laquelle clan installe ensuite NixOS et k3s. Le contrat entre
les couches 1 et 2 est volontairement minimal : *une machine x86_64 avec un disque et un accès SSH root, sous
n'importe quel Linux*. `clan machines install` (nixos-anywhere) démarre en kexec depuis ce Linux, partitionne avec
disko et installe NixOS.

Le point clé : **NixOS gère la machine et k3s, Flux gère tout ce qui tourne dans k3s.** Les versions des applis
vivent dans les `HelmRelease` et les manifestes du dossier `kubernetes/`, pas dans `flake.lock`. Le lock ne concerne
plus que le socle.

## Où vit la configuration d'une machine

La configuration d'une machine est rangée selon **l'outil qui la gère** :

| Géré par | Dossier | Exemples |
|---|---|---|
| clan / NixOS | `machines/<nom>/` (fiche : `machines/<nom>/README.md`) | s3-01, constellation, houston, gagarin |
| Proxmox : ISO auto-install, Ansible, OpenTofu (API) | `infra/proxmox/nodes/<nom>/` (fiche, ISO, first-boot, secrets) ; variables Ansible dans `infra/proxmox/ansible/host_vars/<nom>.yml` | pve-01 |
| VM et LXC créés par OpenTofu | `infra/tofu/…` ; et en plus `machines/<nom>/` si clan y installe NixOS | k3s-priv-01, k3s-pub-01 |
| Réseau et appareils | `infra/network/<nom>/` (à venir) ; aujourd'hui une simple ligne dans le README | routeurs Mikrotik, box |

Règle : **`machines/` est réservé à clan.** Clan déclare une machine pour chaque sous-dossier de `machines/`
(`clan-core/modules/clan/module.nix`) : un dossier pour une machine non NixOS y créerait une machine fantôme et
casserait `clan machines update` et l'évaluation du flake. La liste de tous les hôtes, groupés par outil, est dans
le tableau « All Hosts » du [README](README.md).

L'ancienne machine NixOS `hangar16` (et sa variante de test `hangar16-vm`) a été retirée de clan le 2026-12-24 :
le nom désigne maintenant le nœud Proxmox de `infra/proxmox/nodes/pve-01/`. L'ancien dossier `docs/hosts/`
(fiches générées en 2023 par invoke) a été supprimé ; les fiches vivent dans le dossier de chaque machine.

### Nommage des machines

- **Infrastructure : nom de rôle** `<rôle>-<nn>`, numéroté sur deux chiffres dès la première machine. Le nom dit
  ce que fait la machine, pas le logiciel qui le fait, ni son adresse : le numéro n'est **pas** le dernier octet de
  l'IP (qui reste libre, ex. `pve-01` en `.16`, `s3-01` en `.32`).
- **Machines personnelles** (postes, portables) : nom libre (`gagarin`, `badxps`, `airlock`).
- Les clusters gardent leur nom d'exposition (`kubernetes/clusters/public`, `private`) ; les VM qui les portent
  suivent la règle des rôles.

| Rôle | Nom | État |
|---|---|---|
| Hyperviseur Proxmox | `pve-01` (anciennement hangar16) | installé |
| Stockage S3 (Garage : sauvegardes + buckets de test) | `s3-01` (anciennement blackbox) | installé |
| Nœud du cluster privé | `k3s-priv-01` | à créer |
| Nœud du cluster public | `k3s-pub-01` | à créer |
| Nœud cloud (reprise, optionnel) | `k3s-cloud-01` | à créer |
| ollama (GPU) | `gpu-01` | à créer |
| DNS (blocky) | `dns-01` | à créer |

`houston` et `constellation` (services en production) seront renommés lors de leur migration.

## Phases de construction

Règle : **une brique ne dépend que de briques construites dans une phase précédente.** On construit dans cet ordre,
et on reconstruit dans le même ordre (voir Reconstruction). Une phase est terminée quand son critère de fin est
vérifié, pas quand ses fichiers existent.

| Phase | Briques | Dépend de | Pourquoi à ce rang | État |
|---|---|---|---|---|
| **Prérequis** | Git distant, clé age admin, compte S3 hors site, réseau (VLAN, pare-feu, DNS), NixOS 26.11 | — | Sans eux, rien ne se reconstruit ni ne communique | en cours |
| **0. Socle physique** | **s3-01** (Garage), **Proxmox** sur pve-01 | Prérequis | Les deux machines physiques que tout le reste utilise : stockage des sauvegardes et hyperviseur | ✅ 0a s3-01 · ✅ 0b Proxmox |
| **1. Cluster privé** | OpenTofu, VM `k3s-priv-01`, NixOS + k3s, Flux | Phase 0 (Proxmox) | Premier cluster, sans exposition à Internet | à faire |
| **2. Infra commune du cluster** | cert-manager, external-dns, VolSync, CloudNativePG, monitoring | Phase 1, phase 0 (Garage) | La base commune doit exister avant les applis, et les sauvegardes avant les données | à faire |
| **3. Applis privées** | homepage, gatus, grafana/victoriametrics, open-webui… ; VM `gpu-01` (ollama), LXC `dns-01` | Phase 2 | Première donnée à protéger : seulement quand sauvegarde **et** restauration sont prouvées | à faire |
| **4. Cluster public** | VM `k3s-pub-01` (dmz), redirection 80/443, crowdsec, applis publiées | Phases 2 et 3 (monitoring en place) | Exposé sur Internet : en dernier, quand tout est surveillé et sauvegardé | à faire |
| **5. Cloud (optionnel)** | `k3s-cloud-01` (reprise après sinistre) | Prérequis, phase 0 (ou S3 hors site) | Seulement en cas de besoin | à faire |

En parallèle, dès la phase 1 : **Renovate + CI** (voir « En continu » plus bas).

### Prérequis (avant la phase 0)

| Étape | État |
|---|---|
| Dépôt Git distant (GitHub) | ✅ |
| Clé age admin + copie hors ligne | ✅ clé · ⬜ copie hors ligne à vérifier |
| Réseau : VLAN 254 lan, 240 mgmt, 244 infra, 32 dmz, 40 iot sur le routeur ; pare-feu inter-VLAN | ✅ VLAN · ⬜ règles inter-VLAN à formaliser |
| DNS actuel (blocky, routeur) | ✅ |
| NixOS 26.11 sur toutes les machines ([docs/NIXOS-UPGRADE.md](docs/NIXOS-UPGRADE.md)) | ✅ branche fusionnée · ⬜ déploiement sur les machines restantes |
| Compte S3 hors site (fournisseur à choisir : Hetzner Object Storage, Backblaze B2…) | ⬜ |

Critère de fin : le repo se clone ailleurs, la clé age déchiffre `clan vars`, et les VLAN mgmt/infra sont routés.

### Phase 0 : socle physique (s3-01, Proxmox)

Deux machines physiques indépendantes l'une de l'autre. s3-01 passe **en premier** : la réinstallation de pve-01
en Proxmox coupe ses services actuels, et ses données doivent pouvoir être sauvegardées avant.

**0a. s3-01 : sauvegardes (couche S) ✅ effectué (2026-12-23)**, voir « Machine de stockage S3 : s3-01 »

| Étape | État |
|---|---|
| Disques vérifiés (SMART) | ✅ |
| NixOS installé, root sur ZFS miroir (`clan machines install`, modèle disko `zfs-root-mirrored-esp`) | ✅ |
| Réseau trunk + bridges lan/mgmt/infra (`192.168.<vlan>.32`), port du switch en trunk | ✅ |
| Garage : nœud, buckets `backup-private` / `backup-public`, une clé S3 par cluster, HTTPS `garage.ma-cabane.net` | ✅ |

Critère de fin : Garage répond en HTTPS sur `garage.ma-cabane.net`, buckets et clés en place. ✅

La copie hors site et son test de restauration passent en phase 2 (ils attendent le compte S3 hors site). Les
compléments de s3-01 (`smartd`, snapshots ZFS) sont dans « En continu ».

**0b. Proxmox sur pve-01 ✅ effectué (2026-12-24)**, voir « Couche 0 : Proxmox »

| Étape | État |
|---|---|
| ISO auto-install (`infra/proxmox/nodes/pve-01/`, `just pve-iso`) | ✅ |
| Installation automatique testée en VM QEMU (`just pve-iso-test`), clé USB (`just pve-usb-write`) | ✅ |
| Proxmox VE 9.3 installé : ZFS `rpool` sain, IP `192.168.240.16`, first-boot et garde-fou réseau OK | ✅ |
| Un bridge par VLAN (`br-lan`, `br-mgmt`, `br-dmz`, `br-infra`, `br-iot`), comme l'ancien hangar16, via le rôle Ansible `network` | ✅ |
| IPv6 désactivé (sinon les bridges sans IP ont une adresse de lien local qui expose SSH et l'UI sur dmz/iot) | ✅ |
| Passerelle mgmt corrigée en `192.168.240.254` (le first-boot avait `192.168.240.1` : pas d'accès Internet) | ✅ |
| Playbook Ansible du nœud (`just pve-configure pve-01`) : paquets, smartd, ARC ZFS, utilisateur et token `tofu@pve` (secret dans sops, testé sur l'API) | ✅ |

Critère de fin : `https://192.168.240.16:8006` répond, les bridges `br-*` sont en place (IP sur `br-mgmt` seulement), le
token OpenTofu ouvre l'API. ✅

### Phase 1 : cluster privé

| Étape | État |
|---|---|
| Feature `modules/nixos/features/k3s/` ([doc](docs/features/k3s.md)) : k3s épinglé, token en clan vars, plages réseau par cluster, isolation (API et ingress par source, pods sans accès aux réseaux privés, Pod Security `baseline`) | 🔧 déployée (nœud `Ready`, v1.36.7) ; isolation réseau à valider |
| Flux démarré par Nix : option `flux` de la feature k3s (manifestes de `flux install --export`, dépôt public, clé age en clan var posée dans le cluster) ; dossier `kubernetes/clusters/private` | 🔧 déployé (4 contrôleurs prêts, dépôt lu) ; dossier du cluster à pousser sur `main` |
| Pilote en VM QEMU locale avec une appli sans état (it-tools) | ⬜ |
| `infra/tofu/proxmox` : VM `k3s-priv-01` (une carte, INFRA `192.168.244.48`) | ✅ |
| `clan machines install k3s-priv-01` (`machines/k3s-priv-01/`, procédure [docs/PROXMOX-VM.md](docs/PROXMOX-VM.md)), sous-volume `@k3s-storage` | ✅ |
| Accès de secours par la console Proxmox, sans le réseau de la VM : console série activée dans NixOS (`console=ttyS0,115200`) ; test avec `qm terminal 101` sur pve-01 (et la console web) : login root (`clan vars get k3s-priv-01 user-password-root/user-password`), `kubectl get nodes`, choix d'une génération précédente dans le menu de démarrage | ⬜ |

Critère de fin : la VM est détruite puis reconstruite depuis Git (`tofu apply` + `clan machines install`), et Flux
redéploie it-tools sans intervention.

### Phase 2 : infra commune du cluster (Flux)

| Étape | État |
|---|---|
| cert-manager, external-dns, ingress | ⬜ |
| VolSync (restic → `backup-private`), CloudNativePG (Barman → Garage) | ⬜ |
| Monitoring | ⬜ |
| Test de restauration d'un PVC et d'une base sur un cluster neuf ([docs/K3S-BACKUP.md](docs/K3S-BACKUP.md)) | ⬜ |
| `rclone sync` hors site sur s3-01 (timer systemd, identifiants en clan vars) | ⬜ (attend le compte S3) |
| Test : restaurer un dépôt restic depuis le S3 hors site | ⬜ |

Critère de fin : une appli de test avec état est restaurée automatiquement sur un cluster reconstruit, et une
restauration depuis le S3 hors site fonctionne.

### Phase 3 : applis privées

| Étape | État |
|---|---|
| Migrer de pve-01 vers k3s : homepage, gatus, grafana/victoriametrics, open-webui | ⬜ |
| Sortir ollama (VM `gpu-01`, GPU dédié) et blocky (LXC `dns-01`) du cluster | ⬜ |
| Passer à OpenEBS ZFS LocalPV avant les applis avec état importantes | ⬜ |

Critère de fin : chaque appli avec état a une sauvegarde VolSync testée.

### Phase 4 : cluster public

| Étape | État |
|---|---|
| Vérifier l'IPv4 de la fibre (CGNAT ?) | ⬜ |
| VM `k3s-pub-01` (VLAN 32), pare-feu inter-VLAN, exception DMZ → Garage (port S3) | ⬜ |
| Redirection 80/443, crowdsec, DNS public | ⬜ |
| Première appli publiée | ⬜ |

Critère de fin : l'appli publiée est surveillée, sauvegardée dans `backup-public`, et le cluster public n'atteint rien
d'autre à l'intérieur.

### Phase 5 : cloud (optionnel)

`infra/tofu/hetzner` + machine `k3s-cloud-01`. Critère de fin : une reconstruction de `public` ou `private` sur le cloud
fonctionne avec les manifestes et les sauvegardes hors site.

### En continu

- **Renovate + CI** dès la phase 1 : charts et images dans `kubernetes/`, `appImage` épinglées sur les serveurs
  distants, `flake.lock` mensuel, build des machines et `clan vars check`.
- Compléments de s3-01 : surveillance des disques (`smartd`), snapshots ZFS de `safe/var-lib`, métriques Garage
  dans VictoriaMetrics.
- Retirer `nixpkgs-master` et `nixpkgs-victoriametrics` du flake, puis les modules `features/*` devenus inutiles, au
  fur et à mesure de la phase 3.
- Accès admin : aujourd'hui, badxps est sur le LAN avec une IP fixe (réservation DHCP), et le routeur n'ouvre qu'à
  cette IP les ports d'administration de MGMT et d'INFRA. Une machine du LAN qui prend cette IP obtient les mêmes
  droits réseau (la clé SSH sur YubiKey reste nécessaire). Durcissements prévus :
  - Mikrotik : bail DHCP statique (IP liée à la MAC de badxps) et ARP `reply-only` sur le LAN, pour qu'une IP posée
    à la main ne reçoive pas de réponse ;
  - switch : sécurité de port sur le port de badxps (MAC autorisée, autres ports sans accès aux droits admin) ;
  - plus tard si besoin : tunnel WireGuard d'administration (l'accès admin exige une clé, plus une IP ; marche aussi
    de l'extérieur).

### Conséquences

- **Pas d'appli avec état avant la fin de la phase 2** (restauration locale et hors site prouvées). Le pilote k3s est une
  exception assumée : it-tools n'a pas de données.
- **Si s3-01 est perdu aussi** : le réinstaller (phase 0a), recopier les buckets depuis le S3 hors site avec
  rclone, puis reprendre à la phase 1.
- Le DNS fait partie des prérequis tant qu'il reste sur le routeur. S'il passe sur s3-01, il est installé avec la
  phase 0a.

## Choix et raisons

| Choix | Pourquoi | Écarté |
|---|---|---|
| **k3s mono-nœud** | Léger (quelques centaines de Mo), tout l'écosystème Helm/Flux, base commune fournie (ingress, cert-manager, external-dns) | Cluster 3 nœuds : sans intérêt sur un seul hôte physique. **Nomad** : licence BSL, petit écosystème, pas d'équivalent Helm |
| **Deux clusters : public et privé**, chacun dans sa VM et son VLAN | Frontière forte entre ce qui est exposé et le reste : un cluster public compromis n'a ni accès réseau ni clé pour le privé | Un seul cluster avec namespaces et NetworkPolicies : isolation plus faible, une faille du noyau ou de k3s expose tout |
| **OpenTofu** pour créer les machines | Déclaratif comme Nix : un fichier dit ce qui doit exister, `tofu plan` montre les changements avant de les appliquer. Un provider par hébergeur, même workflow partout | Création à la main ou script `qm create` / `hcloud server create` : suffisant pour 1 machine, mais ni état ni plan, et rien sur les ressources autour (pare-feu, DNS, S3) |
| **k3s installé par NixOS** (`services.k3s`) | Installation en une commande avec clan, version épinglée dans le repo, bootstrap de Flux déclaré en Nix, secrets via clan vars | Talos : très bon OS k8s, mais un outil de plus alors que clan sait déjà installer et reconstruire |
| **Flux** | Léger, déchiffrement SOPS natif, se pilote en CLI, Renovate le comprend | Argo CD : à reconsidérer si une interface web devient importante |
| **Sauvegardes applicatives vers S3** (VolSync/restic, CloudNativePG), réplication hors site par rclone | Format indépendant de l'hébergeur : restaurable sur n'importe quel k3s, restauration déclarée dans Git | vzdump / PBS : données enfermées dans Proxmox. rclone seul : pas d'historique. Stockage partagé (iSCSI) : casse l'isolation DMZ. Velero : les objets sont déjà dans Git, conflit avec Flux |
| **SOPS + age** pour les secrets k8s | Aucune infra, même clé admin que clan et Proxmox | **OpenBao** : plus tard, seulement pour des secrets dynamiques (voir Sécurité) |
| **Dokploy / Coolify** | — | PaaS basés sur Docker root, état dans leur base et non dans Git, en concurrence avec la base commune. Éventuellement en bac à sable sur un sous-domaine délégué |

## Couche 0 : Proxmox (hyperviseur maison)

### Installation automatisée de Proxmox (bare metal)

Proxmox fournit officiellement l'**installation automatisée** (depuis PVE 8.2) :
- `infra/proxmox/nodes/<nœud>/answer.toml.tmpl` décrit le clavier, le fuseau horaire, le mot de passe root (haché), les
  clés SSH, le réseau de bootstrap (filtre sur la MAC), le disque et le FS (ZFS), et un `first-boot` hook.
- `just pve-iso <nœud> <iso>` valide les réponses et produit une ISO qui s'installe sans intervention
  (`--fetch-from iso`, une ISO par nœud).
- Le **first-boot hook** (`first-boot.sh`) configure le réseau VLAN, les dépôts et les réglages propres au matériel,
  avec un garde-fou qui annule le changement réseau si la passerelle ne répond pas.

Procédure pas à pas : [docs/PROXMOX.md](docs/PROXMOX.md).

### Nœud pve-01 (anciennement hangar16)

| | |
|---|---|
| Matériel | Dell XPS 15 9530, i7-13700H (14c/20t), 32 Go, NVMe SK Hynix PC801 1 To, GPU nvidia |
| Réseau | 1 seul NIC USB Realtek r8152 `4c:ea:41:6a:9a:d1`, renommé `trunk` |
| Stockage | ZFS `raid0` mono-disque (`rpool`), lz4, ARC max 4 Gio |
| Admin | `192.168.240.16` (VLAN mgmt), web UI `https://192.168.240.16:8006` |

Fichiers : `infra/proxmox/nodes/pve-01/` (`answer.toml.tmpl`, `first-boot.sh`, `secrets.sops.yaml`).

Réseau : **un bridge Linux par VLAN** sur `trunk`, comme sur les hôtes NixOS : `br-lan` (trafic non tagué, 254),
`br-mgmt` (240), `br-dmz` (32), `br-infra` (244), `br-iot` (40), chacun sur une sous-interface `trunk.<id>`. Les VM
choisissent leur réseau par le nom du bridge, sans tag VLAN. L'hôte n'a qu'une IP, sur `br-mgmt` (une IP sur dmz ou iot
y exposerait l'UI et SSH), et IPv6 est désactivé (même les adresses de lien local, que le noyau poserait sinon sur
chaque bridge). L'installation se fait avec une IP de bootstrap `192.168.254.16` (non taguée), puis le
first-boot hook bascule sur mgmt (`vmbr0.240`, réseau d'amorçage) et redémarre ; le rôle Ansible `network` pose
ensuite les bridges. Un service `pve-net-guard` vérifie au redémarrage suivant que la passerelle mgmt
répond. Sinon il restaure la config de l'installeur et redémarre.

Le first-boot hook s'occupe aussi des points propres au portable : il ignore la fermeture du capot, désactive le
wifi et le bluetooth, et remplace le dépôt enterprise par `pve-no-subscription`.

Limites connues :
- Disque unique : pas de redondance. D'où l'importance des sauvegardes hors de pve-01 (voir Données et
  sauvegardes).
- NIC USB : si l'adaptateur est débranché, tout le réseau tombe. Le renommage par MAC évite au moins de casser les bridges
  au rebranchement.
- GPU nvidia (RTX 4050 mobile, `10de:28a1`) : **dédié à une VM ollama** (passthrough PCI, vfio-pci). Choisi plutôt
  qu'un LXC pour la sécurité de l'hôte : un LXC partage le noyau de Proxmox et y charge le pilote nvidia ; une VM
  isole ollama derrière l'hyperviseur, et l'hôte n'a aucun pilote nvidia. Le GPU est seul dans son groupe IOMMU
  (17), le passthrough est possible. Inconvénient : le GPU n'est plus partageable avec un autre invité.
- Passerelle mgmt : `192.168.240.254` (Mikrotik). `192.168.240.1` est le DNS, il répond au ping mais ne route pas vers
  Internet.

### Configuration du nœud : Ansible + OpenTofu

Proxmox est une Debian : pas de configuration déclarative à la NixOS. La configuration est répartie par niveau, et
**un objet n'est géré que par un seul outil** :

| Niveau | Exemples | Outil | Rythme |
|---|---|---|---|
| Amorçage | réseau minimal (IP mgmt), dépôts, garde-fou réseau | `first-boot.sh` (ISO) | une fois, à l'installation |
| Système Debian (fichiers, paquets, noyau) | réseau (un bridge par VLAN), paquets, smartd, ARC ZFS, vfio-pci pour le GPU, utilisateur et token `tofu@pve` | **Ansible** (`infra/proxmox/ansible/`, `just pve-configure <nœud>`) | à chaque changement, idempotent |
| Objets de l'API Proxmox | stockages, pare-feu, dépôts apt, correspondance PCI du GPU, envoi des métriques, VM, LXC | **OpenTofu**, provider `bpg/proxmox` (`infra/tofu/proxmox`) | `tofu plan` puis `apply` |

Points d'attention :
- **Amorçage du token** : OpenTofu ne peut pas créer le token qui lui sert à se connecter. Ansible crée l'utilisateur
  `tofu@pve`, son rôle et son token, et range le secret dans `infra/proxmox/nodes/<nœud>/secrets.sops.yaml`
  (`tofu_api_token`). Le secret n'est affiché qu'une fois par Proxmox : s'il est perdu, supprimer le token et relancer.
- Certaines opérations du provider exigent `root@pam` avec mot de passe (périphériques et montages d'un LXC) ; le mot
  de passe root est déjà dans le même fichier sops. Le provider utilise aussi SSH pour envoyer des fichiers
  (snippets cloud-init).
- Le rôle `Tofu` ne donne pas `Permissions.Modify` ni la gestion des utilisateurs : les droits restent gérés par
  Ansible.
- Écartés : **proxmox-nixos** (expérimental, non officiel, pour l'hyperviseur dont tout dépend), **tout en
  Ansible** (ni état ni plan pour les VM), **tout par réinstallation** (chaque réglage couperait toutes les VM).

## Couche 1 : machines (OpenTofu)

OpenTofu crée les machines vides, quel que soit l'hébergeur. Il remplace le dossier `terraform/` actuel (dont le
`terraform.tfstate` commité est à sortir du repo).

```
infra/tofu/
├── proxmox/               # provider bpg/proxmox : VM k3s-priv-01 (fait), k3s-pub-01, LXC dns-01, VM gpu-01, pare-feu VM
└── hetzner/               # provider hcloud : serveur k3s-cloud-01, pare-feu, bucket S3 (optionnel)
```

Chaque dossier décrit ses machines dans une table (`local.vms` pour Proxmox : id, CPU, RAM, disque, IP), une
entrée par machine. Pas de module commun tant qu'il n'y a qu'un hébergeur. Détails :
[infra/tofu/proxmox/README.md](infra/tofu/proxmox/README.md).

| | Proxmox (maison) | Hetzner (cloud) |
|---|---|---|
| Provider | `bpg/proxmox` (token API créé sur le nœud) | `hetznercloud/hcloud` (token API du projet) |
| Machine | VM UEFI, disque virtio sur `local-zfs`, **une seule** NIC, sur le bridge de son VLAN (`br-<vlan>`), MAC fixe ; les autres VLAN passent par le routeur ; démarre sur une image cloud Debian (cloud-init : clé SSH, IP fixes), remplacée par clan | Serveur cloud x86, image Debian de base (remplacée par clan) |
| Autour | LXC `dns-01`, VM `gpu-01` (ollama), pools, pare-feu des VM | Pare-feu Hetzner, réseau privé, DNS public, Object Storage / Storage Box pour les sauvegardes |
| Sortie | IP de la machine (`just tofu proxmox output vms`) → `clan machines install` | idem |

Règles :
- **État OpenTofu jamais en clair** : `terraform.tfstate` est chiffré par OpenTofu lui-même (AES-GCM, phrase de
  passe dans `infra/tofu/<hébergeur>/secrets.sops.yaml`) et commité. Pas de backend S3 : la reconstruction ne dépend
  que de Git et de la clé admin. Les tokens des providers sont dans des fichiers sops (même clé admin).
- Push uniquement : `just tofu <hébergeur> plan` puis `just tofu <hébergeur> apply`. Un plan se relit avant d'être
  appliqué.
- OpenTofu ne fait **que** créer et supprimer des machines et des ressources d'hébergeur. Tout ce qui est dans la
  machine relève de clan, tout ce qui est dans le cluster relève de Flux.

## Hébergeurs : Proxmox ou cloud

Seule la couche 1 change. NixOS, k3s et Flux sont identiques. Le cloud n'est **pas** la cible principale (les
services publics sont sur la fibre, voir Clusters public et privé) : il sert à la **reprise après sinistre** et aux
**sauvegardes hors site**.

| Sujet | Proxmox maison | Hetzner | Comment l'absorber |
|---|---|---|---|
| **Disque / boot** | VM UEFI, disque virtio | `/dev/sda`, BIOS ou UEFI selon le type de serveur | Une config disko par hébergeur, ou un layout hybride BIOS+EFI |
| **Réseau** | VLAN, IP privée, derrière la box | IP publique exposée | Pare-feu NixOS + pare-feu Hetzner : seuls 80/443 publics ; **API 6443 et SSH via Tailscale/NetBird uniquement** |
| **DNS** | blocky + DNS interne | DNS public | external-dns, un provider par cluster |
| **Certificats** | cert-manager DNS-01 | identique | Aucune différence |
| **Load balancer** | Traefik + klipper (k3s) | identique, sur l'IP publique | Load balancer Hetzner inutile en mono-nœud |
| **Stockage** | `local-path` sur ZFS | `local-path` sur le disque local | Identique ; CSI Hetzner optionnel |
| **Sauvegardes** | VolSync (restic) → S3 | identique | Aucune différence : même format, restaurable d'un hébergeur à l'autre |
| **GPU** | VM `gpu-01` (ollama, passthrough) | absent | ollama reste à la maison |
| **CPU** | x86_64 | x86 ou ARM | Rester en x86 au début (ARM : images multi-arch, builder aarch64) |

Principes :
- **Pas de cluster étalé** entre la maison et le cloud (latence, réseau, etcd) : chaque cluster vit sur un seul site.
- **Reprise après sinistre** : si pve-01 tombe, `public` et/ou `private` peuvent être remontés sur le cloud avec les
  mêmes manifestes et les mêmes sauvegardes. Le serveur cloud peut n'exister que le temps de la reprise.
- **Sauvegardes hors site** : le cloud (Object Storage, Storage Box) peut héberger les sauvegardes de la maison.

## Clusters public et privé

Deux k3s mono-nœud indépendants, chacun dans sa VM sur pve-01, sur des VLAN différents grâce aux bridges par VLAN
de Proxmox (`br-dmz`, `br-infra`). Plus tard, le cluster public pourra passer sur une machine physique dédiée sans rien changer au-dessus de
la couche 1.

| | `k3s-pub-01` | `k3s-priv-01` |
|---|---|---|
| VLAN | 32 (dmz) | 244 (infra), joignable depuis le lan par le routeur (443) |
| Exposition | 80/443 depuis Internet (redirection sur le routeur) | Aucune, accessible depuis le lan |
| Contenu | Applis publiées, crowdsec, SSO si des applis publiques en ont besoin | Applis internes, monitoring, SSO interne |
| DNS | external-dns → **DNS public** (+ DDNS si l'IP n'est pas fixe) | external-dns → DNS interne |
| Certificats | cert-manager (DNS-01 ou HTTP-01) | cert-manager DNS-01 (wildcard) |
| Protection | crowdsec (bouncer Traefik), limitation de débit, en-têtes de sécurité, forward-auth | Pod Security, NetworkPolicies |
| Données | Rien de sensible | Tout le reste |
| Clé age | La sienne : ne peut **pas** déchiffrer les secrets du privé | La sienne |
| Taille VM | Petite (4–6 Go) | Plus grosse (12–16 Go) |

### Flux réseau

| Flux | Autorisé | Pourquoi |
|---|---|---|
| Internet → public 80/443 | ✓ | Seule ouverture vers l'extérieur |
| Internet → privé, mgmt, lan | ✗ | Rien d'autre n'est exposé |
| **public → privé / lan / mgmt** | ✗ **jamais** | Un cluster public compromis ne doit pas pouvoir rebondir |
| privé / mgmt → public | ✓ | Administration (SSH, API 6443) et monitoring |
| public → Internet | ✓ | Images, ACME, Git (Flux) |
| privé → Garage (S3, 3900) | ✓ | Sauvegardes |
| **public → Garage (S3, 3900)** | ✓ **seule exception** | Sauvegardes du public, avec identifiants limités à son bucket. Rien d'autre vers l'intérieur |
| Garage → Internet | ✓ | Copie hors site (rclone) |

Appliqué à trois niveaux : **pare-feu inter-VLAN du routeur** (la DMZ n'initie rien vers les autres VLAN),
**pare-feu Proxmox** de la VM (déclaré dans OpenTofu), **pare-feu NixOS** de la VM.

Conséquences :
- **Monitoring en pull** : VictoriaMetrics (privé) va lire les métriques du public, jamais l'inverse.
- **Données** : si une appli publique a besoin de données internes, c'est le privé qui les **pousse** vers le public.
- Le repo contient les manifestes des deux clusters. Flux du public a une clé Git en lecture seule et ne peut pas
  déchiffrer les secrets du privé.

### Côté fibre (à vérifier)

- **IPv4 publique ou CGNAT** : avec du CGNAT, la redirection de ports est impossible et il faudrait un tunnel.
- **IP fixe ou dynamique** : si dynamique, DDNS (external-dns ou service dédié).
- **IP perso exposée** aux scans et DDoS. Alternative non retenue pour l'instant : tunnel (Cloudflare Tunnel ou petit
  VPS en WireGuard qui relaie).

### Dans le repo

```
machines/
├── k3s-pub-01/            # disko VM + réseau VLAN 32 + import du module k3s
├── k3s-priv-01/           # disko VM + réseau lan + import du module k3s
└── k3s-cloud-01/             # (optionnel) disko Hetzner + réseau public
modules/nixos/features/k3s/  # feature commune : version k3s, plages réseau, isolation, token ; bootstrap Flux (à venir)
kubernetes/
├── infra/  apps/          # commun
└── clusters/
    ├── public/            # crowdsec, external-dns public, applis publiées
    └── private/           # monitoring (pull vers public), applis internes
```

Chaque cluster pointe Flux sur son dossier `clusters/<nom>`. Ce dossier reprend `infra/` et `apps/` et y applique des
patches kustomize (domaines, provider DNS, applis activées ou non). En reprise sur le cloud, `k3s-cloud-01` pointe sur
`clusters/public` ou `clusters/private`.

### Plusieurs machines physiques plus tard

Règle : **un cluster par site et par niveau de confiance**. Une nouvelle machine locale rejoint le cluster de son
niveau de confiance comme **agent** (`role = "agent"`, `serverAddr`, `tokenFile`). Pour réserver une machine à un usage
(GPU, stockage…), on utilise des **labels et taints** (`services.k3s.nodeLabel` / `nodeTaint`), pas un cluster de plus.
Avec `local-path`, une appli reste attachée au disque de son nœud. Un cluster **lab** jetable reste possible pour tester
les montées de version.

## Couche 2 : socle NixOS

- **Branche stable** (`nixos-26.11`) pour toutes les machines, avec un overlay `nixpkgs-unstable` pour les quelques
  paquets qui doivent bouger plus vite. Procédure de montée de version : [docs/NIXOS-UPGRADE.md](docs/NIXOS-UPGRADE.md).
- `flake.lock` mis à jour environ une fois par mois, dans une PR, validée par la CI (`nix build` des machines).
- Les inputs `nixpkgs-master` et `nixpkgs-victoriametrics` disparaissent au fur et à mesure que les applis concernées
  passent dans k3s.
- **clan** reste l'outil d'installation et de gestion des secrets. **comin** (pull GitOps pour NixOS) est une option
  pour les hôtes qu'on veut voir se mettre à jour seuls (serveurs distants).

### Machines NixOS et leur rôle

| Machine | Rôle |
|---|---|
| VM `k3s-pub-01`, VM `k3s-priv-01` (sur pve-01), `k3s-cloud-01` (optionnel) | Nœud k3s unique de chaque cluster : OS, réseau, pare-feu, version de k3s, bootstrap de Flux |
| `s3-01` (HP MicroServer N40L, bare metal) | Garage (sauvegardes + buckets de test plafonnés) + `rclone sync` hors site. Aucune charge applicative (voir Données et sauvegardes). Candidat pour blocky et une sonde gatus de pve-01 |
| LXC/VM DNS | blocky, hors du cluster pour que la résolution survive à une panne de k3s (ou sur s3-01, à décider) |
| VM `gpu-01` | GPU nvidia dédié (passthrough), ollama (open-webui peut aller dans k3s) |
| Serveurs distants | NixOS + clan (+ comin), applis en podman rootless (`mkRootlessPodmanService`, AGENTS.md) |
| Postes | NixOS + home-manager, inchangé |

### comin et clan vars : comment l'hôte obtient ses secrets

Le repo utilise le **backend sops** de clan :
- Les secrets sont dans `vars/per-machine/<m>/<generator>/<file>/secret`, chiffrés pour la clé age publique de la
  machine (`sops/machines/<m>/key.json`).
- La clé age **privée** est déposée par `clan machines install` (`/var/lib/sops-nix/key.txt`). Elle ne repasse plus
  jamais par le réseau.
- À l'activation, sops-nix déchiffre localement.

Comin n'a donc **rien de particulier à récupérer** : il clone le repo, les secrets chiffrés sont dedans, et la machine
les déchiffre seule. Trois conditions :
1. **Les generators ne s'exécutent pas sur l'hôte.** Ils tournent sur le poste admin (`just nixos-install` /
   `just nixos-update` génèrent les vars manquantes avant de déployer), et le résultat
   chiffré est commité *avant* le push. Garde-fou : `clan vars check <m>` en CI ou en pre-commit.
2. **Vars partagés** (`vars/shared/...`) : chaque machine consommatrice doit figurer dans
   `vars/shared/<gen>/<file>/machines/`. `clan vars generate <m>` s'en charge.
3. **Rester sur le backend sops.** Le backend `password-store` exige un `clan vars upload` en push.

Repo privé : comin (et Flux) ont besoin d'une deploy key en lecture seule, déclarée comme clan var.

Proxmox n'étant pas NixOS, il n'a pas de clan vars. Ses secrets sont en **sops + age**, un fichier par nœud
(`infra/proxmox/nodes/<nœud>/secrets.sops.yaml`), avec la même clé admin que clan (règle dans `.sops.yaml`).

## Couche 3 : k3s + Flux + Helm

### k3s installé par NixOS

Le module `services.k3s` de nixos-26.11 fournit tout ce qu'il faut (vérifié dans les sources) :
`package` (`k3s_1_34` à `k3s_1_37`, défaut `k3s_1_36`), `tokenFile`, `disable`, `extraFlags`, `nodeIP`,
`manifests` (YAML appliqués automatiquement), `autoDeployCharts` (charts Helm déclarés en Nix), `images`
(images préchargées), `gracefulNodeShutdown`.

Mis en œuvre par la feature [k3s](docs/features/k3s.md) (`modules/nixos/features/k3s/`) :

```nix
# machines/k3s-priv-01/configuration.nix
homelab.features.k3s = {
  enable = true;                          # services.k3s, k3s_1_36 épinglé, token en clan vars
  clusterCidr = "10.42.0.0/16";           # plages propres à chaque cluster
  serviceCidr = "10.43.0.0/16";
  apiAllowedSources = adminSources;       # 6443 : poste d'admin seulement
  ingressAllowedSources = [ "192.168.254.0/24" "192.168.244.0/24" ];
  flux = {                                # bootstrap : seul Flux est installé par Nix
    enable = true;                        # manifestes de `flux install --export` (fluxcd de nixpkgs)
    url = "https://github.com/badele/nix-homelab";
    path = "./kubernetes/clusters/private";
  };
};
```

Mono-nœud, donc on simplifie :
- base de données de k3s : **SQLite** (pas etcd) ;
- stockage : **`local-path`** (fourni par k3s) sur le disque de la VM, sous-volume btrfs `@k3s-storage`, pas de Longhorn ;
- load balancer et ingress : **klipper + Traefik** fournis par k3s.

Règles :
1. **Aucun secret dans `manifests` ou `values`** : ils finissent dans le `/nix/store`, lisible par tous. La clé age
   de Flux est créée dans le cluster par un service systemd lancé après k3s
   (`kubectl create secret generic sops-age --from-file=…` depuis le fichier clan vars).
2. **Nix ne démarre que Flux.** cert-manager, les applis, etc. sont gérés par Flux. Sinon Nix et Flux se disputent les
   mêmes ressources et on retrouve le couplage avec `flake.lock`.
3. **Mise à jour de k3s** : changer `package` dans le repo, une version mineure à la fois (1.36 → 1.37), puis déployer.
4. **Pare-feu NixOS** : ouvrir 6443 (API, depuis mgmt seulement) et 80/443 (ingress).

### Utiliser un cluster

kubectl et k9s depuis le poste d'admin, en lecture et dépannage ; les
changements passent par Git (Flux). Kubeconfig par cluster dans
`~/.kube/<nœud>.yml` (`just k3s-kubeconfig <nœud>`). Procédure :
[docs/K3S-ACCESS.md](docs/K3S-ACCESS.md).

### Ce que Flux gère

Arborescence proposée :

```
kubernetes/
├── flux/            # GitRepository, Kustomizations (ordre : infra puis apps)
├── infra/           # base commune
│   ├── cert-manager/        # certificat wildcard *.ma-cabane.net (DNS-01)
│   ├── external-dns/        # enregistrements DNS depuis les Ingress
│   ├── cloudnative-pg/      # opérateur Postgres
│   ├── volsync/             # sauvegarde des PVC (restic → S3)
│   └── monitoring/          # VictoriaMetrics, Grafana, gatus
└── apps/
    ├── it-tools/            # HelmRelease (bjw-s app-template) ou chart officiel
    └── …
```

La **base commune** est fournie par l'écosystème : ingress (Traefik), certificats (cert-manager), DNS
(external-dns), isolation réseau (NetworkPolicies, supportées par k3s). Une appli déclare son domaine dans son
`Ingress`, le reste suit.

Charts : on prend les charts **officiels** quand ils existent (cert-manager, CloudNativePG, VictoriaMetrics, Grafana,
authentik…). Pour les applis sans chart officiel ou avec un chart abandonné, on utilise le chart générique
**bjw-s `app-template`**.

### Chaîne de mise à jour d'une appli

| Étape | Ce qui se passe |
|---|---|
| 1. Renovate | Détecte une nouvelle version (chart ou image) et ouvre **une PR par appli**. `flake.lock` n'est pas touché. |
| 2. CI sur la PR | `helm template` / `kustomize build` + `kubeconform` (validation des manifestes), `flux diff` si possible. |
| 3. Merge | Automatique pour les patchs, revue manuelle pour les mineures et majeures (lire les notes de version du chart). |
| 4. Flux | Réconcilie le cluster avec `main`. Seule l'appli concernée est redéployée. |
| 5. Contrôle | Readiness probes, sonde gatus. En cas de problème : `git revert`, Flux revient à la version précédente. |

Limite assumée : contrairement à Nix, beaucoup d'erreurs n'apparaissent qu'à l'exécution. La CI (`kubeconform`) et les
probes compensent une partie.

### Ce qui reste hors du cluster

- **DNS (blocky)** : si k3s tombe, la résolution de noms doit continuer.
- **ollama** : dans une VM avec le GPU dédié (passthrough). Le plugin GPU nvidia de k8s pourra venir plus tard.
- **Serveurs distants** : NixOS + podman rootless + comin, avec images épinglées `tag@digest` et Renovate
  (regex sur `appImage`).

### Découpage en instances : quand séparer

Compromis entre la RAM de pve-01 et l'isolation : **une instance par domaine (exposition, criticité,
matériel), plusieurs services par instance.** Ni une machine unique (une mise à jour, une panne et une faille
communes à tous les services, retour en arrière global), ni une VM par service (~0,5 Go et une machine clan de plus
à chaque fois). La densité vient de **k3s** : les applis d'un cluster partagent un noyau, mais se mettent à jour et
reviennent en arrière une par une (Flux/Helm), avec leurs propres limites de RAM et de CPU.

On ne sépare que pour une vraie raison :

| Raison de séparer | Exemple |
|---|---|
| Exposition différente (VLAN, Internet) | `k3s-pub-01` (dmz) / `k3s-priv-01` |
| Doit survivre à la panne des autres | DNS, surveillance minimale (hors k3s) |
| Matériel particulier | ollama (GPU) |
| Besoins en ressources très différents ou imprévisibles | ollama (RAM, GPU) |
| Cycle de vie différent | appli mise à jour chaque semaine, à côté du socle qui bouge tous les mois |

Sans aucune de ces raisons, l'appli va dans le cluster k3s de son exposition. Pas de nouvelle VM NixOS qui
regrouperait des applis `modules/nixos/features/*` hors k3s : ce serait le couplage de la machine unique.

Instances prévues sur pve-01 (32 Go) :

| Instance | Type | Contenu | RAM (indicatif) |
|---|---|---|---|
| Hôte Proxmox + ARC ZFS | — | — | ~6 Go |
| `k3s-priv-01` | VM NixOS (VLAN 244, INFRA) | toutes les applis internes | 8 à 10 Go |
| `k3s-pub-01` | VM NixOS (VLAN 32) | applis publiées | 3 à 4 Go |
| `gpu-01` | VM NixOS + GPU (passthrough) | ollama seul | 6 à 8 Go (la RTX 4050 a 6 Go de VRAM) |
| `dns-01` | LXC NixOS (ou petite VM) | blocky (DNS), éventuellement une sonde gatus | 0,5 à 1 Go |

Total : 24 à 29 Go. Serré mais tenable : KSM (actif par défaut sur Proxmox) fusionne les pages identiques des VM
NixOS, et le ballooning permet d'ajuster. LXC pour `dns-01` (service de confiance, non exposé, économise un noyau) ;
VM pour ce qui est exposé ou utilise le GPU (sécurité de l'hôte).

## Données et sauvegardes

Procédures détaillées (organisation des dépôts, restauration, déplacement d'une appli entre nœuds ou clusters,
Postgres, reconstruction) : [docs/K3S-BACKUP.md](docs/K3S-BACKUP.md).

Principe : **pas de sauvegarde au niveau de l'hyperviseur** (vzdump / Proxmox Backup Server). Elles enfermeraient
les données dans Proxmox. Les sauvegardes se font **au niveau des applis, vers S3**, pour pouvoir restaurer sur
n'importe quel k3s : Proxmox, Hetzner ou autre. Les VM k3s sont **jetables** : OpenTofu puis clan les recréent, Git
recrée les applis, S3 recrée les données.

### Stockage vivant : local à chaque cluster

- **`local-path`** (fourni par k3s) : chaque PVC est un dossier sur le disque de la VM. Simple, portable, aucun
  composant à ajouter.
- **Pas de stockage partagé entre les clusters** : un iSCSI depuis l'hôte Proxmox obligerait le cluster public (DMZ) à
  se connecter vers l'intérieur, et lierait à nouveau les données à Proxmox. Les volumes Hetzner ne sont accessibles
  que depuis Hetzner. Entre la maison et le cloud, la latence l'interdit de toute façon.
- La **portabilité** vient des sauvegardes, pas d'un stockage commun.

Limite de `local-path` : pas de **snapshots**. VolSync copie le volume pendant que l'appli tourne (`copyMethod:
Direct`), donc la cohérence n'est pas garantie pour SQLite ou les bases embarquées. En attendant :
- Postgres passe par CloudNativePG (sauvegarde cohérente par construction) ;
- pour les applis avec SQLite, planifier la sauvegarde à une heure creuse, ou arrêter l'appli le temps de la copie.

Évolution prévue avant de migrer des applis avec état importantes : **OpenEBS ZFS LocalPV** (ZFS dans la VM, sur un
2e disque). On obtient des snapshots CSI, donc des sauvegardes cohérentes, et ça reste portable (fonctionne aussi
sur Hetzner).

### Sauvegardes : restic, puis rclone

```
k3s-priv-01 ──VolSync (restic)──► Garage (S3 local) ──rclone sync──► S3 hors site
k3s-pub-01  ──VolSync (restic)──►       │                                  │
Postgres    ──CloudNativePG─────►       │                                  │
                   restauration rapide ◄┘          reprise après sinistre ◄┘
```

| Rôle | Outil | Pourquoi |
|---|---|---|
| Sauvegarder les volumes | **VolSync, mover restic** | Snapshots (historique), déduplication, chiffrement, rétention (`keep-daily`, `keep-weekly`…), vérification d'intégrité |
| Sauvegarder Postgres | **CloudNativePG** (Barman Cloud) | Sauvegarde continue (WAL), restauration à un instant précis |
| S3 local | **Garage** (`services.garage` NixOS) sur **s3-01**, machine séparée de pve-01 | Restaurations rapides au quotidien |
| Copie hors site | **rclone sync** (timer systemd sur la machine Garage) vers un S3 distant (Hetzner Object Storage, Backblaze B2…) | Survit à la perte de la maison, source d'une reprise sur le cloud |

Pourquoi **restic et pas rclone** pour la sauvegarde : rclone **copie l'état actuel**. Si une appli corrompt ses
données, ou si un rançongiciel les chiffre, la synchronisation suivante écrase la copie saine. restic garde
l'historique. rclone sert à ce qu'il fait bien : répliquer les dépôts restic (fichiers immuables) hors site. Si un
backend n'est pas géré nativement par restic, on peut utiliser restic avec rclone comme transport
(`restic -r rclone:<remote>:<chemin>`).

Pas de Velero : avec GitOps, les manifestes sont déjà dans Git. Seules les données sont à sauvegarder.

### Restauration automatique sur un cluster neuf

VolSync fournit des **volume populators** : un PVC déclaré avec
`dataSourceRef: { kind: ReplicationDestination, … }` se remplit depuis la dernière sauvegarde restic **avant** que
l'appli démarre. Sur un cluster reconstruit, Flux recrée les PVC, qui se restaurent seuls.

À valider au pilote : le populator s'appuie en principe sur des snapshots, que `local-path` ne fournit pas. Avec
`local-path`, on restaure directement dans le PVC (`copyMethod: Direct`, `destinationPVC`), Flux appliquant les
données avant l'appli (`dependsOn`). Le populator devient la méthode cible avec ZFS LocalPV.

Une condition pour que la restauration fonctionne : **aucun secret dont dépendent des données n'est généré dans le
cluster** (mot de passe de base, clé de chiffrement d'appli). Ils sont tous dans Git (sops). Détails dans
[docs/K3S-BACKUP.md](docs/K3S-BACKUP.md).

### Sécurité des sauvegardes

- **Un bucket, des identifiants et un mot de passe restic par cluster**, dans les secrets sops du cluster. Le public ne
  peut ni lire ni écrire les sauvegardes du privé.
- Les clusters n'ont **pas** les identifiants du S3 hors site. Seule la machine Garage les a (clan vars). Un cluster
  compromis ne peut pas toucher à la copie hors site.
- Si possible : **verrouillage de rétention** (object lock) sur le S3 hors site.
- Le cluster public (DMZ) a besoin d'une **exception réseau précise** pour joindre Garage : DMZ → Garage, port S3
  uniquement. Sinon, le public sauvegarde directement vers le S3 hors site, avec son propre bucket.

### Tester

Une sauvegarde jamais restaurée ne compte pas : un test de reconstruction complète (VM QEMU ou Proxmox de test) est
à faire une à deux fois par an, y compris une restauration depuis le S3 **hors site**.

### Machine de stockage S3 : s3-01

| | |
|---|---|
| Matériel | HP ProLiant MicroServer **N40L (Gen7)** : AMD Turion II Neo (2 cœurs, 1,5 GHz), 8 Go DDR3, BIOS legacy uniquement, 4 baies 3,5" |
| OS | NixOS installé directement (`clan machines install`), sans Proxmox. Root sur ZFS (`templates/disko/zfs-root-mirrored-esp`), GRUB sur chaque disque |
| Réseau | Trunk + bridges lan/mgmt/infra, IP `192.168.<vlan>.32` (`machines/s3-01/networking.nix`) |
| Services | Garage 2.x (mono-nœud, `replication_factor = 1`, [docs/features/garage.md](docs/features/garage.md)) derrière Caddy ; à venir : timer `rclone sync` hors site, snapshots ZFS |
| Disques | 2 × 2 To en **miroir** ZFS (ST2000DM001 et ST2000DM008, ce dernier en SMR : reconstruction lente), ARC limité à 3 Gio |

Le CPU est lent : la compression Garage est désactivée (les dépôts restic sont déjà compressés) et les déploiements
se construisent de préférence sur une autre machine (`--build-host`).

Disposition ZFS selon les disques (Garage mono-nœud ne fait pas de redondance : c'est ZFS qui protège d'une panne de
disque) :

| Disques | Disposition | Capacité utile | Tolère |
|---|---|---|---|
| 2 identiques | **miroir** | 1 disque | 1 panne |
| 4 identiques | **RAIDZ2** (recommandé pour des sauvegardes) | 2 disques | **n'importe quelles** 2 pannes |
| 4 identiques | 2 miroirs (« RAID10 ») | 2 disques | 1 panne par miroir. Plus rapide, s'agrandit par paire |
| 4 de tailles différentes | miroirs par paires de même taille | somme des plus petits de chaque paire | 1 panne par miroir |

RAIDZ1 est écarté : avec des disques de grande capacité, une deuxième panne pendant la reconstruction fait tout
perdre. Avant de faire confiance à des disques anciens : `smartctl -a` et un test long (`smartctl -t long`).

Rappel : le RAID protège d'une panne de disque, pas d'une erreur ou d'un sinistre. La vraie deuxième copie est le S3
hors site.

Règle : **la machine de sauvegarde ne fait tourner aucune charge applicative.** Pas de k3s dessus : Garage dans k3s
créerait une dépendance circulaire (plus de sauvegardes quand le cluster est cassé), et un nœud k3s y exposerait toutes
les sauvegardes à une appli compromise. Seuls des services NixOS natifs, légers et sans données critiques (DNS,
sonde de surveillance de pve-01) peuvent l'accompagner.

**Buckets de test** : `s3-01` sert aussi de S3 pour tester des projets, sans mettre les sauvegardes en danger :

| Garde-fou | Comment |
|---|---|
| Quota par bucket de test | taille maximale (ex. 50 Go), total des quotas de test plafonné (ex. 400 Go) pour garder la place des sauvegardes |
| Une clé par projet | une clé de test n'a de droits que sur ses buckets, jamais sur `backup-*` |
| Préfixes | `backup-*` pour les sauvegardes ; `test-<projet>` pour le reste (vidable sans crainte) |
| Pas de copie hors site | `rclone sync` ne copie que `backup-*` |
| Alerte de remplissage | au-delà de 80 % d'occupation, une fois les métriques Garage dans VictoriaMetrics |

Si les tests deviennent lourds ou fréquents : un S3 jetable dans `k3s-priv-01` plutôt que sur `s3-01`.

**À décider** : le fournisseur S3 hors site. Passer à 4 disques (RAIDZ2) si la capacité devient insuffisante.

## Reconstruction

Même ordre que la construction (voir « Phases de construction »). Pour reconstruire de zéro, seules trois choses doivent
exister en dehors de pve-01 :

| Quoi | Où | Contenu |
|---|---|---|
| **Git** | GitHub ou forge hors de pve-01 | Proxmox, OpenTofu, NixOS, k3s, Flux, toutes les applis |
| **Clé age admin** | Poste admin + copie hors ligne (papier, YubiKey, coffre) | Déchiffre clan vars, sops Proxmox, sops OpenTofu, sops Flux |
| **Sauvegardes** | Stockage hors de pve-01 | Volumes des applis, bases Postgres (et état OpenTofu si backend S3) |

| Étape | Action | Outil | Durée indicative |
|---|---|---|---|
| 1 | Installer Proxmox (maison seulement) | ISO auto-install (`just pve-iso`, `just pve-usb-write`) | ~15 min |
| 2 | Créer la machine vide | OpenTofu (`bpg/proxmox` ou `hcloud`) | ~2 min |
| 3 | Installer NixOS + k3s | `clan machines install` | ~10 min |
| 4 | Flux redéploie tout depuis Git | `autoDeployCharts` + `manifests` | ~10 min |
| 5 | Restaurer les données | VolSync (populator ou restauration directe), CloudNativePG `recovery` ([docs/K3S-BACKUP.md](docs/K3S-BACKUP.md)) | selon le volume |

Cible : une recette `just rebuild <cluster>` qui enchaîne les étapes 2 à 4 (`tofu apply` dans le bon dossier, puis
`clan machines install`).

## Sécurité

- **Secrets** : SOPS + age partout (clan vars, Proxmox, Flux), une seule clé admin à protéger.
- **OpenBao** (fork libre de Vault) : pas au départ. Il est scellé à chaque redémarrage (déverrouillage manuel ou KMS),
  ses propres secrets de démarrage doivent être stockés ailleurs, et c'est un service critique avec état de plus.
  À introduire (via External Secrets Operator) seulement pour des **secrets dynamiques** : identifiants de base de
  données temporaires, PKI interne (remplacerait step-ca), autorité de certificats SSH.
- **Séparation public / privé** : deux clusters, deux VLAN, deux clés age, aucun flux du public vers l'intérieur
  (voir Clusters public et privé).
- **Cluster** : Pod Security Standards (`restricted` par défaut), NetworkPolicies, `securityContext` non-root dans
  les valeurs Helm. L'API k3s et SSH ne sont accessibles que depuis le VLAN mgmt.
- **Cluster public** : crowdsec, limitation de débit, mises à jour Renovate prioritaires.
- **SSO** : authentik (ou équivalent) en forward-auth sur l'ingress pour les applis sans authentification propre.

## Fichiers concernés

- Nouveaux : `kubernetes/**` (Flux, infra, apps, clusters public/private), `modules/nixos/features/k3s/`,
  `machines/k3s-pub-01/`, `machines/k3s-priv-01/` (et `machines/k3s-cloud-01/` optionnel), `rclone sync` sur `machines/s3-01/`, `infra/tofu/**` (modules, proxmox, hetzner), `renovate.json`, workflow CI (build des machines,
  `clan vars check`, `kubeconform`, `tofu validate`), `infra/proxmox/**` (déjà commencé).
- Modifiés : `flake.nix` (retrait des inputs nixpkgs d'applis au fil de la migration), `machines/flake-module.nix`
  (nouvelles machines), `.sops.yaml` (règle pour `kubernetes/**/*.sops.yaml`).
- À retirer au fil de la migration : `terraform/`, les modules `modules/nixos/features/*` migrés dans k3s.

## Vérification

- **Pilote k3s** : depuis une VM vierge, `clan machines install` suffit à obtenir un cluster où Flux est `Ready` et
  it-tools répond en HTTPS sur son domaine (certificat cert-manager valide).
- **GitOps** : une PR Renovate sur it-tools mergée est déployée sans intervention, et aucune autre appli n'est
  redéployée (`flux get helmreleases -A`).
- **CI** : une PR avec un manifeste invalide échoue avant le merge.
- **Reconstruction** : destruction de la VM, puis étapes 2 à 5. Les applis reviennent avec leurs données.
- **OpenTofu** : `tofu plan` sans changement après un `apply` (pas de dérive), et une machine détruite puis recréée
  reçoit la même IP / MAC.
- **Cluster public** : depuis l'extérieur, seuls 80/443 répondent (`nmap`). Depuis la VM `k3s-pub-01`, aucune
  connexion vers le lan, mgmt ou `k3s-priv-01` n'aboutit. Depuis le lan, l'API 6443 du public est joignable.
- **Cloud** : depuis un projet Hetzner vide, `just rebuild cloud` remonte un cluster où seuls 80/443 sont
  accessibles publiquement.
- **Proxmox** : voir [docs/PROXMOX.md](docs/PROXMOX.md).
