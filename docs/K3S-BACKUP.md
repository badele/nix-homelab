# k3s backups and restores

Procedures to back up, restore and move the applications of the k3s clusters
(`k3s-private`, `k3s-public`, and `k3s-cloud` for disaster recovery). Overall
architecture: [INFRA.md](../INFRA.md), section « Data and backups ».

> Status: **being deployed** on `k3s-private`: ZFS LocalPV (StorageClass
> `zfs`, snapshots) and VolSync are installed by Flux (`kubernetes/infra`).
> The YAML snippets are validated by the pilot (test PVC in
> `kubernetes/apps/private/volsync-test/`, then grist); the points still to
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
├── <namespace>/<pvc>/               # one restic repository per PVC
│   e.g. grist/data/, linkding/data/
└── pg/<pg-cluster>/                 # CloudNativePG backups
s3://backup-public/                  # bucket of the k3s-public cluster
└── <namespace>/<pvc>/
```

Each backed-up PVC has a Secret (encrypted by sops in Git):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: grist-data-restic
  namespace: grist
stringData:
  RESTIC_REPOSITORY: s3:https://garage.ma-cabane.net/backup-private/grist/data
  RESTIC_PASSWORD: <restic password of the cluster>
  AWS_ACCESS_KEY_ID: <key of the backup-private bucket>
  AWS_SECRET_ACCESS_KEY: <secret>
```

To avoid repeating these blocks in every app, a **kustomize component**
`kubernetes/components/volsync/` is created. The app only provides the PVC
name, its size and the schedule. **(to validate)**: substitution with Flux
variables (`postBuild.substitute`) or patches.

## Backing up a volume

```yaml
apiVersion: volsync.backube/v1alpha1
kind: ReplicationSource
metadata:
  name: grist-data
  namespace: grist
spec:
  sourcePVC: grist-data
  trigger:
    schedule: "0 3 * * *"        # every day at 3 am, off-peak
  restic:
    repository: grist-data-restic
    copyMethod: Snapshot         # ZFS snapshot, copied by restic, then deleted
    volumeSnapshotClassName: zfs
    storageClassName: zfs        # temporary PVC cloned from the snapshot
    pruneIntervalDays: 7
    retain:
      daily: 7
      weekly: 4
      monthly: 6
```

The PVCs to back up use the StorageClass **`zfs`** (OpenEBS ZFS LocalPV, one
dataset per PVC under `rpool/k3s`, disko template `zfs-k3s-node`). VolSync
takes a ZFS snapshot, clones it into a temporary PVC and restic copies that
frozen state: crash-consistent, like after a power cut, which SQLite and the
embedded databases survive. Postgres still goes through CloudNativePG.

`local-path` (no snapshots) only holds data that is not backed up. A copy of
a `local-path` volume (`copyMethod: Direct`) is taken while the app writes:
consistency is not guaranteed.

### Triggering a backup right now

Useful before a move or a risky operation. Changing the value of
`trigger.manual` triggers an immediate backup, and `status.lastManualSync`
takes this value when it is done.

```yaml
spec:
  trigger:
    manual: before-move-2026-12-23
```

```bash
kubectl -n grist get replicationsource grist-data -o jsonpath='{.status.lastManualSync}'
```

Note: `trigger.manual` replaces the schedule. Set it back to `schedule`
afterwards (Git commit).

### Checking the backups

```bash
kubectl get replicationsource -A                          # last sync, next sync, errors
restic -r s3:https://garage…/backup-private/grist/data snapshots
restic -r … check
```

To watch in the monitoring: age of the last successful backup per
`ReplicationSource`, with an alert beyond 48 h.

## Restoring a volume

Two methods, depending on the storage.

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
`volumeSnapshotClassName: zfs` in the `ReplicationDestination`). **(to
validate)** by the restore test.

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

## Full rebuild

1. Recreate the machine (OpenTofu), install NixOS + k3s
   (`clan machines install`).
2. Flux redeploys everything from Git, including the `ReplicationDestination`
   and the Postgres clusters in `recovery`.
3. The volumes are restored (method A or B), then the apps start.
4. If the local S3 is lost too: point the restic and CloudNativePG Secrets to
   the **off-site S3** (or first copy it to a new Garage with rclone).

During a restore, the `ReplicationSource` of the new instance must **not** run
before the restore is finished. Otherwise, a backup of an empty volume enters
the history, and the retention may end up removing the good ones. Schedule
them after the restore (or declare them in the « app » Kustomization).

## Tests

| Frequency | Test |
|---|---|
| During the pilot | Backup, then deletion of the PVC, then restore of a small stateful app. Move of a test app private → public |
| For each new stateful app | Restore into a test namespace, and check that the app reads its data back (secrets rule) |
| 1 to 2 times a year | Full rebuild of a cluster in a disposable VM, **from the off-site S3** |
