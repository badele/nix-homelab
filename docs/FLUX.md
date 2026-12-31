# Flux — managing the k3s clusters

Flux applies the content of `kubernetes/` to the k3s clusters: everything that
runs in a cluster is declared in Git, a merge on `main` is a deployment. This
page explains the layout of `kubernetes/` and the daily operations: add an
application, add a secret, follow, suspend, roll back, troubleshoot.

- Installation of Flux (by Nix, k3s feature):
  [features/k3s.md](./features/k3s.md), « Flux (optional) ».
- Access to a cluster (kubeconfig, kubectl, k9s):
  [K3S-ACCESS.md](./K3S-ACCESS.md).
- Architecture and choices: [INFRA.md](../INFRA.md), « Layers 4 and 5: k3s + Flux +
  Helm ».

## How it works

```
k3s feature (Nix)             Git: main                         cluster
flux install --export   →     GitRepository flux-system   →     source-controller fetches main (1 min)
GitRepository +               Kustomization flux-system   →     kustomize-controller applies
Kustomization flux-system       = kubernetes/clusters/<c>         kubernetes/clusters/<c> (5 min)
```

- Nix only installs Flux and declares the root objects (`GitRepository` and
  `Kustomization` named `flux-system`, pointing to
  `kubernetes/clusters/<cluster>`). Everything else is in Git.
- Flux reads the **remote** repository: a change is seen once it is pushed **and
  merged on `main`** (the branch of the k3s feature).
- `prune: true` everywhere: an object removed from Git is removed from the
  cluster.
- Never `kubectl apply` / `kubectl edit` an object managed by Flux: it is
  overwritten at the next reconciliation.

## Layout of `kubernetes/`

```
kubernetes/
├── clusters/
│   └── private/                    # root of the k3s-priv-01 cluster (Kustomization flux-system)
│       ├── kustomization.yaml      # resources: infra.yaml, infra-configs.yaml, apps.yaml
│       ├── infra.yaml              # Flux Kustomization "infra"         → kubernetes/infra/private
│       ├── infra-configs.yaml      # Flux Kustomization "infra-configs" → kubernetes/infra/private/configs (dependsOn infra)
│       └── apps.yaml               # Flux Kustomization "apps"          → kubernetes/apps/private (dependsOn infra-configs)
├── infra/
│   ├── base/                       # shared by every cluster, never a secret
│   │   ├── sources/                # chart sources (app-template, cert-manager, Hetzner)
│   │   └── cert-manager/           # cert-manager + Hetzner DNS-01 webhook
│   └── private/                    # what the private cluster takes from base/ + its own secrets
│       ├── kustomization.yaml
│       ├── sops-canary.sops.yaml
│       ├── hetzner-token.sops.yaml # DNS-01 token (cert-manager)
│       └── configs/                # needs the CRDs above: ClusterIssuers, wildcard certificate
├── components/
│   └── volsync/                    # backup and restore of the data of a feature (options.yaml)
├── features/                       # one folder per application, like a NixOS feature
│   ├── it-tools/                   # namespace, HelmRelease, options.yaml
│   └── grist/                      # + Middleware, components: volsync
└── apps/
    └── private/
        ├── kustomization.yaml      # the instances enabled on the private cluster (<instance>/ks.yaml)
        ├── it-tools-01/            # an instance: ks.yaml (Flux Kustomization, options) + kustomization.yaml
        └── grist-01/               #   + secret.sops.yaml (its own secrets)
```

| Level                     | Flux object                       | Applied                                           | Contains                                                                              |
| ------------------------- | --------------------------------- | ------------------------------------------------- | ------------------------------------------------------------------------------------- |
| `clusters/<cluster>`      | Kustomization `flux-system` (Nix) | first                                             | only the three Kustomizations below                                                   |
| `infra/<cluster>`         | Kustomization `infra`             | after `flux-system`                               | chart sources and controllers: cert-manager, later VolSync, CloudNativePG, monitoring |
| `infra/<cluster>/configs` | Kustomization `infra-configs`     | once `infra` is Ready (`dependsOn`, `wait: true`) | objects using the CRDs of the controllers: ClusterIssuers, certificates               |
| `apps/<cluster>`          | Kustomization `apps`              | once `infra-configs` is Ready                     | the applications                                                                      |

