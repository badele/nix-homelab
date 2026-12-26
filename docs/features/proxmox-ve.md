<!-- BEGIN SECTION feature_informations file=./.templates/feature_proxmox-ve.html -->

<div class="feature-detail">
  <h1 id="proxmox-ve">
    <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/proxmox.png" width="64" height="64" alt="Proxmox VE" style="vertical-align: middle; margin-right: 10px;"/>
    Proxmox VE
  </h1>
  <h2>Basic Information</h2>
  <p>Hypervisor of the homelab: VMs (k3s, gpu) and LXC</p>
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
        <td>bare-metal</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>9.3-1</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://www.proxmox.com/en/proxmox-virtual-environment">https://www.proxmox.com/en/proxmox-virtual-environment</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../infra/proxmox">infra/proxmox</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is Proxmox VE?

[Proxmox VE](https://www.proxmox.com/en/proxmox-virtual-environment) is the
hypervisor of the homelab (node `pve-01`): it runs the VMs (`k3s-priv-01`,
later `k3s-pub-01`, `gpu-01`) and the LXCs (`dns-01`).

It is not NixOS: it is declared in the catalog (`catalog/default.nix`), its
version is the one of the installed ISO (`infra/proxmox/versions.json`).

## How it is deployed

| Step | Tool | Doc |
|---|---|---|
| Unattended install (ISO with answer file + first-boot script) | `just pve-iso <node> <version>`, `just pve-usb-write` | [PROXMOX.md](../PROXMOX.md) |
| Node configuration (network, packages, ZFS, OpenTofu token, GPU) | Ansible, `just pve-configure` | [PROXMOX.md](../PROXMOX.md) |
| Updates | Ansible, `just pve-upgrade` | [PROXMOX.md](../PROXMOX.md) |
| VMs | [OpenTofu](./opentofu.md) | [PROXMOX-VM.md](../PROXMOX-VM.md) |

Node sheet: [infra/proxmox/nodes/pve-01](../../infra/proxmox/nodes/pve-01/README.md).

`just pve-iso <node> <version>` writes the ISO version to `infra/proxmox/versions.json`: commit it after the install.
