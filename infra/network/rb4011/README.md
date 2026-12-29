# rb4011 (router-ladbedroom)

MikroTik RB4011, the bedroom router of the homelab. Besides routing, it runs the
**Tang** server in a RouterOS container: the encrypted servers unlock their disk
at boot by asking Tang (Clevis in their initrd; on pve-01, the encrypted ZFS
dataset of the guests), and ask for their passphrase
when Tang cannot be reached, for example once stolen. See README « Disk
Encryption » and [INFRA.md](../../../INFRA.md).

The router itself is configured by hand (RouterOS); this folder holds what the
Tang container needs: the scripts to rebuild it after a reset, and its keys.

## Hardware

|          |                                                        |
| -------- | ------------------------------------------------------ |
| Model    | MikroTik RB4011iGS+5HacQ2HnD                           |
| CPU      | Annapurna Alpine AL21400, 4 × ARM Cortex-A15 (`arm`, 32-bit) |
| RAM      | 1 GiB                                                  |
| Storage  | 512 MiB NAND (container image and keys live there)     |
| RouterOS | 7.23.3, extra package `container`                      |

## Addresses

| What                    | Value                                                             |
| ----------------------- | ----------------------------------------------------------------- |
| Router, every VLAN      | `192.168.<vlan>.253` (the other router, `.254`, is the gateway)   |
| Administration (ssh/sftp) | `192.168.240.253` (mgmt VLAN)                                   |
| Tang, for the servers   | `http://192.168.244.253:7654` (infra VLAN, dst-nat)               |
| Tang, for pve-01        | `http://192.168.240.253:7654` (dst-nat restricted to `192.168.240.16`) |
| Container network       | bridge `containers`: router `172.17.0.253/24`, `veth-tang` `172.17.0.2/24` |
| Allowed clients         | address list `tang-clients` (`192.168.244.0/24`, `192.168.240.16`) |

The container has no outbound access and cannot reach the router
(firewall rules `tang:` in [network.rsc](./network.rsc)).

## Files

| File | Content |
| ---- | ------- |
| [network.rsc](./network.rsc) | bridge, veth, NAT on `192.168.244.253` (and `192.168.240.253` for pve-01), firewall, `tang-clients` |
| [tang.rsc](./tang.rsc) | keys mount (`tang-db/` → `/var/db/tang`) and the container |
| [secrets.sops.yaml](./secrets.sops.yaml) | the Tang keys (`<thumbprint>.jwk`), sops-encrypted |
| `build/tang.tar` | image built by Nix (`.#tang-mikrotik`, `flakes/packages/flake-module.nix`), not committed |

The image is cross-compiled for armv7 from `x86_64`: `tang`, `jose` and
`busybox` (shell for `/container/shell`), entrypoint
`tangd --listen --port=7654 /var/db/tang`. The keys are never generated in the
container: they come from `secrets.sops.yaml`, so a router reset does not change
them.

## First install

1. Container support (once, by hand on the router):
   ```
   /tool/fetch url="https://download.mikrotik.com/routeros/7.23.3/container-7.23.3-arm.npk" mode=https
   /system/reboot
   /system/device-mode/update container=yes
   ```
   then a short press on the reset button within 5 minutes (it does not reset
   the configuration). Check with `/system/device-mode/print` (`container: yes`).
2. Network and firewall: upload [network.rsc](./network.rsc), then
   `/import file-name=network.rsc verbose=yes`.
3. Image and keys, from the workstation:
   ```bash
   just mikrotik-tang-image     # build/tang.tar, checks linux/arm
   just mikrotik-tang-keygen    # once: secrets.sops.yaml
   just mikrotik-tang-upload    # sftp: tang.tar, tang.rsc, tang-db/*.jwk
   ```
4. Container, on the router: `/import file-name=tang.rsc verbose=yes`, wait for
   `status=stopped` in `/container/print`, then
   `/container/start [find comment="tang"]`.
5. Check from a server of the infra VLAN:
   ```bash
   curl http://192.168.244.253:7654/adv     # a JWS
   echo test | clevis encrypt tang '{"url":"http://192.168.244.253:7654"}' -y | clevis decrypt
   ```

## Image update

```bash
just mikrotik-tang-image && just mikrotik-tang-upload
```
then on the router (the keys stay in `tang-db/`):
```
/container/stop [find comment="tang"]
/container/remove [find comment="tang"]
/container/add file=tang.tar interface=veth-tang root-dir=containers/tang mountlists=tang \
    logging=yes start-on-boot=yes comment="tang"
/container/start [find comment="tang"]
```

## RouterOS update

The usual update (`/system/package/update/install`) also updates the
`container` package. Only a manual update (`.npk` files uploaded by hand) needs
the `container-<version>-arm.npk` of the same version. Device mode, containers,
mounts and images survive the update.

## After a router reset

Steps 1, 2, then `just mikrotik-tang-upload` and step 4: the keys come back from
`secrets.sops.yaml`, the servers keep unlocking without being bound again.

## Remove

```
/container/stop [find comment="tang"]
/container/remove [find comment="tang"]
/container/mounts/remove [find comment="tang keys"]
/ip/firewall/nat/remove [find comment~"^tang:"]
/ip/firewall/filter/remove [find comment~"^tang:"]
/ip/firewall/address-list/remove [find list=tang-clients]
/interface/bridge/port/remove [find interface=veth-tang]
/interface/veth/remove veth-tang
/ip/address/remove [find comment="containers (tang)"]
/interface/bridge/remove containers
```
