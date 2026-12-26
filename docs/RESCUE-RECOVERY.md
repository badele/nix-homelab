## Rescue Hetzner VPS

This section describes a rescue workflow for a Hetzner VPS.

### Partition analysis

To get the partition information of a NixOS machine installed with Clan, use the output of `lsblk` together with the partition configuration in `/machines/<MACHINE-NAME>/disko.nix`.

```bash
lsblk
```

```text
lsblk -f
NAME   FSTYPE FSVER LABEL UUID                                 FSAVAIL FSUSE% MOUNTPOINTS
loop0  ext2   1.0         77baa528-f6f9-46a5-9871-d0ef0f7cddae
sda
├─sda1
├─sda2 vfat   FAT32       2E25-AB55
└─sda3 ext4   1.0         171cec7a-1cb3-48b5-883a-2ebd344e4219   34.6G    48% /mnt
```

```bash
cat /machines/<MACHINE-NAME>/disko.nix
```

```nix
{
  disko.devices = {
    disk = {
      "main" = {
        # suffix is to prevent disk name collisions
        name = "main-${diskId}";
        type = "disk";
        device = deviceId;

        # Set the following in flake.nix for each machine:
        # device = <uuid>;
        content = {
          type = "gpt";
          partitions = {
            "boot" = {
              size = "1M";
              type = "EF02"; # for grub MBR
              priority = 1;
            };
            "ESP" = {
              size = "512M";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "nofail" ];
              };
            };
            "root" = {
              size = "100%";
              content = {
                type = "filesystem";
                format = "ext4";
                # format = "btrfs";
                # format = "bcachefs";
                mountpoint = "/";
              };
            };
          };
        };
      };
    };
  };
}
```

### Mounting the NixOS environment

Example of mounting a NixOS system from the Hetzner rescue environment.

```bash
mount /dev/sda3 /mnt

cd /mnt
mount -R /dev dev
mount -R /proc proc
mount -R /sys sys
mount /dev/sda2 boot
chroot ./ /nix/var/nix/profiles/system/activate
chroot ./ /run/current-system/sw/bin/bash
```

### Execute task without root access

```bash
ALLOWIP=<YOUR-PUBLIC-IP>
USER=badele
BIN=/run/current-system/sw/bin

cat <<EOF > /etc/systemd/system/TEMPORARY-ROOT-TASK.service
[Unit]
Description=TEMPORARY ROOT TASK
After=network-online.target firewall.service nftables.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${BIN}/sh -c '\
  OUT=/tmp/TEMPORARY-ROOT-TASK; \
  echo "starting" > "\$OUT"; \
  echo "root:MyTempPassword+123" | ${BIN}/chpasswd; \
  RC=\$?; \
  echo "[\$(${BIN}/date)] exit_code=\$RC" >> "\$OUT"; \
  ${BIN}/chmod 0644 "\$OUT"; \
  exit \$RC \
'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

/run/current-system/sw/bin/systemctl enable TEMPORARY-ROOT-TASK.service
/run/current-system/sw/bin/systemd-analyze verify /etc/systemd/system/TEMPORARY-ROOT-TASK.service
```

### Disable task

```bash
/run/current-system/sw/bin/systemctl disable TEMPORARY-ROOT-TASK.service
rm -f /etc/systemd/system/TEMPORARY-ROOT-TASK.service
```

### Clan emergency

```bash
clan vars show "<MACHINE-NAME>" emergency-access/password
```
