# k3s backups and restores

Procedures to back up, restore and move the applications of the k3s clusters
(`k3s-private`, `k3s-public`, and `k3s-cloud` for disaster recovery). Overall
architecture: [INFRA.md](../INFRA.md), section « Data and backups ».

> Status: **deployed** on `k3s-private`: ZFS LocalPV (StorageClass `zfs`,
> snapshots) and VolSync are installed by Flux (`kubernetes/infra`). Backup
> (`copyMethod: Snapshot`) and restore (method A) validated on a test PVC.
> The YAML snippets are validated by the pilot (test PVC in
> `volsync-pilot`, removed since, then grist); the points still to
> check are marked **(to validate)**.

## Principles

- **No hypervisor backup** (vzdump / PBS). The k3s VMs are disposable. What is
  backed up is **the application data, to S3**, in a format that can be
  restored on any k3s (Proxmox, Hetzner…).
- **Git** holds all the Kubernetes objects (Flux recreates them). The backups
  contain **only the data**.
- **One restic repository per volume (PVC)**, not a backup of the whole
  `local-path` folder.
- **One bucket, one set of S3 credentials and one restic password per
  cluster.**
- **Never two clusters writing the same app to the same repository.**

| Data | Tool | Destination |
|---|---|---|
| Volumes (PVC) | VolSync, **restic** mover | Garage (local S3) |
| Postgres | **CloudNativePG** (Barman Cloud) | Garage (local S3) |
| Off-site copy | **rclone sync** (systemd timer on the Garage machine) | Remote S3 |

Garage runs on a dedicated machine, separate from pve-01: **s3-01**, an HP
MicroServer N40L (NixOS, ZFS mirror, infra VLAN 244), with no application
workload. Hardware details and disk layout: [INFRA.md](../INFRA.md), section
« S3 storage machine: s3-01 ».

## Rule: no data secret generated in the cluster

Some charts generate a random password or key at install time: database
password, application encryption key, `SECRET_KEY`… On a rebuilt cluster,
these secrets are **regenerated** with new values, and the restored data
become unreadable (database inaccessible, encrypted data lost).

> **Every secret that data depends on is defined in Git (sops), never
> generated in the cluster.**

In practice:
- in the Helm values, use `existingSecret` (or equivalent) pointing to a sops
  Secret;
- for each new chart, check whether it generates something (`randAlphaNum`,
  `lookup`, init Job);
- cert-manager certificates and service tokens can be regenerated safely.

This is what Velero would do (it also backs up the Secrets). Velero is not
used because it conflicts with Flux. This rule replaces it.

## Repository layout

```
s3://backup-private/                 # bucket of the k3s-private cluster
├── <app>-<NN>/                      # one restic repository per instance (its PVC)
│   e.g. grist-01/, grist-02/, linkding-01/
└── pg/<pg-cluster>/                 # CloudNativePG backups
s3://backup-public/                  # bucket of the k3s-public cluster
└── <app>-<NN>/
```

## Declaring the backup of an app

The k3s equivalent of `clan.core.state`: a feature declares its data, the
backups and the restore follow. A feature (`kubernetes/features/<app>/`) that
has data uses the kustomize component `kubernetes/components/volsync/`
(`components: [../../components/volsync]`), which provides, for each instance
`<app>-<NN>` (`APP`):

| Object | Role |
|---|---|
| PVC `<app>-<NN>` (StorageClass `zfs`) | the data volume, used by the app (`existingClaim: ${APP}`). Created from the last backup (populator), empty for a new instance |
| `ReplicationSource <app>-<NN>` | scheduled backup, retention 7 daily, 4 weekly, 6 monthly |
| `ReplicationDestination <app>-<NN>-dst` | restore of the PVC when it is created |
| Secret `<app>-<NN>-volsync` | repository `<base>/<app>-<NN>`, restic password and Garage key, filled by Flux |

Where is what, for the instance `grist-01` of the private cluster:

| What | Where |
|---|---|
| Feature (manifests, options) | `kubernetes/features/grist/` |
| Instance (options, secrets) | `kubernetes/apps/private/grist-01/` |
| Namespace, Flux Kustomization, PVC | `grist-01` |
| Backup repository | `s3://backup-private/grist-01` |
| Commands | `just k3s-backup-{create,list,restore} grist-01` |

