{
  config,
  lib,
  ...
}:

# s3-01 — S3 storage (Garage): backups + test buckets (HP ProLiant MicroServer N40L, Gen7)
#
# - AMD Turion II Neo N40L (2 cores, 1.5 GHz), 8 GiB RAM, legacy BIOS only
# - 2 × 2 TB (ST2000DM001 bay 1, ST2000DM008 bay 3) in a ZFS mirror,
#   root on ZFS, GRUB on both disks (see ./disko.nix,
#   template templates/disko/zfs-root-mirrored-esp)
# - Network: trunk + bridges lan/mgmt/infra, host IP 192.168.<vlan>.32
#   (see ./networking.nix)
# - Role: Garage S3 (backups of the k3s clusters) + rclone offsite, and the
#   private DNS (blocky, moved from constellation; dns-01 will be the second
#   instance). No application workload, no k3s. See INFRA.md.

let
  suffix = "32";

  # 192.168.<vlan-id>.32 on its bridge br-<vlan>. Only these VLANs exist on
  # the host (see ./networking.nix): no dmz/iot on the backup machine.
  # lan: bootstrap + default route, to drop once mgmt/infra are routed.
  vlanIds = {
    lan = 254;
    mgmt = 240;
    infra = 244;
  };
in
{
  imports = [
    ./networking.nix
    ./disk-encryption.nix
  ];

  homelab = {
    nameServer = "192.168.244.${suffix}"; # its own blocky (below)
    host = {
      hostname = "s3-01";
      description = "Backup server (Garage S3)";
      interface = "trunk"; # Broadcom tg3, renamed in ./networking.nix
      address = "192.168.244.${suffix}";
      gateway = "192.168.254.254";
      addresses = lib.mapAttrs (name: id: {
        interface = "br-${name}";
        address = "192.168.${toString id}.${suffix}";
        prefixLength = 24;
      }) vlanIds;
      defaultAddressRef = "infra";
      managementAddressRef = "mgmt";

      nproc = 2;
    };

    features = {
      homelab-summary.enable = true;

      # Private DNS of the homelab: names of every machine (collect.dns) and
      # ad blocking, on lan/mgmt/infra (DMZ and IoT use the router). Answers
      # on the host IPs 192.168.<vlan>.32: a 2nd instance (dns-01) will get
      # its own, both given by the DHCP (never a shared IP).
      blocky = {
        enable = true;
        openFirewall = true;
        enableMetrics = true;
        listenInterfaces = [
          "br-lan"
          "br-mgmt"
          "br-infra"
        ];
        settings.upstreams.groups.default = lib.mkForce [
          "185.222.222.222" # dns.sb
          "45.11.45.11" # dns.sb
          "dot.sb" # dns.sb
          "https://dns.sb/dns-query" # dns.sb
          "1.1.1.1" # Cloudflare
          "1.0.0.1" # Cloudflare
          "94.247.43.254" # ns8.he.de
          "91.190.185.43" # ns8.fr
          "194.36.144.87" # ns29.de
          "195.10.195.195" # ns31.de
        ];
        dnsTargetAddress = "192.168.244.${suffix}";
        serviceDomain = "stop-pub.${config.homelab.domain}";
        publish.dns = [ "private" ];
        collect.dns = [ "private" ];
      };

      # TLS for the S3 endpoint (ACME DNS-01, shared "private" token)
      caddy.enable = true;
      caddy.tokenScope = "private";

      garage = {
        enable = true;
        openFirewall = true;
        listenInterfaces = [ "br-infra" ];
        publish.dns = [ "private" ];
        dnsTargetAddress = "192.168.244.${suffix}";
        # 2 TB mirror minus the 10G ZFS reservation and some headroom
        capacity = "1.6T";
        buckets = {
          backup-private.readWrite = [ "k3s-private" ];
          backup-public.readWrite = [ "k3s-public" ];
        };
      };
    };
  };

  # ZFS: unique per machine (generated once, never change it)
  networking.hostId = "7bed59d3";

  # 8 GiB RAM: cap the ZFS ARC to 3 GiB, leave room for Garage
  boot.kernelParams = [ "zfs.zfs_arc_max=${toString (3 * 1024 * 1024 * 1024)}" ];
}
