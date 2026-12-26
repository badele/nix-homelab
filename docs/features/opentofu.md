<!-- BEGIN SECTION feature_informations file=./.templates/feature_opentofu.html -->

<div class="feature-detail">
  <h1 id="opentofu">
    <img src="https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/opentofu.svg" width="64" height="64" alt="OpenTofu" style="vertical-align: middle; margin-right: 10px;"/>
    OpenTofu
  </h1>
  <h2>Basic Information</h2>
  <p>Creates the VMs on Proxmox (provider bpg/proxmox 0.123.1)</p>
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
        <td>1.13.12</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://opentofu.org">https://opentofu.org</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../infra/tofu">infra/tofu</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is OpenTofu?

[OpenTofu](https://opentofu.org) creates the empty machines of the homelab:
the VMs on Proxmox (provider `bpg/proxmox`), later the cloud servers. What is
inside a machine is clan's job, what is inside a cluster is Flux's job.

The version is the one of nixpkgs (devshell, `opentofu.withPlugins`), like the
provider: both follow `flake.lock`.

## Usage

```bash
just tofu proxmox plan     # read the plan
just tofu proxmox apply    # apply exactly that plan, then commit terraform.tfstate
just tofu proxmox output vms
```

- Configuration: [infra/tofu/proxmox](../../infra/tofu/proxmox/README.md)
  (one entry per VM in `vms.tf`).
- State encrypted by OpenTofu (AES-GCM), committed; passphrase in sops.
- Procedure to create, change, rebuild a VM: [PROXMOX-VM.md](../PROXMOX-VM.md).