`infra/base/` and `features/` hold the definitions, `<cluster>/` decides what a
cluster runs. An application is a **feature** (`features/<app>/`, written once,
its options in `options.yaml`), and a cluster runs **instances** of it
(`apps/<cluster>/<app>-<NN>/`), each with its own namespace, volume, backup
repository and domain: the same pattern as `modules/nixos/features/<app>` and
`homelab.features.<app> = { … }`. A future public cluster gets
`clusters/public`, `infra/public`, `apps/public`, reusing the same features.

Why two infra levels: a `ClusterIssuer` cannot be applied before cert-manager
has installed its CRDs, and Flux validates a whole Kustomization before applying
it.

The `infra` and `apps` Kustomizations decrypt the SOPS secrets with the age key
of the cluster (secret `flux-system/sops-age`, put by the k3s feature).

## Following Flux

The `flux` CLI is in the devshell (same version as the cluster) and on the node.
From the admin workstation (context of the cluster):

```bash
flux check                                  # controllers and CRDs
flux get all -A                             # everything: sources, Kustomizations, HelmReleases
flux get kustomizations                     # flux-system, infra, apps: READY True, last revision of main
flux get helmreleases -A                    # one line per application
flux events -A                              # what happened recently
flux logs --level=error                     # controller errors
```

Shortcuts (cluster `k3s-priv-01` by default, last argument):

| Command | Does |
|---|---|
| `just flux-status` | live view of the Kustomizations and HelmReleases (`watch`) |
| `just flux-reconcile [ks]` | fetch `main` and apply now (`flux-system` by default, or a layer/instance: `apps`, `grist-01`) |
| `just flux-suspend <ks>` | stop Flux applying a Kustomization (manual change, test) |
| `just flux-resume <ks>` | apply it again |

All the Kustomizations and HelmReleases must be `READY True` on the last commit
of `main` (`main@sha1:…`).

### Applying a commit now

Flux checks `main` every 5 minutes (`homelab.features.k3s.flux.interval`), and
applies a new commit as soon as it is fetched. When is the next check, and
does the cluster already run the last commit of GitHub:

```bash
just flux-next                # cluster k3s-priv-01 by default: just flux-next <machine>
```

To apply a merge immediately:

```bash
just flux-reconcile                                       # fetch main, then apply the root
flux reconcile kustomization apps                         # then a given layer
flux reconcile helmrelease it-tools -n it-tools-01        # or a given instance
```

## Adding an application

An application is written once as a **feature**, then instantiated per
cluster. Examples: `it-tools` (stateless,
[kubernetes/features/it-tools](../kubernetes/features/it-tools/helmrelease.yaml))
and `grist` (data backed up, [kubernetes/features/grist](../kubernetes/features/grist)).

| | Folder | Holds |
|---|---|---|
| Feature | `kubernetes/features/<app>/` | `namespace.yaml`, `helmrelease.yaml` (named `<app>`), `kustomization.yaml`, `options.yaml` |
| Instance | `kubernetes/apps/<cluster>/<app>-<NN>/` | `ks.yaml` (Flux Kustomization: the options), `kustomization.yaml` (the feature + its secrets), `secret.sops.yaml` if needed |

The instance name `<app>-<NN>` (`grist-01`, `grist-02`…) is the namespace, the
Flux Kustomization, `APP`, the volume and the backup repository
(`backup-<cluster>/<app>-<NN>`); the domain is an option (`APP_HOST`). Two
instances of the same application never share anything.

1. **Choose the chart**: the official chart when there is one (with its
   `HelmRepository` or `OCIRepository` in `infra/base/sources/`), otherwise the
   generic bjw-s `app-template` (already in `infra/base/sources/`). Pin the
   image tag (never `latest`): Renovate will update it.