The options of the component (`kubernetes/components/volsync/options.yaml`)
are set in the `ks.yaml` of the instance, with those of the feature:

```yaml
# ks.yaml of an instance (example: kubernetes/apps/private/grist-01/ks.yaml)
spec:
  path: ./kubernetes/apps/private/grist-01
  targetNamespace: grist-01
  timeout: 15m             # the PVC is restored before the app starts
  postBuild:
    substitute:
      APP: grist-01
      APP_HOST: grist.ma-cabane.net    # option of the feature
      VOLSYNC_CAPACITY: 5Gi            # default 1Gi
      # VOLSYNC_SCHEDULE: "30 2 * * *" # cron, UTC; default "0 3 * * *" (4 am in Paris)
      # VOLSYNC_UID: "1000"            # owner of the app's files, default 1000
    substituteFrom:
      - kind: Secret
        name: volsync-restic
```

The credentials are in **one sops Secret per cluster**,
`kubernetes/infra/private/volsync-restic.sops.yaml` (`flux-system`, applied by
the Kustomization `infra`): `VOLSYNC_REPOSITORY_BASE`,
`VOLSYNC_RESTIC_PASSWORD`, `VOLSYNC_S3_ACCESS_KEY_ID`,
`VOLSYNC_S3_SECRET_ACCESS_KEY`, `VOLSYNC_S3_REGION`. No sops file per app.

Flux substitutes `${…}` in **every** manifest of the instance: a `${VAR}` that is
not Flux's (a shell script in a ConfigMap, for example) is emptied. Exclude
such a resource with the annotation
`kustomize.toolkit.fluxcd.io/substitute: disabled`.

## How a volume is backed up

The PVCs to back up use the StorageClass **`zfs`** (OpenEBS ZFS LocalPV, one
dataset per PVC under `rpool/k3s`, disko template `zfs-k3s-node`). VolSync
takes a ZFS snapshot, clones it into a temporary PVC and restic copies that
frozen state (`copyMethod: Snapshot`): crash-consistent, like after a power
cut, which SQLite and the embedded databases survive. Postgres still goes
through CloudNativePG. The restic cache (index of the repository) is on
`local-path`: not backed up, not in `rpool/k3s`.

Validated by the pilot, then by grist. What it
needs:
- the pods may reach Garage: `podEgress.allowed` of the k3s feature (NixOS
  firewall of the node), `192.168.244.32:443`;
- `moverSecurityContext` (non-root, the uid/gid of the app's files:
  `VOLSYNC_UID`/`VOLSYNC_GID`);
- a volume with data: on an empty volume, restic skips the backup
  (`Directory is empty skipping backup`, result `Successful`).

The first backup runs as soon as the app is created, then on the schedule.
On a rebuilt cluster it holds the restored data: the PVC is only bound once
the populator has restored it.

`local-path` (no snapshots) only holds data that is not backed up. A copy of
a `local-path` volume (`copyMethod: Direct`) is taken while the app writes:
consistency is not guaranteed.

## Commands

The equivalent of `clan backup create/list/restore`, on the cluster of the
current kubeconfig (`k3s-priv-01` by default, last argument):

