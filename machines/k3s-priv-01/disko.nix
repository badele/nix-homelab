{
  ...
}:
let
  diskId = "scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
in
{
  boot.loader.grub = {
    efiInstallAsRemovable = true;
    efiSupport = true;
  };

  disko.devices = {
    disk = {
      "main" = {
        name = "main-${diskId}";
        device = "/dev/disk/by-id/${diskId}";
        type = "disk";
        content = {
          type = "gpt";
          partitions = {
            "boot" = {
              size = "1M";
              type = "EF02"; # for grub MBR
              priority = 1;
            };
            "ESP" = {
              type = "EF00";
              size = "512M";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            #"swap" = {
            #  size = "8G"; # adjust
            #  content = {
            #    type = "swap";
            #    discardPolicy = "both";
            #  };
            #};
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                extraArgs = [
                  "--force"
                  "--label root"
                ];
                subvolumes = {
                  "@root" = {
                    mountpoint = "/";
                    # Compression is a filesystem-wide option set by the first mount
                    # (/): it must be here, the options of the other subvolumes are
                    # ignored. zstd:1 = fast, already most of the gain.
                    mountOptions = [ "compress=zstd:1" ];
                  };
                  "@nix" = {
                    mountpoint = "/nix";
                    mountOptions = [
                      "compress=zstd:1"
                      "noatime"
                    ];
                  };
                  "@home" = {
                    mountpoint = "/home";
                    mountOptions = [ "compress=zstd:1" ];
                  };
                  # k3s: application data (local-path PVCs) in its own
                  # subvolume, so it can be snapshotted alone and backed up
                  # from a consistent snapshot (restic on the node). The
                  # cluster state and the images stay in @root: Flux recreates
                  # the objects, images are downloaded again.
                  "@k3s-storage" = {
                    mountpoint = "/var/lib/rancher/k3s/storage";
                    mountOptions = [
                      "compress=zstd:1"
                      "noatime"
                    ];
                  };
                };
              };
            };
          };
        };
      };
    };
  };

  # Automatic local snapshots
  # use btrbk, is a backup tool for btrfs subvolumes. It can create snapshots of subvolumes and manage their retention.
  # btrbk -c btrbk -c /etc/btrbk/home.conf
  # https://digint.ch/btrbk/doc/readme.html
  # systemctl start btrbk-<instance>
  services.btrbk = {
    instances."home" = {
      onCalendar = "0/6:00";
      settings = {
        subvolume = "/home";
        snapshot_dir = "/home";
        snapshot_preserve = "3d 2w";
        snapshot_preserve_min = "12h";
      };
    };
  };
}
