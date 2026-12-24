# Sauvegardes et restaurations k3s

Procédures de sauvegarde, restauration et déplacement des applis dans les clusters k3s (`k3s-private`,
`k3s-public`, et `k3s-cloud` en reprise). Architecture générale : [INFRA.md](../INFRA.md), section « Données et
sauvegardes ».

> Statut : **cible, pas encore en place.** Les extraits YAML sont des esquisses à valider pendant le pilote
> (`k3s-private`). Les points à vérifier sont marqués **(à valider)**.

## Principes

- **Pas de sauvegarde de l'hyperviseur** (vzdump / PBS). Les VM k3s sont jetables. On sauvegarde **les données des
  applis, vers S3**, dans un format restaurable sur n'importe quel k3s (Proxmox, Hetzner…).
- **Git** contient tous les objets Kubernetes (Flux les recrée). Les sauvegardes ne contiennent **que les données**.
- **Un dépôt restic par volume (PVC)**, pas une sauvegarde du dossier `local-path` en bloc.
- **Un bucket, des identifiants S3 et un mot de passe restic par cluster.**
- **Jamais deux clusters qui écrivent la même appli dans le même dépôt.**

| Donnée | Outil | Destination |
|---|---|---|
| Volumes (PVC) | VolSync, mover **restic** | Garage (S3 local) |
| Postgres | **CloudNativePG** (Barman Cloud) | Garage (S3 local) |
| Copie hors site | **rclone sync** (timer systemd sur la machine Garage) | S3 distant |

Garage tourne sur une machine dédiée, séparée de pve-01 : **s3-01**, un HP MicroServer N40L (NixOS, ZFS miroir, VLAN infra 244),
sans aucune charge applicative. Détails matériels et disposition des disques : [INFRA.md](../INFRA.md), section
« Machine de stockage S3 ».

## Règle : aucun secret de données généré dans le cluster

Certains charts génèrent un mot de passe ou une clé aléatoire à l'installation : mot de passe de base, clé de
chiffrement de l'appli, `SECRET_KEY`… Sur un cluster reconstruit, ces secrets sont **régénérés** avec de nouvelles
valeurs, et les données restaurées deviennent illisibles (base inaccessible, données chiffrées perdues).

> **Tout secret dont dépendent des données est défini dans Git (sops), jamais généré dans le cluster.**

En pratique :
- dans les valeurs Helm, utiliser `existingSecret` (ou équivalent) qui pointe vers un Secret sops ;
- vérifier, pour chaque nouveau chart, s'il génère quelque chose (`randAlphaNum`, `lookup`, Job d'init) ;
- les certificats cert-manager et les tokens de service peuvent être régénérés sans risque.

C'est ce que ferait Velero (qui sauvegarde aussi les Secrets). On n'utilise pas Velero, car il entre en conflit avec
Flux. Cette règle le remplace.

## Organisation des dépôts

```
s3://backup-private/                 # bucket du cluster k3s-private
├── <namespace>/<pvc>/               # un dépôt restic par PVC
│   ex. grist/data/, linkding/data/
└── pg/<cluster-pg>/                 # sauvegardes CloudNativePG
s3://backup-public/                  # bucket du cluster k3s-public
└── <namespace>/<pvc>/
```

Chaque PVC sauvegardé a un Secret (chiffré par sops dans Git) :

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: grist-data-restic
  namespace: grist
stringData:
  RESTIC_REPOSITORY: s3:https://garage.ma-cabane.net/backup-private/grist/data
  RESTIC_PASSWORD: <mot de passe restic du cluster>
  AWS_ACCESS_KEY_ID: <clé du bucket backup-private>
  AWS_SECRET_ACCESS_KEY: <secret>
```

Pour ne pas répéter ces blocs dans chaque appli, on crée un **composant kustomize** `kubernetes/components/volsync/`.
L'appli ne fournit que le nom du PVC, sa taille et le planning. **(à valider)** : substitution par variables Flux
(`postBuild.substitute`) ou patches.

## Sauvegarder un volume

```yaml
apiVersion: volsync.backube/v1alpha1
kind: ReplicationSource
metadata:
  name: grist-data
  namespace: grist
spec:
  sourcePVC: grist-data
  trigger:
    schedule: "0 3 * * *"        # tous les jours à 3 h, heure creuse
  restic:
    repository: grist-data-restic
    copyMethod: Direct           # local-path : pas de snapshots, copie à chaud
    pruneIntervalDays: 7
    retain:
      daily: 7
      weekly: 4
      monthly: 6