2. **Write the feature `kubernetes/features/<app>/`**, with `${APP}` and the
   options instead of fixed values (Flux substitutes them, `${VAR:=default}`
   for a default):

   ```yaml
   # namespace.yaml
   apiVersion: v1
   kind: Namespace
   metadata:
     name: ${APP}
     labels:
       # restricted when the image runs as non-root without capabilities,
       # otherwise baseline (the cluster default)
       pod-security.kubernetes.io/enforce: restricted
   ```

   ```yaml
   # helmrelease.yaml (app-template): no namespace, the instance sets it
   apiVersion: helm.toolkit.fluxcd.io/v2
   kind: HelmRelease
   metadata:
     name: <app>
     annotations: # shown in docs/all-features.md (features/flux.md)
       homelab/description: <one line>
       homelab/category: <category of all-features.md>
       homelab/url: <project page>
   spec:
     interval: 1h
     chartRef:
       kind: OCIRepository
       name: app-template
       namespace: flux-system
     install:
       remediation: { retries: 3 }
     upgrade:
       remediation: { retries: 3 }
     values:
       controllers:
         <app>:
           containers:
             app:
               image: { repository: <registry/image>, tag: <version> }
               probes:
                 { liveness: { enabled: true }, readiness: { enabled: true } }
               resources:
                 requests: { cpu: 10m, memory: 32Mi }
                 limits: { memory: 128Mi }
               securityContext:
                 allowPrivilegeEscalation: false
                 capabilities: { drop: ["ALL"] }
       defaultPodOptions:
         securityContext:
           runAsNonRoot: true
           runAsUser: <uid of the image>
           seccompProfile: { type: RuntimeDefault }
       service:
         app:
           controller: <app>
           ports:
             http: { port: <port of the image> }
       ingress:
         app:
           className: traefik
           hosts:
             - host: ${APP_HOST}
               paths:
                 - path: /
                   service: { identifier: app, port: http }
   ```

   ```yaml
   # kustomization.yaml
   apiVersion: kustomize.config.k8s.io/v1beta1
   kind: Kustomization
   resources:
     - namespace.yaml
     - helmrelease.yaml
   # components: [../../components/volsync]   # data to back up (docs/K3S-BACKUP.md)
   ```

   ```yaml
   # options.yaml: every ${VAR} of the feature (those of its components are in
   # their own options.yaml), like mkOption
   APP:      { required: true, description: "Instance name <app>-<NN>" }
   APP_HOST: { required: true, description: "Domain of the instance" }
   ```

   The uid and the port of an image: `podman inspect <image>` (`User`,
   `ExposedPorts`), or the documentation of the image.

3. **Create the instance `kubernetes/apps/private/<app>-01/`** and list it in
   `kubernetes/apps/private/kustomization.yaml` (`- <app>-01/ks.yaml`):

   ```yaml
   # kustomization.yaml
   apiVersion: kustomize.config.k8s.io/v1beta1
   kind: Kustomization
   resources:
     - ../../../features/<app>
     # - secret.sops.yaml   # its own secrets (« Adding a secret »)
   ```

   ```yaml
   # ks.yaml: the options of the instance
   apiVersion: kustomize.toolkit.fluxcd.io/v1
   kind: Kustomization
   metadata:
     name: <app>-01
     namespace: flux-system
   spec:
     path: ./kubernetes/apps/private/<app>-01
     targetNamespace: <app>-01
     interval: 10m
     retryInterval: 1m
     prune: true
     wait: true
     sourceRef: { kind: GitRepository, name: flux-system }
     # decryption: { provider: sops, secretRef: { name: sops-age } }   # with a secret
     postBuild:
       substitute:
         APP: <app>-01
         APP_HOST: <app>.ma-cabane.net
       # substituteFrom: [{ kind: Secret, name: volsync-restic }]       # with volsync
   ```

4. **Check before committing**:

   ```bash
   just k8s-check                                               # names, options of every instance (also pre-commit)
   kubectl kustomize kubernetes/apps/private/<app>-01 >/dev/null  # the tree builds
   just k8s-scan <app>                                          # trivy: manifests and images
   just k8s-kubescape <app>                                     # kubescape: NSA, MITRE, CIS posture
   # render the chart with the values of the HelmRelease
   python3 -c 'import sys,yaml; print(yaml.safe_dump(yaml.safe_load(open(sys.argv[1]))["spec"]["values"]))' \
     kubernetes/features/<app>/helmrelease.yaml > /tmp/values.yaml
   helm template <app> oci://ghcr.io/bjw-s-labs/helm/app-template --version <version> -n <app>-01 -f /tmp/values.yaml
   ```

