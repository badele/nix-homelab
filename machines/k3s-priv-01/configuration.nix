{
  lib,
  config,
  modulesPath,
  ...
}:

# k3s-priv-01 — private k3s cluster (single node), VM on pve-01
#
# - VM created by OpenTofu: infra/tofu/proxmox/vms.tf (id 101, 4 vCPU,
#   10 GiB RAM, 100 GiB disk). Virtual hardware comes from there: no facter.json,
#   the qemu-guest profile loads the virtio drivers.
# - Disk: scsi0, root on ZFS (./disko.nix, template zfs-k3s-node): the PVCs
#   to back up are ZFS LocalPV datasets under rpool/k3s (snapshots for
#   VolSync). ZFS on ZFS (the host stores the disk on local-zfs-enc,
#   encrypted): ARC capped to 1 GiB.
# - Network: one NIC in INFRA, 192.168.244.48 (./networking.nix). The other
#   VLANs reach it through the router (LAN → 443, admin → 22/6443).
# - Emergency access without the VM network: Proxmox console
#   (`qm terminal 101` on pve-01, serial console).
# - Role: k3s server (feature k3s, docs/features/k3s.md), apps deployed by
#   Flux (kubernetes/, docs/FLUX.md). See INFRA.md.

let
  # Sources allowed to open SSH (the admin workstation, INFRA.md « Network plan »).
  # badxps still has an address in INFRA (.244.224) and uses it to reach
  # 192.168.244.0/24: keep it until its extra bridges are removed.
  adminSources = [
    "192.168.254.224" # badxps, LAN (target)
    "192.168.244.224" # badxps, INFRA (temporary)
  ];
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ./disko.nix
    ./networking.nix
  ];

  homelab = {
    nameServer = "192.168.244.32"; # blocky on s3-01, same VLAN
    host = {
      hostname = "k3s-priv-01";
      description = "Private k3s cluster (VM on pve-01)";
      interface = "infra"; # renamed by MAC in ./networking.nix
      address = "192.168.244.48";
      gateway = "192.168.244.254";
      addresses.infra = {
        interface = "infra";
        address = "192.168.244.48";
        prefixLength = 24;
      };
      defaultAddressRef = "infra";
      managementAddressRef = "infra";

      nproc = 4;
    };

    features = {
      homelab-summary.enable = true;

      # Private cluster (INFRA.md « Public and private clusters »)
      k3s = {
        enable = true;
        zfsStorage.enable = true;
        # Plan of the cluster networks: 10.42/10.43 private, 10.52/10.53 public
        clusterCidr = "10.42.0.0/16";
        serviceCidr = "10.43.0.0/16";
        clusterDns = "10.43.0.10";
        apiAllowedSources = adminSources;
        # Applications: clients (LAN), infra services, admin workstation
        ingressAllowedSources = [
          "192.168.254.0/24" # LAN
          "192.168.244.0/24" # INFRA
        ];
        # Private destinations of the pods: DNS (the default of the option)
        # and Garage on s3-01 (VolSync restic movers, backup-private bucket)
        podEgress.allowed =
          map
            (protocol: {
              address = config.homelab.nameServer;
              port = 53;
              inherit protocol;
            })
            [
              "udp"
              "tcp"
            ]
          ++ [
            {
              address = "192.168.244.32";
              port = 443;
            }
          ];

        # GitOps: Flux applies kubernetes/clusters/private of this repository
        flux = {
          enable = true;
          url = "https://github.com/badele/nix-homelab";
          branch = "main";
          path = "./kubernetes/clusters/private";
        };

        # Apps deployed by Flux (kubernetes/apps/): DNS and menu entries.
        # HTTPS: wildcard certificate of the cluster (cert-manager, docs/FLUX.md).
        apps.it-tools = {
          displayName = "IT Tools";
          category = "Essentials";
          icon = "sh-it-tools";
          description = "Handy online tools for developers";
          publish.dns = [ "private" ];
          publish.menu = [ "private" ];
        };
        # Formerly on constellation (NixOS recipe, podman)
        apps.grist = {
          displayName = "grist";
          category = "Essentials";
          icon = "sh-grist";
          description = "Next generation of spreadsheets";
          publish.dns = [ "private" ];
          publish.menu = [ "private" ];
        };
        # DVinyl (kubernetes/features/dvinyl, instance dvinyl-01)
        apps.mediatheque = {
          displayName = "DVinyl";
          category = "Essentials";
          icon = "sh-dvinyl";
          description = "Catalog of physical collections (vinyls, CDs, books, games)";
          publish.dns = [ "private" ];
          publish.menu = [ "private" ];
        };
      };
    };
  };

  # No facter.json (virtual hardware described in vms.tf)
  nixpkgs.hostPlatform = "x86_64-linux";

  # Proxmox: shutdown/IP reporting through the guest agent (enabled in vms.tf)
  services.qemuGuest.enable = true;

  # Serial console for `qm terminal 101` (serial_device in vms.tf), and the
  # screen for the web console
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200"
  ];

  # ZFS: unique per machine (generated once, never change it)
  networking.hostId = "dcc17873";

  # SSH only from the admin sources, not from the whole INFRA VLAN (pods,
  # other hosts)
  services.openssh.openFirewall = false;
  networking.firewall = {
    extraCommands = lib.mkIf (!config.networking.nftables.enable) (
      lib.concatMapStringsSep "\n" (
        src: "iptables -w -A nixos-fw -p tcp --dport 22 -s ${src} -j nixos-fw-accept"
      ) adminSources
    );
    extraInputRules = lib.mkIf config.networking.nftables.enable (
      lib.concatMapStringsSep "\n" (src: "ip saddr ${src} tcp dport 22 accept") adminSources
    );
  };
}