```

Avec `local-path`, `copyMethod: Direct` copie le volume pendant que l'appli tourne : **cohérence non garantie** pour
SQLite et les bases embarquées. Tant qu'on est sur `local-path` :
- Postgres passe par CloudNativePG (cohérent par construction) ;
- pour les applis avec SQLite, sauvegarder en heure creuse, ou arrêter l'appli pendant la copie ;
- avant les applis avec état importantes : passer à **OpenEBS ZFS LocalPV**, qui fournit des snapshots, puis
  `copyMethod: Snapshot`.

### Déclencher une sauvegarde tout de suite

Utile avant un déplacement ou une opération risquée. Changer la valeur de `trigger.manual` déclenche une sauvegarde
immédiate, et `status.lastManualSync` prend cette valeur quand elle est terminée.

```yaml
spec:
  trigger:
    manual: avant-deplacement-2026-12-23
```

```bash
kubectl -n grist get replicationsource grist-data -o jsonpath='{.status.lastManualSync}'
```

Note : `trigger.manual` remplace le planning. Il faut le remettre à `schedule` ensuite (commit Git).

### Vérifier les sauvegardes

```bash
kubectl get replicationsource -A                          # dernière synchro, prochaine synchro, erreurs
restic -r s3:https://garage…/backup-private/grist/data snapshots
restic -r … check
```

À surveiller dans le monitoring : âge de la dernière sauvegarde réussie par `ReplicationSource`, avec une alerte
au-delà de 48 h.

## Restaurer un volume

Deux méthodes, selon le stockage.

### A. Volume populator (restauration au moment où le PVC est créé)

Le PVC de l'appli pointe vers une `ReplicationDestination`. À sa création, il est rempli depuis la dernière
sauvegarde **avant** que l'appli démarre.

```yaml
apiVersion: volsync.backube/v1alpha1
kind: ReplicationDestination
metadata:
  name: grist-data-dst
  namespace: grist
spec:
  trigger:
    manual: restore-once
  restic:
    repository: grist-data-restic
    copyMethod: Snapshot
    capacity: 5Gi
    accessModes: [ReadWriteOnce]
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: grist-data
  namespace: grist
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 5Gi
  dataSourceRef:
    apiGroup: volsync.backube
    kind: ReplicationDestination
    name: grist-data-dst
```

**(à valider)** : le populator s'appuie sur le dernier état restauré (`latestImage`), en principe un
**VolumeSnapshot**. Avec `local-path`, qui n'a pas de snapshots, il ne fonctionne probablement pas. C'est la méthode
cible une fois sur **ZFS LocalPV**.

### B. Restauration directe dans le PVC (`local-path`)

1. L'appli est arrêtée (`replicas: 0`) ou pas encore déployée.
2. Le PVC existe, vide.
3. Une `ReplicationDestination` restaure **dans ce PVC** :

```yaml
spec:
  trigger:
    manual: restore-2026-12-23
  restic:
    repository: grist-data-restic
    copyMethod: Direct
    destinationPVC: grist-data
    # restoreAsOf: "2026-12-20T03:00:00Z"   # pour revenir à un instant précis