5. **Branch, PR, merge**, then
   `flux reconcile kustomization flux-system --with-source` and:

   ```bash
   flux get helmreleases -n <app>-01
   kubectl -n <app>-01 get pods,ingress
   curl -s -H 'Host: <app>.ma-cabane.net' http://<node IP> | head
   ```

6. **Publish the name** (DNS and menu), in the machine of the cluster, like a
   NixOS feature:

   ```nix
   # machines/k3s-priv-01/configuration.nix
   homelab.features.k3s.apps.<app> = {
     # serviceDomain = "<app>.ma-cabane.net";  # default; must match the Ingress host
     publish.dns = [ "private" ];   # blocky (collect.dns) → node IP
     publish.menu = [ "private" ];  # homepage (collect.menu)
     category = "Essentials";
     description = "…";
   };
   ```

   Then `just nixos-update k3s-priv-01` and redeploy the blocky and homepage
   hosts (they read the catalog of every machine at build time). If the app
   moves from a NixOS host, remove its `publish.dns` there in the same commit:
   otherwise blocky returns both addresses.

7. **Document**: `just doc-update` (the HelmRelease annotations feed
   `docs/all-features.md`).

### Migrating a NixOS recipe

An app that ran as a NixOS feature (podman, `modules/nixos/features/<app>`)
moves to the cluster while its NixOS recipe is kept for now (fallback,
rollback). Example: it-tools, still enabled on constellation, unpublished.

1. Name the HelmRelease like the NixOS feature (`it-tools`), with its `homelab/*`
   annotations: the docs show it under this name.
2. In the NixOS module, mark the recipe as replaced:

   ```nix
   # modules/nixos/features/<app>/default.nix, appInfos
   migratedTo = "kubernetes/features/<app>";
   ```

3. Publish the name from the cluster and remove it from the old host in the
   same commit (step 6 above).
4. `just doc-update`: the app appears once (k3s) in the README and
   `docs/all-features.md`; the recipe moves to « Legacy NixOS recipes », and the
   page `docs/features/<app>.md` gets a « Legacy NixOS recipe » block.

When the fallback is no longer needed: remove the feature from the machines,
then the module; the legacy entry disappears at the next `just doc-update`.

## Certificates (cert-manager)

Every Ingress of the cluster gets valid HTTPS without TLS settings of its own:

- cert-manager obtains a wildcard `*.ma-cabane.net` from Let's Encrypt, with a
  **DNS-01** challenge at Hetzner (webhook `cert-manager-webhook-hetzner`): Let's
  Encrypt only checks a TXT record, the names can stay private.
- The certificate (Secret `kube-system/wildcard-ma-cabane-net-tls`) is the
  default certificate of Traefik (`TLSStore` `default`).
- The NixOS hosts keep their own certificates (Caddy, same DNS-01 at Hetzner):
  each name is served, and its TLS terminated, where blocky points it.

### Hetzner token (once)

The token of the private DNS records, shared by everything of the homelab
that writes them (Hetzner API token, Read & Write, project of the
`ma-cabane.net` zone, named `<year>-nix-homelab-private-dns` at Hetzner): the
same value as the clan var `private_dns_api_key` of Caddy.

Typed at a hidden prompt (not in the shell history), never written in clear on
disk: sops reads the Secret from stdin, and `--filename-override` applies the
`.sops.yaml` rule of the cluster (admin key + Flux key).

```bash
read -rs "token?Hetzner token: " && echo   # zsh; bash: read -rsp "Hetzner token: " token
{
cat <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: hetzner-secret
  namespace: cert-manager
stringData:
  api-token: ${token}
EOF
} | sops encrypt --filename-override kubernetes/infra/private/hetzner-token.sops.yaml \
    > kubernetes/infra/private/hetzner-token.sops.yaml
unset token

grep api-token kubernetes/infra/private/hetzner-token.sops.yaml                    # must be ENC[…]
sops decrypt kubernetes/infra/private/hetzner-token.sops.yaml | grep -c api-token  # 1: decryptable
```

