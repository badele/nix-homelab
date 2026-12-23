{
  config,
  lib,
  allocateIPv4AddressesForServices,
  ...
}:
let
  toNetworkdAddr =
    { address, prefixLength, ... }:
    { Address = "${address}/${toString prefixLength}"; };

  noIP = {
    DHCP = "no";
    LinkLocalAddressing = "no";
    IPv6AcceptRA = false;
  };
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
  systemd.network.wait-online = {
    # Wait for br-infra specifically — it carries all secondary service IPs.
    # anyInterface would trigger on br-lan before br-infra's addresses are assigned,
    # which causes Caddy to fail binding to 192.168.244.x secondary IPs.
    extraArgs = [ "--interface=br-infra" ];
    ignoredInterfaces = [ "wifi" ];
  };

  # -------------------------------------------------------------------------
  # Netdevs — création des interfaces virtuelles
  # -------------------------------------------------------------------------
  systemd.network.netdevs = {
    # Bridges
    "10-br-lan" = {
      netdevConfig = {
        Kind = "bridge";
        Name = "br-lan";
      };
    };
    "10-br-mgmt" = {
      netdevConfig = {
        Kind = "bridge";
        Name = "br-mgmt";
      };
    };
    "10-br-dmz" = {
      netdevConfig = {
        Kind = "bridge";
        Name = "br-dmz";
      };
    };
    "10-br-infra" = {
      netdevConfig = {
        Kind = "bridge";
        Name = "br-infra";
      };
    };
    "10-br-iot" = {
      netdevConfig = {
        Kind = "bridge";
        Name = "br-iot";
      };
    };

    # VLANs (sur trunk)
    "20-vlan-mgmt" = {
      netdevConfig = {
        Kind = "vlan";
        Name = "vlan-${config.homelab.vlans.mgmt.name}";
      };
      vlanConfig.Id = config.homelab.vlans.mgmt.id;
    };
    "20-vlan-dmz" = {
      netdevConfig = {
        Kind = "vlan";
        Name = "vlan-${config.homelab.vlans.dmz.name}";
      };
      vlanConfig.Id = config.homelab.vlans.dmz.id;
    };
    "20-vlan-infra" = {
      netdevConfig = {
        Kind = "vlan";
        Name = "vlan-${config.homelab.vlans.infra.name}";
      };
      vlanConfig.Id = config.homelab.vlans.infra.id;
    };
    "20-vlan-iot" = {
      netdevConfig = {
        Kind = "vlan";
        Name = "vlan-${config.homelab.vlans.iot.name}";
      };
      vlanConfig.Id = config.homelab.vlans.iot.id;
    };
  };

  # -------------------------------------------------------------------------
  # Networks — configuration des interfaces
  # -------------------------------------------------------------------------
  systemd.network.networks = {
    # trunk → membre de br-lan (trafic non-tagué) + parent des VLANs (trafic tagué)
    "30-trunk" = {
      matchConfig.Name = config.homelab.host.interface;
      networkConfig = noIP;
      bridge = [ "br-lan" ];
      vlan = [
        "vlan-${config.homelab.vlans.mgmt.name}"
        "vlan-${config.homelab.vlans.dmz.name}"
        "vlan-${config.homelab.vlans.infra.name}"
        "vlan-${config.homelab.vlans.iot.name}"
      ];
    };

    # VLANs → esclaves de leurs bridges respectifs
    "40-vlan-mgmt" = {
      matchConfig.Name = "vlan-${config.homelab.vlans.mgmt.name}";
      networkConfig = noIP // { Bridge = "br-mgmt"; };
    };
    "40-vlan-dmz" = {
      matchConfig.Name = "vlan-${config.homelab.vlans.dmz.name}";
      networkConfig = noIP // { Bridge = "br-dmz"; };
    };
    "40-vlan-infra" = {
      matchConfig.Name = "vlan-${config.homelab.vlans.infra.name}";
      networkConfig = noIP // { Bridge = "br-infra"; };
    };
    "40-vlan-iot" = {
      matchConfig.Name = "vlan-${config.homelab.vlans.iot.name}";
      networkConfig = noIP // { Bridge = "br-iot"; };
    };

    # Bridges → IPs + DNS per-interface
    "50-br-lan" = {
      matchConfig.Name = "br-lan";
      networkConfig = noIP // { DNS = config.homelab.nameServer; };
      addresses = [ { Address = "${config.homelab.host.addresses.lan.address}/24"; } ];
      routes = [
        {
          Gateway = config.homelab.host.gateway;
          Destination = "0.0.0.0/0";
          GatewayOnLink = true;
        }
      ];
    };

    "50-br-mgmt" = {
      matchConfig.Name = "br-mgmt";
      networkConfig = noIP // { DNS = "192.168.${toString config.homelab.vlans.mgmt.id}.1"; };
      addresses = [ { Address = "${config.homelab.host.addresses.mgmt.address}/24"; } ];
    };

    "50-br-dmz" = {
      matchConfig.Name = "br-dmz";
      networkConfig = noIP // { DNS = "192.168.${toString config.homelab.vlans.dmz.id}.1"; };
      addresses = [ { Address = "${config.homelab.host.addresses.dmz.address}/24"; } ];
    };

    "50-br-infra" = {
      matchConfig.Name = "br-infra";
      networkConfig = noIP // { DNS = "192.168.${toString config.homelab.vlans.infra.id}.1"; };
      addresses =
        [ { Address = "${config.homelab.host.addresses.infra.address}/24"; } ]
        ++ map toNetworkdAddr (
          allocateIPv4AddressesForServices "infra" [
            "homepage-dashboard"
            "gatus"
            "grafana"
            "victoriametrics"
            "ollama"
            "open-webui"
          ]
        );
    };

    "50-br-iot" = {
      matchConfig.Name = "br-iot";
      networkConfig = noIP // { DNS = "192.168.${toString config.homelab.vlans.iot.id}.1"; };
      addresses = [ { Address = "${config.homelab.host.addresses.iot.address}/24"; } ];
    };
  };

  # -------------------------------------------------------------------------
  # Link files — renommage interfaces (udev, indépendant de networkd)
  # -------------------------------------------------------------------------
  # udevadm info /sys/class/net/<INTERFACE-NAME> | grep ID_PATH
  systemd.network.links."10-trunk" = {
    matchConfig = {
      Path = "pci-0000:00:14.0-usb-0:1:1.0";
      Driver = "r8152";
    };
    linkConfig.Name = config.homelab.host.interface;
  };

  systemd.network.links."11-wifi" = {
    matchConfig = {
      Path = "pci-0000:00:14.3";
      Driver = "iwlwifi";
    };
    linkConfig.Name = "wifi";
  };

  # -------------------------------------------------------------------------
  # Scripted networking — uniquement ce qui ne peut pas être géré par networkd
  # -------------------------------------------------------------------------
  networking = {
    enableIPv6 = false;
    useDHCP = false;

    # NetworkManager doit ignorer toutes ces interfaces (gérées par networkd)
    networkmanager.unmanaged = [
      "interface-name:${config.homelab.host.interface}"
      "interface-name:wifi"
      "interface-name:vlan-${config.homelab.vlans.mgmt.name}"
      "interface-name:vlan-${config.homelab.vlans.dmz.name}"
      "interface-name:vlan-${config.homelab.vlans.infra.name}"
      "interface-name:vlan-${config.homelab.vlans.iot.name}"
      "interface-name:br-lan"
      "interface-name:br-mgmt"
      "interface-name:br-dmz"
      "interface-name:br-infra"
      "interface-name:br-iot"
    ];

    nameservers = [ config.homelab.nameServer ];
  };
}
