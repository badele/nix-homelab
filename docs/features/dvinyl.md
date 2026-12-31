<!-- BEGIN SECTION feature_informations file=./.templates/feature_dvinyl.html -->

<div class="feature-detail">
  <h1 id="dvinyl">
    <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/webp/dvinyl.webp" width="64" height="64" alt="DVinyl" style="vertical-align: middle; margin-right: 10px;"/>
    DVinyl
  </h1>
  <h2>Basic Information</h2>
  <p>Catalog of physical collections (vinyls, CDs, books, games)</p>
  <table>
    <tbody>
      <tr>
        <th>Category</th>
        <td>
<a href="/docs/all-features.md#essentials">Essentials</a>
        </td>
      </tr>
      <tr>
        <th>Platform</th>
        <td>k8s</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>4.0.1</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://github.com/Kyonew/Dvinyl">https://github.com/Kyonew/Dvinyl</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../kubernetes/features/dvinyl">kubernetes/features/dvinyl</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is DVinyl?

[DVinyl](https://github.com/Kyonew/Dvinyl) is a self-hosted catalog for
physical collections: vinyls, CDs, books, movies, games, LEGO, board games, or
item types of your own. It runs as a single Node.js container with one SQLite
file, no external database.

![DVinyl interface](../imgs/dvinyl.png)

## Why Use DVinyl?

> Know what is on the shelf, who borrowed it, and what is missing

**Key benefits:**

- **Metadata import**: covers and details from Discogs, TMDB, Hardcover,
  IGDB (Twitch), ScreenScraper, Rebrickable, BoardGameGeek
- **Custom item types**: your own fields, formats, icon and colors, created
  from the app
- **Several users**: a role per collection, invite links, lending with due dates
- **Public share links**: a read-only view of a collection, without an account
- **Mobile**: installable as a PWA, with barcode scanning by the camera
- **Simple storage**: one SQLite file, built-in scheduled backups

## In this homelab

Instance `dvinyl-01` on k3s-priv-01, at `https://mediatheque.ma-cabane.net`
(`kubernetes/apps/private/dvinyl-01`).

### First access

DVinyl has no anonymous mode: the setup page creates the administrator account,
and asks for the `SETUP_TOKEN` of the instance secret, so nobody else on the
network can claim a fresh install:

```bash
sops decrypt --extract '["stringData"]["SETUP_TOKEN"]' \
  kubernetes/apps/private/dvinyl-01/secret.sops.yaml
```

Other users are invited from the app. OIDC login (Zitadel...) is possible later
with the `OIDC_*` variables.

### Secret

`secret.sops.yaml` of the instance (Secret `dvinyl-secret`), never in clear
([FLUX.md](../FLUX.md#adding-a-secret)):

| Key | Role |
| --- | --- |
| `PASSJWT`, `SESSION_SECRET` | Required, two different random values (`openssl rand -hex 32`); changing them logs everyone out |
| `SETUP_TOKEN` | Asked by the setup page (and to restore a backup on an empty instance) |
| `DISCOGS_TOKEN`, `TMDB_API_KEY`, `HARDCOVER_API_KEY`, `TWITCH_CLIENT_ID` / `TWITCH_CLIENT_SECRET`, `REBRICKABLE_API_KEY`, `BGG_API_KEY` | Optional, one per metadata source ([api-keys.md](https://github.com/Kyonew/Dvinyl/blob/main/docs/api-keys.md)) |

Add a key with `sops kubernetes/apps/private/dvinyl-01/secret.sops.yaml`, then
`just flux-reconcile`; the pod restarts with it.

### Storage

The pod runs as uid 1000 with a read-only root filesystem. Everything DVinyl
writes is on the PVC `dvinyl-01` (component volsync, backed up every night,
[K3S-BACKUP.md](../K3S-BACKUP.md)):

| PVC folder | Mounted on | Content |
| --- | --- | --- |
| `data/` | `/app/data` | `dvinyl.sqlite`, built-in backups (`data/backups`) |
| `uploads/` | `/app/public/uploads` | item images, avatars |
| `plugins/` | `/app/plugins` | built-in plugins and custom item types |

An init container copies the `/app/plugins` of the image over `plugins/` at each
start: built-in plugins follow the image version, custom item types stay.

## Learn More

- [DVinyl GitHub Repository](https://github.com/Kyonew/Dvinyl)
- [Docker guide](https://github.com/Kyonew/Dvinyl/blob/main/docs/docker.md)
- [Getting started](https://github.com/Kyonew/Dvinyl/blob/main/docs/getting-started.md)