- Rotation: create the new token, run the command again, merge (Flux applies
  it), regenerate the clan var (`clan vars generate <machine> --generator
  private_dns_api_key --regenerate`) and redeploy the Caddy hosts, then revoke
  the old token at Hetzner.
- Revoking it stops the renewals of both Caddy and cert-manager (the issued
  certificates stay valid up to 90 days).

### Staging, then production

The certificate starts with the `letsencrypt-staging` issuer (untrusted
certificate, no rate limits). Check:

```bash
flux get kustomizations                        # infra, infra-configs Ready
kubectl get clusterissuers                     # letsencrypt-staging, letsencrypt Ready
kubectl -n kube-system get certificate         # wildcard-ma-cabane-net Ready
kubectl get challenges -A                      # empty once solved
```

Once it is Ready, set `issuerRef.name` to `letsencrypt` in
`kubernetes/infra/private/configs/wildcard-certificate.yaml`, commit, merge,
then delete the staging Secret so the certificate is issued again:

```bash
kubectl -n kube-system delete secret wildcard-ma-cabane-net-tls
openssl s_client -connect 192.168.244.48:443 -servername it-tools.ma-cabane.net </dev/null 2>/dev/null \
  | openssl x509 -noout -issuer -enddate       # issuer: Let's Encrypt, ~90 days
```

Stuck: `kubectl describe certificate,certificaterequest,order,challenge -A`, and
the webhook logs
(`kubectl -n cert-manager logs deploy/cert-manager-webhook-hetzner`). Renewal is
automatic (30 days before expiry).

## Adding a secret

Secrets are SOPS files encrypted in Git, decrypted in the cluster by Flux. Only
`data` / `stringData` are encrypted (`.sops.yaml` rule for
`kubernetes/(clusters|infra|apps)/<cluster>/`): the object stays readable in
reviews.

```bash
# In the folder of the instance (never in features/: shared by every
# instance). Read from stdin, encrypted on the fly: never in clear on disk.
f=kubernetes/apps/private/<app>-NN/secret.sops.yaml
{
cat <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: <app>-secret            # no namespace: the instance sets it
stringData:
  PASSWORD: $(openssl rand -hex 32)
EOF
} | sops encrypt --filename-override "$f" > "$f"
# then: - secret.sops.yaml in the resources of its kustomization.yaml, and
# decryption (sops-age) in its ks.yaml
```

- Edit later: `sops kubernetes/apps/private/<app>-NN/secret.sops.yaml`
  (decrypted in `$EDITOR`, re-encrypted on save).
- Check that the values are `ENC[…]` before `git add`.
- **Every secret that data depend on** (database password, encryption key) is
  defined here, never generated by a chart: otherwise a rebuilt cluster cannot
  read its restored data ([K3S-BACKUP.md](./K3S-BACKUP.md)). In the Helm values,
  use the `existingSecret` option of the chart.
- New cluster: add its Flux public key to `.sops.yaml`
  (`clan vars get <node> k3s-flux-age/pub`) and a rule for its folders, then
  `sops updatekeys <file>` on the existing files it must read.

**SOPS canary**: `kubernetes/infra/private/sops-canary.sops.yaml` is an
encrypted Secret with no real data. If decryption works, it exists in the
cluster:

```bash
kubectl -n flux-system get secret sops-canary -o jsonpath='{.data.canary}' | base64 -d   # → flux-decrypts-sops
```

## Changing, rolling back, removing

| Need                                                            | How                                                                                                                                                                   |
| --------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Update an application                                           | change the image tag (or chart version) in Git, merge; normally a Renovate PR                                                                                         |
| Roll back                                                       | `git revert <commit>`, merge: Flux goes back to the previous version                                                                                                  |
| Remove an application                                           | remove it from `apps/<cluster>/kustomization.yaml` (and its folder if no cluster uses it), merge: Flux deletes its objects (`prune`) and PVCs; the volumes (`Retain`) and backups stay until `just k3s-app-reset <app>-<NN>` |
| Stop Flux from touching an application (manual troubleshooting) | `flux suspend helmrelease <app> -n <app>`, then `flux resume helmrelease <app> -n <app>`                                                                              |
| Stop a whole layer                                              | `flux suspend kustomization apps` / `flux resume kustomization apps`                                                                                                  |

