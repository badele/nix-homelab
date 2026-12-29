<!-- BEGIN SECTION feature_informations file=./.templates/feature_garage.html -->

<div class="feature-detail">
  <h1 id="garage">
    <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/garage.png" width="64" height="64" alt="Garage" style="vertical-align: middle; margin-right: 10px;"/>
    Garage
  </h1>
  <h2>Basic Information</h2>
  <p>S3-compatible object storage (backups)</p>
  <table>
    <tbody>
      <tr>
        <th>Category</th>
        <td>
<a href="/docs/all-features.md#core-services">Core Services</a>
        </td>
      </tr>
      <tr>
        <th>Platform</th>
        <td>nixos</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>2.6.0</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://garagehq.deuxfleurs.fr">https://garagehq.deuxfleurs.fr</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../modules/nixos/features/garage">modules/nixos/features/garage</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is Garage?

[Garage](https://garagehq.deuxfleurs.fr/) is a lightweight, S3-compatible
object store. In this homelab it is the local backup target of the k3s
clusters (VolSync/restic, CloudNativePG), running on the dedicated backup
machine `s3-01` (see [INFRA.md](../../INFRA.md) and
[K3S-BACKUP.md](../K3S-BACKUP.md)).

## How it is deployed

- Single node (`replication_factor = 1`): disk redundancy comes from the ZFS
  mirror, not from Garage.
- S3 API, RPC and admin API listen on `127.0.0.1` only. Caddy publishes the S3
  API over HTTPS on `serviceDomain` (ACME DNS-01 certificate).
- Data compression is disabled: restic repositories are already compressed
  and encrypted.
- Data blocks are stored as is on disk (1 MiB files, readable from a live CD):
  every client encrypts its data before sending it (restic does). The
  metadata (bucket and object names, keys) is the only part to protect on
  the server.
- Secrets are clan vars:
  - `garage`: RPC secret + admin token (`envfile` loaded by the service);
  - `garage-key-<name>`: one S3 key per name used in `buckets`
    (`access-key-id` is public, `secret-access-key` is encrypted).
  A reinstall imports the same keys, so the clusters' configs stay valid.
- `garage-init` (oneshot, idempotent) assigns the node layout on first boot,
  imports the keys and creates the buckets with their permissions. It never
  deletes a bucket or a key.

Ports (from the port registry, appId 430): S3 `10430`, RPC `10431`,
admin `10432`.

## Configuration

```nix
homelab.features.garage = {
  enable = true;
  openFirewall = true;
  listenInterfaces = [ "br-infra" ];
  publish.dns = [ "private" ];
  dnsTargetAddress = "192.168.244.32";
  capacity = "1.6T"; # announced to the layout, below the usable pool size
  buckets = {
    backup-private.readWrite = [ "k3s-private" ];
    backup-public.readWrite = [ "k3s-public" ];
  };
};

# TLS certificate for serviceDomain
homelab.features.caddy = {
  enable = true;
  tokenScope = "private";
};
```

Then deploy: `just nixos-update <MACHINE>` generates the vars first (a new
key name gets its new key).

## Test buckets

The same Garage also hosts buckets to test projects that use S3. To keep the
backups safe:

- one key per project, with rights on its own buckets only (never `backup-*`);
- no sensitive data in clear: the project encrypts on its side, or uses
  SSE-C (key sent by the client, never stored by Garage);
- a `test-<project>` prefix, and a quota on every test bucket:

```nix
buckets.test-myproject = {
  readWrite = [ "myproject" ];
  quota.maxSize = "50G"; # writes refused beyond it
};
```

`garage-init` applies the quotas at every start (a quota removed from the
config is removed from Garage). Keep the sum of the test quotas well below the
free space needed by the backups.

## Client credentials

```bash
clan vars get <MACHINE> garage-key-k3s-private/access-key-id
clan vars get <MACHINE> garage-key-k3s-private/secret-access-key
```

S3 client settings: endpoint `https://garage.<domain>`, region `garage`,
path-style addressing. Example with restic:

```bash
export AWS_ACCESS_KEY_ID=GK... AWS_SECRET_ACCESS_KEY=...
restic -r s3:https://garage.<domain>/backup-private/<app> snapshots
```

## Administration

The `garage` CLI is installed on the host (it loads the secrets itself):

```bash
garage status
garage layout show
garage bucket list
garage bucket info backup-private
garage key list
```

Aliases: `@service-garage-{journal,status,restart,config,init-journal,health}`.

## Changing the capacity

`capacity` is only applied when the node gets its role. To change it later:

```bash
garage layout assign -c 3.5T $(garage node id -q | cut -d@ -f1)
garage layout show            # note the new version
garage layout apply --version <N>
```
