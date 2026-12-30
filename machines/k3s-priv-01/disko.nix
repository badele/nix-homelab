# Single disk k3s node, root on ZFS: Proxmox VM, Hetzner Cloud, bare metal.
# Hybrid boot (BIOS boot partition + ESP): legacy BIOS and UEFI.
#
#   local/root, local/nix   NixOS, rebuilt from git
#   local/k3s-storage       local-path PVCs (/var/lib/rancher/k3s/storage),
#                           data not backed up (caches, scratch)
#   k3s                     parent of the ZFS LocalPV PVCs (StorageClass zfs,
#                           poolname rpool/k3s): snapshots, VolSync backups
#   reserved                10G, delete it if the pool is ever full
#
# Usage:
#   just nixos-apply-disko <MACHINE> zfs-k3s-node <disk id>
#
# Required in machines/<MACHINE>/configuration.nix:
#   networking.hostId = "xxxxxxxx"; # 8 hex chars, unique per machine
#   homelab.features.k3s.zfsStorage.enable = true;
{
  ...
}:
let
  diskId = "scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
in
{
  boot.supportedFilesystems = [ "zfs" ];

  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true; # no NVRAM entry needed
    configurationLimit = 10; # keep the ESP from filling up
  };

  # Monthly scrub (detects silent corruption), weekly TRIM
  services.zfs.autoScrub.enable = true;
  services.zfs.trim.enable = true;

  disko.devices = {
    disk.main = {
      type = "disk";
      device = "/dev/disk/by-id/${diskId}";
      content = {
        type = "gpt";
        partitions = {
          # GRUB core image for legacy BIOS boot (disko adds the disk to grub.devices)
          bios = {
            size = "1M";
            type = "EF02";
            priority = 1;
          };
          ESP = {
            type = "EF00";
            size = "1G";
            priority = 2;
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          zfs = {
            size = "100%";
            content = {
              type = "zfs";
              pool = "rpool";
            };
          };
        };
      };
    };

    zpool.rpool = {
      type = "zpool";
      options = {
        ashift = "12";
        autotrim = "on";
      };
      rootFsOptions = {
        compression = "lz4";
        acltype = "posixacl";
        xattr = "sa";
        atime = "off";
        mountpoint = "none";
        canmount = "off";
        "com.sun:auto-snapshot" = "false";
      };

      datasets = {
        "local" = {
          type = "zfs_fs";
          options.mountpoint = "none";
        };
        "local/root" = {
          type = "zfs_fs";
          mountpoint = "/";
          options.mountpoint = "legacy";
        };
        "local/nix" = {
          type = "zfs_fs";
          mountpoint = "/nix";
          options.mountpoint = "legacy";
        };
        # k3s refuses to start without this mount (feature k3s, RequiresMountsFor)
        "local/k3s-storage" = {
          type = "zfs_fs";
          mountpoint = "/var/lib/rancher/k3s/storage";
          options.mountpoint = "legacy";
        };

        # ZFS LocalPV creates one dataset per PVC below it, and mounts them itself
        "k3s" = {
          type = "zfs_fs";
          options = {
            mountpoint = "none";
            canmount = "off";
          };
        };

        # Never fill the pool to 100 % (ZFS becomes unusable)
        "reserved" = {
          type = "zfs_fs";
          options = {
            mountpoint = "none";
            refreservation = "10G";
          };
        };
      };
    };
  };
}