| Command | What it does |
|---|---|
| `just k3s-backup-create <app>` | backup now, on top of the schedule (before a move or a risky operation): sets `trigger.manual`, waits, prints the restic summary, removes `trigger.manual` (it replaces the schedule while set) |
| `just k3s-backup-list <app> [private\|public]` | `restic snapshots` of the repository, from the admin workstation. Credentials read from Git (`volsync-restic.sops.yaml` of the cluster), kept in memory: works when the app or the whole cluster is gone |
| `just k3s-backup-copy <src> <dst> [private\|public]` | copy the backups of an instance to another one in the same bucket (rename an instance: `restic copy`, same password, deduplicated). Refuses an existing destination |
| `just k3s-backup-restore <app> [latest\|<date>]` | restore into the existing PVC: asks to type the app name, suspends Flux and the scheduled backup, stops the workloads mounting the PVC, restores (`restoreAsOf` for a date, files absent from the backup deleted), then restarts everything. On failure the app stays stopped |
| `just k3s-app-reset <app> [context] [private\|public]` | delete an instance for good, to start it again empty: namespace, volumes (PVs switched to `Delete`, leftover `ZFSVolume`/`ZFSSnapshot` removed clones first), then `restic forget --prune` of every snapshot (an empty repository restores an empty volume); Flux recreates it if it still declares it. Asks for the app name only if the instance is on `main` ([FLUX.md](./FLUX.md#testing-an-app-from-a-branch)) |

```bash
just k3s-backup-create grist-01
just k3s-backup-list grist-01
just k3s-backup-restore grist-01 2026-12-30T03:00:00Z
```

### Checking the backups

```bash
kubectl get replicationsource -A                          # last sync, next sync, errors
just k3s-backup-list <app>
```

To watch in the monitoring: age of the last successful backup per
`ReplicationSource`, with an alert beyond 48 h.

## Restoring a volume

Two methods, both provided: A by the component (PVC created, rebuilt
cluster), B by `just k3s-backup-restore` (existing PVC, back to a date). The
YAML below shows what they create.

### A. Volume populator (restore when the PVC is created)

The PVC of the app points to a `ReplicationDestination`. When it is created,
it is filled from the last backup **before** the app starts.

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
    storageClassName: zfs
    volumeSnapshotClassName: zfs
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
  storageClassName: zfs
  resources:
    requests:
      storage: 5Gi
  dataSourceRef:
    apiGroup: volsync.backube
    kind: ReplicationDestination
    name: grist-data-dst
```

The populator relies on the last restored state (`latestImage`), a
**VolumeSnapshot**: the method of the `zfs` PVCs (`storageClassName: zfs`,
`volumeSnapshotClassName: zfs` in the `ReplicationDestination`). Validated by
the pilot (restore test, provided by the component since): the PVC
waits (`VolSyncPopulatorReplicationDestinationNoLatestImage` events, normal)
until the restore is done, then is created from its snapshot.

### B. Direct restore into an existing PVC

1. The app is stopped (`replicas: 0`) or not deployed yet.
2. The PVC exists, empty.
3. A `ReplicationDestination` restores **into this PVC**:

```yaml
spec:
  trigger:
    manual: restore-2026-12-23
  restic:
    repository: grist-data-restic
    copyMethod: Direct
    destinationPVC: grist-data
    # restoreAsOf: "2026-12-20T03:00:00Z"   # to go back to a precise time
```

4. Wait for `status.lastManualSync == restore-2026-12-23`, then restart the
   app.

For a full rebuild to stay automatic with this method, Flux applies for each
app a « data » Kustomization (PVC + `ReplicationDestination`) **before** the
« app » Kustomization (`dependsOn` + health checks). **(to validate)** during
the pilot.

## Moving an app

### To another node of the same cluster

Future case, once the cluster has agents. With `local-path`, the volume is
tied to the disk of the node: Kubernetes never moves the app by itself.

1. Stop the app (`replicas: 0`, commit), then **final backup**
   (`trigger.manual`).
2. In Git:
   - change the `nodeSelector` of the app to the new node;
   - recreate the PVC (new name, or deletion of the old one) and the restore
     (method A or B).
3. Flux applies. With `local-path`, the volume is created on the node where
   the pod is scheduled (`WaitForFirstConsumer`), then restored.
4. Restart the app, check, then delete the old volume on the old node.

### To another cluster (private → public, home → cloud)

1. **Source**: stop the app, then final backup (`trigger.manual`), and check
   `lastManualSync`.
2. **Copy the repository** to the bucket of the target cluster (each cluster
   keeps its own credentials):
   ```bash
   rclone sync garage:backup-private/grist/data garage:backup-public/grist/data
   # or, to also change the restic password:
   restic -r <target> init --from-repo <source> --copy-chunker-params
   restic -r <target> copy --from-repo <source>
   ```
3. **Git**:
   - move the app from `kubernetes/clusters/private` to
     `kubernetes/clusters/public`;
   - replace the restic Secret with the one of the target cluster (sops, key
     of the target cluster);
   - check the network rules (a public cluster reaches nothing inside) and the
     app secrets (rule above).
4. **Flux**: the app disappears from the source, appears in the target, and
   its data are restored.
5. Once checked, delete the old repository in the source bucket (or keep it
   for a while as an archive).

Downtime: a few minutes, the time of the final backup and of the restore.
That is acceptable, high availability is not a goal.

## Postgres (CloudNativePG)

Continuous backup (WAL + base backups) to S3, through the **Barman Cloud**
plugin. **(to validate)**: the exact shape of the resources (`ObjectStore` of
the plugin) depending on the CloudNativePG version.

Rules:
- **one `serverName` (path) per Postgres cluster and per life**: a restored
  cluster writes under a **new** name, so as to never overwrite the history of
  the old one;
- the credentials of the application roles are in Git (sops), not generated
  (rule above).

### Restoring or moving

The new Postgres cluster starts from the backups of the old one:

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
      #   targetTime: "2026-12-20 03:00:00+01"   # point-in-time restore
  externalClusters:
    - name: grist-db-v1
      # → bucket and serverName of the old cluster (read-only)
  # backups of the new cluster → serverName "grist-db-v2"
```

For a change of k3s cluster: copy the path `pg/grist-db-v1` to the target
bucket (rclone), then the same procedure.

## Off-site copy

On the Garage machine (NixOS), a systemd timer runs `rclone sync` of each
bucket to the remote S3.

- The restic repositories are immutable files: replication is safe.
- Only the Garage machine has the credentials of the remote S3 (clan vars).
  The clusters do not.
- If possible, **retention lock** (object lock) on the remote S3.
- `rclone sync` also replicates the deletions (restic prune). The retention
  lock and/or a `--backup-dir` on the remote side protect against a malicious
  deletion.

## Loss of Garage (s3-01)

The off-site copy holds the **same restic repositories** (same objects, same
restic password). The recovery **rebuilds a Garage** and copies the buckets
back into it; the clusters change nothing:

1. Reinstall s3-01, or any NixOS machine with the feature `garage`
   (`clan machines install`). The S3 keys are clan vars: the same keys are
   created again, and `garage.ma-cabane.net` points to it (DNS of the
   feature).
2. Copy the buckets back from the off-site S3: `rclone sync <off-site>:backup-*
   → Garage`, on the Garage machine (it holds the off-site credentials) ⬜
   recipe to write with the off-site copy.
3. The restores work as usual: same endpoint, same keys, same password.

Not chosen: pointing the clusters to the off-site S3
(`VOLSYNC_REPOSITORY_BASE` in `volsync-restic.sops.yaml`). Their
`ReplicationSource` would then write into the off-site copy, and the next
`rclone sync` Garage → off-site would delete these backups; the clusters would
also hold the off-site credentials (see « Off-site copy »).

Needed outside s3-01: the off-site credentials (clan vars, decrypted by the
admin key) and the **restic password** of each cluster (sops in Git, plus a
copy in pass).

## Full rebuild

1. Recreate the machine (OpenTofu), install NixOS + k3s
   (`clan machines install`).
2. Flux redeploys everything from Git, including the `ReplicationDestination`
   and the Postgres clusters in `recovery`.
3. The volumes are restored (method A or B), then the apps start.
4. If the local S3 is lost too: rebuild Garage first (« Loss of Garage »),
   then steps 1 to 3.

The `ReplicationSource` of the new instance does not back up an empty volume:
its PVC is only bound once the populator has restored it, and its first
backup holds the restored data.

## Tests

| Frequency | Test |
|---|---|
| During the pilot | Backup, then deletion of the PVC, then restore of a small stateful app. Move of a test app private → public |
| For each new stateful app | Restore into a test namespace, and check that the app reads its data back (secrets rule) |
| 1 to 2 times a year | Full rebuild of a cluster in a disposable VM, **from the off-site S3**: Garage rebuilt in a disposable VM, buckets copied back, then the cluster restored from it |
