{
  config,
  lib,
  allocateIPv4AddressesForServices,
  ...
}:
{
  services.resolved = {
    enable = true;
    settings.Resolve = {
      DNS = [ config.homelab.nameServer ];
      Domains = [ config.homelab.domain ];
      LLMNR = "no";
    };
  };

  # Per-interface DNS : chaque bridge résout via le gateway de son VLAN (192.168.x.1)
  # IP addresses toujours gérées par networking.* (scripted networking)
  systemd.network.enable = true;
  systemd.network.wait-online.enable = false; # ne pas bloquer le boot

  systemd.network.networks = lib.mapAttrs' (
    name: vlanCfg:
    lib.nameValuePair "50-br-${name}" {
      matchConfig.Name = "br-${name}";
      networkConfig = {
        DNS = "192.168.${toString vlanCfg.id}.1";
        DHCP = "no";
        LinkLocalAddressing = "no";
        IPv6AcceptRA = false;
        KeepConfiguration = "static"; # ne pas toucher les IPs posées par scripted networking
      };
    }
  ) config.homelab.vlans;

  # Rename network devices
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

  networking = {
    enableIPv6 = false;
    useDHCP = false;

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

    vlans = {
      # IPv6 hexa speak => bootable == fdca:5a00:b007:ab1e/64
      "vlan-${config.homelab.vlans.mgmt.name}" = {
        id = config.homelab.vlans.mgmt.id;
        interface = config.homelab.host.interface;
      };

      # IPv6 hexa speak => dead face == fdca:5a00:dead:face/64
      "vlan-${config.homelab.vlans.dmz.name}" = {
        id = config.homelab.vlans.dmz.id;
        interface = config.homelab.host.interface;
      };

      "vlan-${config.homelab.vlans.infra.name}" = {
        id = config.homelab.vlans.infra.id;
        interface = config.homelab.host.interface;
      };

      # IPv6 hexa speak => data feed == fdca:5a00:da7a:feed/64
      "vlan-${config.homelab.vlans.iot.name}" = {
        id = config.homelab.vlans.iot.id;
        interface = config.homelab.host.interface;
      };
    };

    bridges = {
      br-lan.interfaces = [ config.homelab.host.interface ];
      br-mgmt.interfaces = [ "vlan-${config.homelab.vlans.mgmt.name}" ];
      br-dmz.interfaces = [ "vlan-${config.homelab.vlans.dmz.name}" ];
      br-infra.interfaces = [ "vlan-${config.homelab.vlans.infra.name}" ];
      br-iot.interfaces = [ "vlan-${config.homelab.vlans.iot.name}" ];
    };

    interfaces = {
      "${config.homelab.host.interface}" = { };
      "vlan-${config.homelab.vlans.mgmt.name}" = { };
      "vlan-${config.homelab.vlans.dmz.name}" = { };
      "vlan-${config.homelab.vlans.infra.name}" = { };
      "vlan-${config.homelab.vlans.iot.name}" = { };

      br-lan.ipv4.addresses = [
        {
          address = config.homelab.host.addresses.lan.address;
          prefixLength = 24;
        }
      ];

      br-mgmt.ipv4.addresses = [
        {
          address = config.homelab.host.addresses.mgmt.address;
          prefixLength = 24;
        }
      ];

      br-dmz.ipv4.addresses = [
        {
          address = config.homelab.host.addresses.dmz.address;
          prefixLength = 24;
        }
      ];

      br-infra.ipv4.addresses = [
        {
          address = config.homelab.host.addresses.infra.address;
          prefixLength = 24;
        }
      ]
      ++ allocateIPv4AddressesForServices "infra" [
        "homepage-dashboard"
        "gatus"
        "grafana"
        "victoriametrics"
        "ollama"
        "open-webui"
      ];

      br-iot.ipv4.addresses = [
        {
          address = config.homelab.host.addresses.iot.address;
          prefixLength = 24;
        }
      ];
    };

    defaultGateway = {
      address = config.homelab.host.gateway;
      interface = "br-lan";
    };

    nameservers = [ config.homelab.nameServer ];
  };
}