```

4. Attendre `status.lastManualSync == restore-2026-12-23`, puis redémarrer l'appli.

Pour qu'une reconstruction complète reste automatique avec cette méthode, Flux applique pour chaque appli une
Kustomization « données » (PVC + `ReplicationDestination`) **avant** la Kustomization « appli » (`dependsOn` +
health checks). **(à valider)** au pilote.

## Déplacer une appli

### Vers un autre nœud du même cluster

Cas futur, quand le cluster aura des agents. Avec `local-path`, le volume est attaché au disque du nœud : Kubernetes
ne déplace jamais l'appli seul.

1. Arrêter l'appli (`replicas: 0`, commit), puis **sauvegarde finale** (`trigger.manual`).
2. Dans Git :
   - changer le `nodeSelector` de l'appli vers le nouveau nœud ;
   - recréer le PVC (nouveau nom, ou suppression de l'ancien) et la restauration (méthode A ou B).
3. Flux applique. Avec `local-path`, le volume est créé sur le nœud où le pod est placé (`WaitForFirstConsumer`),
   puis restauré.
4. Redémarrer l'appli, vérifier, puis supprimer l'ancien volume sur l'ancien nœud.

### Vers un autre cluster (privé → public, maison → cloud)

1. **Source** : arrêter l'appli, puis sauvegarde finale (`trigger.manual`), et vérifier `lastManualSync`.
2. **Copier le dépôt** vers le bucket du cluster cible (chaque cluster garde ses propres identifiants) :
   ```bash
   rclone sync garage:backup-private/grist/data garage:backup-public/grist/data
   # ou, pour changer aussi de mot de passe restic :
   restic -r <cible> init --from-repo <source> --copy-chunker-params
   restic -r <cible> copy --from-repo <source>
   ```
3. **Git** :
   - déplacer l'appli de `kubernetes/clusters/private` vers `kubernetes/clusters/public` ;
   - remplacer le Secret restic par celui du cluster cible (sops, clé du cluster cible) ;
   - vérifier les règles réseau (un cluster public ne joint rien à l'intérieur) et les secrets de l'appli (règle
     ci-dessus).
4. **Flux** : l'appli disparaît de la source, apparaît dans la cible, et ses données sont restaurées.
5. Une fois vérifié, supprimer l'ancien dépôt dans le bucket source (ou le garder un temps en archive).

Interruption : quelques minutes, le temps de la sauvegarde finale et de la restauration. C'est acceptable, la haute
disponibilité n'est pas un objectif.

## Postgres (CloudNativePG)

Sauvegarde continue (WAL + sauvegardes de base) vers S3, via le plugin **Barman Cloud**. **(à valider)** : la forme
exacte des ressources (`ObjectStore` du plugin) selon la version de CloudNativePG.

Règles :
- **un `serverName` (chemin) par cluster Postgres et par vie** : un cluster restauré écrit sous un **nouveau** nom,
  pour ne jamais écraser l'historique de l'ancien ;
- les identifiants des rôles applicatifs sont dans Git (sops), pas générés (règle ci-dessus).

### Restaurer ou déplacer

Le nouveau cluster Postgres démarre depuis les sauvegardes de l'ancien :

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: grist-db
spec:
  bootstrap:
    recovery:
      source: grist-db-v1
      # recoveryTarget:
      #   targetTime: "2026-12-20 03:00:00+01"   # restauration à un instant précis
  externalClusters:
    - name: grist-db-v1
      # → bucket et serverName de l'ancien cluster (lecture seule)
  # sauvegardes du nouveau cluster → serverName "grist-db-v2"
```

Pour un changement de cluster k3s : copier le chemin `pg/grist-db-v1` vers le bucket cible (rclone), puis même
procédure.

## Copie hors site

Sur la machine Garage (NixOS), un timer systemd lance `rclone sync` de chaque bucket vers le S3 distant.

- Les dépôts restic sont des fichiers immuables : la réplication est sûre.
- Seule la machine Garage a les identifiants du S3 distant (clan vars). Les clusters ne les ont pas.
- Si possible, **verrouillage de rétention** (object lock) côté S3 distant.
- `rclone sync` réplique aussi les suppressions (prune restic). Le verrouillage de rétention et/ou un
  `--backup-dir` côté distant protègent contre une suppression malveillante.

## Reconstruction complète

1. Recréer la machine (OpenTofu), installer NixOS + k3s (`clan machines install`).
2. Flux redéploie tout depuis Git, y compris les `ReplicationDestination` et les clusters Postgres en `recovery`.
3. Les volumes sont restaurés (méthode A ou B), puis les applis démarrent.
4. Si le S3 local est perdu aussi : pointer les Secrets restic et CloudNativePG vers le **S3 hors site** (ou le
   recopier d'abord vers un nouveau Garage avec rclone).

Pendant une restauration, les `ReplicationSource` de la nouvelle instance ne doivent **pas** tourner avant la fin de
la restauration. Sinon, une sauvegarde d'un volume vide entre dans l'historique, et la rétention peut finir par faire
disparaître les bonnes. Les planifier après la restauration (ou les déclarer dans la Kustomization « appli »).

## Tests

| Fréquence | Test |
|---|---|
| Au pilote | Sauvegarde, puis suppression du PVC, puis restauration d'une petite appli avec état. Déplacement privé → public d'une appli de test |
| À chaque nouvelle appli avec état | Restauration dans un namespace de test, et vérification que l'appli relit ses données (règle des secrets) |
| 1 à 2 fois par an | Reconstruction complète d'un cluster dans une VM jetable, **depuis le S3 hors site** |
