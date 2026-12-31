# Root on ZFS across all disks, with one boot partition per disk.
#
# s3-01: rendered from templates/disko/zfs-root-mirrored-esp, then changed by
# hand for the disk encryption (./disk-encryption.nix): everything under
# rpool/crypt is encrypted (root, /var/lib, /home), /nix and the Garage blocks
# are not (public / already encrypted by the clients).
# Hybrid boot: legacy BIOS (e.g. MicroServer N40L) and UEFI.
#
# Layout depends on the number of disks given in wwn-0x5000c500793393e0 wwn-0x5000c500c8683834 (space separated):
#   1 disk  -> single (no redundancy, tests only)
#   2-3     -> n-way mirror
#   >= 4    -> raidz2 (any 2 disks can fail)
#
# Every disk carries a BIOS boot partition + its own ESP (/boot0, /boot1…),
# and GRUB is installed on each disk, for BIOS (MBR) and UEFI (removable path),
# via boot.loader.grub.mirroredBoots: the machine still boots when any disk is
# dead. GRUB reads kernels from the vfat ESP, never from ZFS.
#
# Usage:
#   just nixos-apply-disko <MACHINE> zfs-root-mirrored-esp "<id1> <id2> [<id3> <id4>]"
#
# Required in machines/<MACHINE>/configuration.nix:
#   networking.hostId = "xxxxxxxx"; # 8 hex chars, unique per machine
{
  config,
  lib,
  ...
}:
let
  # Passphrase given to disko by clan during the install only (neededFor =
  # "partitioning", /run/partitioning-secrets); the dataset then asks for it
  # (keylocation=prompt), Clevis + Tang answers at boot.
  passphraseFile = config.clan.core.vars.generators.zfs-crypt.files.passphrase.path;

  diskIds = lib.filter (id: id != "") (
    lib.splitString " " "wwn-0x5000c500793393e0 wwn-0x5000c500c8683834"
  );
  nbDisks = builtins.length diskIds;

  poolMode =
    if nbDisks == 1 then
      ""
    else if nbDisks <= 3 then
      "mirror"
    else
      "raidz2";

  espMountpoint = i: "/boot${toString i}";

  # disko only runs `udevadm settle` after creating the partitions: on slow
  # machines (MicroServer N40L) the /dev/disk/by-partlabel links appear after
  # it returns and mkfs fails with "No such file or directory". Wait for them.
  waitForPartlabel = label: ''
    for _ in $(seq 60); do
      [ -e "/dev/disk/by-partlabel/${label}" ] && break
      udevadm settle --timeout 5 || true
      sleep 1
    done
    test -e "/dev/disk/by-partlabel/${label}"
  '';

  mkDisk = i: diskId: {
    name = "disk${toString i}";
    value = {
      type = "disk";
      device = "/dev/disk/by-id/${diskId}";
      content = {
        type = "gpt";
        partitions = {
          # GRUB core image for legacy BIOS boot
          bios = {
            size = "1M";
            type = "EF02";
            priority = 1;
          };
          ESP = {
            type = "EF00";
            priority = 2;
            # Each generation copies its kernel + initrd on every ESP
            size = "1G";
            content = {
              type = "filesystem";
              preCreateHook = waitForPartlabel "disk-disk${toString i}-ESP";
              format = "vfat";
              mountpoint = espMountpoint i;
              mountOptions = [
                "umask=0077"
                "nofail" # boot even if this disk is missing
              ];
            };
          };
          zfs = {
            size = "100%";
            content = {
              type = "zfs";
              preCreateHook = waitForPartlabel "disk-disk${toString i}-zfs";
              pool = "rpool";
            };
          };
        };
      };
    };
  };
in
{
  assertions = [
    {
      assertion = nbDisks >= 1;
      message = "zfs-root-mirrored-esp: no disk id given";
    }
  ];

  boot.supportedFilesystems = [ "zfs" ];

  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true; # no NVRAM entry needed, survives disk swap
    configurationLimit = 10; # keep the ESPs from filling up
    # disko adds every EF02 disk to grub.devices (= an extra entry reading
    # /boot on ZFS): disable it, mirroredBoots below covers all disks.
    devices = lib.mkForce [ ];
    mirroredBoots = lib.imap0 (i: diskId: {
      devices = [ "/dev/disk/by-id/${diskId}" ]; # BIOS: GRUB in this disk's MBR
      path = espMountpoint i;
    }) diskIds;
  };

  # Monthly scrub (detects silent corruption), weekly TRIM
  services.zfs.autoScrub.enable = true;
  services.zfs.trim.enable = true;

  disko.devices = {
    disk = builtins.listToAttrs (lib.imap0 mkDisk diskIds);

    zpool.rpool = {
      type = "zpool";
      mode = poolMode;
      options = {
        ashift = "12";
        autotrim = "on";
      };
      rootFsOptions = {
        compression = "lz4"; # cheap on weak CPUs (N40L), zstd if CPU allows
        acltype = "posixacl";
        xattr = "sa";
        atime = "off";
        mountpoint = "none";
        canmount = "off";
        "com.sun:auto-snapshot" = "false";
      };

      datasets = {
        # System: rebuilt from git, public, no backup needed
        "local" = {
          type = "zfs_fs";
          options.mountpoint = "none";
        };
        "local/nix" = {
          type = "zfs_fs";
          mountpoint = "/nix";
          options.mountpoint = "legacy";
        };

        # Encryption root: one key for everything below, unlocked in the
        # initrd before / is mounted (machine age key, Garage metadata,
        # TLS key, SSH host keys, logs)
        "crypt" = {
          type = "zfs_fs";
          options = {
            mountpoint = "none";
            encryption = "aes-256-gcm";
            keyformat = "passphrase";
            keylocation = "file://${passphraseFile}";
          };
          postCreateHook = "zfs set keylocation=prompt rpool/crypt";
        };
        "crypt/root" = {
          type = "zfs_fs";
          mountpoint = "/";
          options.mountpoint = "legacy";
        };
        "crypt/var-lib" = {
          type = "zfs_fs";
          mountpoint = "/var/lib";
          options.mountpoint = "legacy";
        };
        "crypt/home" = {
          type = "zfs_fs";
          mountpoint = "/home";
          options.mountpoint = "legacy";
        };

        # Garage blocks, not encrypted: the clients encrypt their data (restic),
        # and the N40L has no AES-NI (~25 MB/s with ZFS encryption).
        # docs/features/garage.md
        "garage-data" = {
          type = "zfs_fs";
          mountpoint = "/var/lib/garage/data";
          options.mountpoint = "legacy";
        };

        # Never fill the pool to 100 % (ZFS becomes unusable): delete this
        # dataset's reservation to recover space in an emergency.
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
