{
  config,
  lib,
  ...
}:

# s3-01 networking — trunk + one bridge per VLAN:
#   NIC (renamed "trunk") = member of br-lan (untagged) + parent of one VLAN per
#   VLAN listed in homelab.host.addresses, each VLAN enslaved to its own bridge
#   br-<vlan> carrying the host IP 192.168.<vlan-id>.32.
# The switch port must be a trunk (lan untagged + tagged VLANs); otherwise only
# br-lan (192.168.254.32) is reachable.

let
  # Only the VLANs where the host has an address (homelab.host.addresses)
  vlans = lib.filterAttrs (
    name: _: config.homelab.host.addresses ? ${name}
  ) config.homelab.vlans;

  # Tagged VLANs (lan is the untagged traffic of the trunk)
  taggedVlans = lib.filterAttrs (name: _: name != "lan") vlans;

  noIP = {
    DHCP = "no";
    LinkLocalAddressing = "no";
    IPv6AcceptRA = false;
  };

  hostAddress = name: config.homelab.host.addresses.${name}.address;
in
{
  services.resolved = {
    enable = true;
    settings.Resolve = {
      DNS = [ config.homelab.nameServer ];
      Domains = [ config.homelab.domain ];
      LLMNR = "no";
    };
  };

  systemd.network.enable = true;
  # br-infra carries the Garage endpoint (Caddy binds to its IP)
  systemd.network.wait-online.extraArgs = [
    "--interface=br-lan"
    "--interface=br-infra"
  ];

  # Stable name for the NIC, whatever the PCI slot (Broadcom tg3)
  systemd.network.links."10-trunk" = {
    matchConfig.MACAddress = "e8:39:35:ee:20:1c";
    linkConfig.Name = config.homelab.host.interface;
  };

  systemd.network.netdevs =
    # One bridge per VLAN (lan included)
    lib.mapAttrs' (
      name: _:
      lib.nameValuePair "10-br-${name}" {
        netdevConfig = {
          Kind = "bridge";
          Name = "br-${name}";
        };
      }
    ) vlans
    # One VLAN interface per tagged VLAN, on the trunk
    // lib.mapAttrs' (
      name: vlan:
      lib.nameValuePair "20-vlan-${name}" {
        netdevConfig = {
          Kind = "vlan";
          Name = "vlan-${name}";
        };
        vlanConfig.Id = vlan.id;
      }
    ) taggedVlans;

  systemd.network.networks = {
    # trunk -> br-lan (untagged) + parent of the tagged VLANs
    "30-trunk" = {
      matchConfig.Name = config.homelab.host.interface;
      networkConfig = noIP;
      bridge = [ "br-lan" ];
      vlan = map (name: "vlan-${name}") (lib.attrNames taggedVlans);
    };

    # lan bridge: default route + DNS
    "50-br-lan" = {
      matchConfig.Name = "br-lan";
      networkConfig = noIP // {
        DNS = config.homelab.nameServer;
      };
      addresses = [ { Address = "${hostAddress "lan"}/24"; } ];
      routes = [
        {
          Gateway = config.homelab.host.gateway;
          Destination = "0.0.0.0/0";
          GatewayOnLink = true;
        }
      ];
    };
  }
  # VLAN interfaces -> their bridge
  // lib.mapAttrs' (
    name: _:
    lib.nameValuePair "40-vlan-${name}" {
      matchConfig.Name = "vlan-${name}";
      networkConfig = noIP // {
        Bridge = "br-${name}";
      };
    }
  ) taggedVlans
  # Tagged bridges: host IP only (no route, the default route stays on lan)
  // lib.mapAttrs' (
    name: vlan:
    lib.nameValuePair "50-br-${name}" {
      matchConfig.Name = "br-${name}";
      networkConfig = noIP // {
        DNS = "192.168.${toString vlan.id}.1";
      };
      addresses = [ { Address = "${hostAddress name}/24"; } ];
    }
  ) taggedVlans;

  # facter enables DHCP on the detected NIC (enp2s0): addressing is static here
  hardware.facter.detected.dhcp.enable = false;

  networking = {
    enableIPv6 = false;
    useDHCP = false;
    nameservers = [ config.homelab.nameServer ];
  };
}
