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
        <th>Nix Homelab Module</th>
        <td><a href="../../modules/features/garage">modules/features/garage</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is Garage?

[Garage](https://garagehq.deuxfleurs.fr/) is a lightweight, S3-compatible
object store. In this homelab it is the local backup target of the k3s
clusters (VolSync/restic, CloudNativePG), running on the dedicated backup
machine `blackbox` (see [INFRA.md](../../INFRA.md) and
[K3S-BACKUP.md](../K3S-BACKUP.md)).

## How it is deployed

- Single node (`replication_factor = 1`): disk redundancy comes from the ZFS
  mirror, not from Garage.
- S3 API, RPC and admin API listen on `127.0.0.1` only. Caddy publishes the S3
  API over HTTPS on `serviceDomain` (ACME DNS-01 certificate).
- Data compression is disabled: restic repositories are already compressed
  and encrypted.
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

Then generate the vars (new keys appear when a new key name is used):

```bash
clan vars generate <MACHINE>
```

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
