{
  config,
  ...
}:

# k3s-priv-01 networking — a single virtio NIC on br-infra (VLAN 244), no VLAN
# inside the VM. The NIC is renamed by its fixed MAC, set in
# infra/tofu/proxmox/vms.tf (BC:24:11:<vm id>:<NIC index>).

let
  mac = "bc:24:11:00:65:00";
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
  systemd.network.wait-online.extraArgs = [ "--interface=infra" ];

  systemd.network.links."10-infra" = {
    matchConfig.MACAddress = mac;
    linkConfig.Name = "infra";
  };

  systemd.network.networks."50-infra" = {
    matchConfig.Name = "infra";
    networkConfig = {
      DHCP = "no";
      LinkLocalAddressing = "no";
      IPv6AcceptRA = false;
      DNS = config.homelab.nameServer;
    };
    addresses = [ { Address = "${config.homelab.host.address}/24"; } ];
    routes = [ { Gateway = config.homelab.host.gateway; } ];
  };

  networking = {
    enableIPv6 = false;
    useDHCP = false;
    nameservers = [ config.homelab.nameServer ];
  };
}
