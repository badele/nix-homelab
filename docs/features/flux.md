<!-- BEGIN SECTION feature_informations file=./.templates/feature_flux.html -->

<div class="feature-detail">
  <h1 id="flux">
    <img src="https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/flux.svg" width="64" height="64" alt="Flux" style="vertical-align: middle; margin-right: 10px;"/>
    Flux
  </h1>
  <h2>Basic Information</h2>
  <p>GitOps: each k3s cluster applies its folder of kubernetes/clusters (installed by the k3s feature)</p>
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
        <td>k8s</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>2.10.0</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://fluxcd.io">https://fluxcd.io</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../kubernetes">kubernetes</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is Flux?

[Flux](https://fluxcd.io) is the GitOps tool of the k3s clusters: each cluster
applies its folder `kubernetes/clusters/<cluster>` of this repository, and
corrects any drift.

It is installed by Nix, with the `flux` option of the [k3s](./k3s.md) feature:
the manifests come from `flux install --export` of the `fluxcd` package of
nixpkgs, so the version follows `flake.lock`. Configuration, SOPS key and
commands: [k3s.md, « Flux »](./k3s.md#flux-optional). Managing it (layout of
`kubernetes/`, adding an app or a secret, troubleshooting):
[FLUX.md](../FLUX.md). Daily use: [K3S-ACCESS.md](../K3S-ACCESS.md).

## Documenting an application deployed by Flux

Applications deployed by Flux appear in [all-features](../all-features.md) with
the platform `k8s`. Their information comes from annotations of their
`HelmRelease`. Their version is the first image tag found in `spec.values`
(generic charts like bjw-s `app-template`), otherwise the chart version: in both
cases the value Renovate updates. Example:
[kubernetes/apps/base/it-tools](../../kubernetes/apps/base/it-tools/helmrelease.yaml).

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: it-tools
  annotations:
    homelab/description: Handy online tools for developers # required
    homelab/category: Essentials
    homelab/icon: it-tools # default: the name
    homelab/url: https://github.com/sharevb/it-tools
spec:
  values:
    controllers:
      it-tools:
        containers:
          app:
            image:
              repository: ghcr.io/sharevb/it-tools
              tag: 2025.10.12 # shown as the version
```

When the same name is also a NixOS feature (an app being migrated), both are
listed, the Flux one suffixed with `(k8s)`.

Then `just doc-update`, and optionally a page `docs/features/<name>.md` starting
with the generated section (copy the first two lines of this page).