A suspension is not in Git: always resume afterwards (`flux get all -A` shows
`SUSPENDED True`).

## Testing an app from a branch

Flux follows `main`. To try an app before merging, make the cluster follow its
branch for a while, pushed to GitHub but not merged:

```bash
git push -u origin feat/<app>
just flux-branch feat/<app>       # the cluster follows the branch (just flux-branch: show it)
just flux-status                  # <app>-01 Ready, then test it
just k3s-app-reset <app>-01       # optional: start it again empty
just flux-branch main             # back on main
```

- The whole cluster follows the branch, not only the app: start the branch
  from an up-to-date `main`.
- `flux-branch` patches the `GitRepository` `flux-system`; the k3s module
  declares `main` (`flux.branch`), so a restart of k3s brings the cluster back
  to `main` by itself.
- Back on `main`, Flux removes the instances absent from it (`prune`), but
  their volumes (`Retain`) and their **backups** stay: the first backup is made
  as soon as the instance exists, and once merged the instance would start from
  the data of the test. `just k3s-app-reset <app>-01` deletes the namespace,
  the volumes (ZFS datasets and snapshots) and forgets the restic snapshots;
  if Flux still declares the instance, it is recreated empty. It asks for the
  instance name only when the instance is on `main` (real data).
- DNS: the name is published once the machine part (`apps.<name>` of the k3s
  node) is deployed; until then, an entry in `/etc/hosts` towards the node.

## Updates (Renovate)

Renovate watches the versions written in `kubernetes/` and opens one PR per
update: chart versions (HelmRelease, OCIRepository, HelmRepository) and the
images of the HelmRelease values. Configuration: `renovate.json5` at the root
of the repo (`flux` manager only for now).

- **Supply chain**: a version is proposed once it is **14 days old**
  (`minimumReleaseAge`). ghcr.io and quay.io do not give a publication date:
  these versions stay pending, listed in the « Dependency Dashboard » issue,
  where ticking one opens its PR.
- **Merge**: read the release notes in the PR, scan
  (`just k8s-scan <app>`, `just k8s-kubescape <app>` on the PR branch), merge:
  Flux deploys.

Check locally, without a token and without opening anything:

```bash
just renovate-check            # validates renovate.json5, lists the newer versions
just renovate-check --detail   # also keeps the full JSON log of the run
```

Each newer version is shown with its age and what Renovate would do: `ready`
(PR now), `pending (n more days)`, or `no date, pending`. It reads the working
tree: a change of `renovate.json5` is checked before it is committed.

### Activation (once)

1. Merge `renovate.json5` on `main` first: Renovate uses it and skips its
   onboarding PR (« Configure Renovate »).
2. <https://github.com/apps/renovate> → Install → **Only select repositories**:
   `nix-homelab`.
3. Mend Developer Platform (<https://developer.mend.io>), sign in with GitHub:
   - product: **Renovate Only** (free; the security scans are trivy and
     kubescape);
   - mode: **Scan and Alert** (the default « Scan Only » is silent: no PR, no
     Dependency Dashboard).
4. Check: the repository page on developer.mend.io shows the logs and runs
   Renovate on demand; the « Dependency Dashboard » issue lists the same
   versions as `just renovate-check`. Issues must be enabled on the repository.

### Security update

Renovate skips the 14 days only for a known vulnerability of the current
version (`vulnerabilityAlerts`: GitHub Dependabot alerts, OSV). These sources
cover packages (npm, PyPI, Go…), not container images nor Helm charts: for
`kubernetes/`, the trigger is manual.

1. Detect: `just k8s-scan <app> --ignore-unfixed CRITICAL` lists the CVEs a
   newer image fixes.
2. Trigger: tick the pending version in the « Dependency Dashboard » issue,
   Renovate opens its PR at once.
3. Check: on the PR branch, `just k8s-scan <app>` shows the CVEs gone.
4. Merge: Flux deploys.

## Security scan (trivy)

`just k8s-scan <app>` checks an app as it will be deployed: each HelmRelease of
`kubernetes/{apps,infra}/base/<app>/` is rendered with its chart and values
(`scripts/k8s_render.py`), then:

- `trivy config`: the manifests (securityContext, privileges, limits…), every
  severity;
- `trivy image`: the CVEs of each image found, HIGH and CRITICAL by default.

```bash
just k8s-scan it-tools                                 # summary, images HIGH,CRITICAL
just k8s-scan it-tools --detail                        # full trivy report
just k8s-scan it-tools CRITICAL --ignore-unfixed       # only what a newer image fixes
just k8s-scan cert-manager LOW,MEDIUM,HIGH,CRITICAL
```

Arguments in any order: a severity list (images only), `--detail`, other
`trivy image` flags. By default, a summary (`scripts/trivy_summary.py`): one
line per failed check, and per image the count by severity and how many have a
fix available.

Run it before a version change (new image tag) or a hardening change, and
compare. Accepted findings go in `.trivyignore` at the root of the repo, one ID
per line with a comment explaining why. Nothing is read from the cluster: what
runs can also be scanned with
`trivy k8s --include-namespaces <app> --report summary`.

### Posture (kubescape)

`just k8s-kubescape <app>` scans the same rendered manifests with kubescape,
against the NSA, MITRE and CIS frameworks: a score per framework and one line
per failed control. It complements `trivy config` on what trivy does not report:
NetworkPolicy, CPU limits, service account token, RBAC (secrets access…). No
image scan, trivy does it.

```bash
just k8s-kubescape it-tools                            # summary
just k8s-kubescape it-tools --detail                   # full kubescape report
just k8s-kubescape it-tools --severity-threshold=high  # exit 1 from a HIGH failure (CI)
```

Other `kubescape scan` flags are passed as is (`--skip-controls=C-0017`…).
`--keep-local`: nothing is sent to the kubescape SaaS; the controls are
downloaded from the public regolibrary at each run.

## Troubleshooting

| Symptom                                     | Where to look                                                             | Usual cause                                                                                                                                                                    |
| ------------------------------------------- | ------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `flux-system` not Ready, « path not found » | `flux get kustomizations`                                                 | the cluster folder is not on `main` yet (merge the PR)                                                                                                                         |
| `GitRepository` not Ready                   | `flux get sources git`                                                    | network from the node to GitHub, branch name                                                                                                                                   |
| `infra` / `apps` not Ready                  | `kubectl -n flux-system describe kustomization <name>`                    | invalid manifest (`kubectl kustomize` locally), missing namespace, `dependsOn` not Ready                                                                                       |
| « failed to decrypt » / sops error          | `flux events --for Kustomization/infra`                                   | the file is not encrypted for the Flux key of this cluster (`.sops.yaml`, `sops updatekeys`), or `flux-system/sops-age` missing (`systemctl status k3s-flux-sops` on the node) |
| HelmRelease not Ready                       | `flux get helmreleases -A`, `kubectl -n <app> describe helmrelease <app>` | wrong values (render with `helm template`), chart not found (`flux get sources oci -A`)                                                                                        |
| HelmRelease Ready but the pod fails         | `kubectl -n <app> get pods`, `describe pod`, `logs`                       | image tag, port, probes, uid (Pod Security `restricted` refuses root)                                                                                                          |
| Pod refused « violates PodSecurity »        | `kubectl -n <app> get events`                                             | the image needs root or capabilities: fix the `securityContext`, or remove the `restricted` label of the namespace                                                             |
| HelmRelease stuck after failures            | `flux get helmreleases -n <app>`                                          | `flux suspend` then `flux resume` the HelmRelease to retry                                                                                                                     |

## Upgrading Flux

Flux follows nixpkgs (`pkgs.fluxcd`, `flake.lock`): after a nixpkgs update,
`just nixos-update <node>` applies the new manifests, and the CLI of the
devshell follows the same version. The
`✗ flux X <Y (new CLI version is available)` line of `flux check` only compares
with the last GitHub release.
