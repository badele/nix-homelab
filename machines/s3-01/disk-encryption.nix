{
  config,
  lib,
  pkgs,
  ...
}:

# s3-01 disk encryption: rpool/crypt (see ./disko.nix) unlocked in the initrd
# by Clevis + Tang (Tang on the RB4011, infra VLAN), else by the passphrase
# given over SSH (just s3-unlock) or typed on the console.
#
# - zfs-crypt: the passphrase, given to disko by clan during the install only
#   (neededFor = "partitioning").
# - zfs-crypt-tang: the passphrase sealed against Tang (JWE), copied into the
#   initrd at each bootloader install. Sealed offline from the Tang
#   advertisement given at the prompt, checked against the thumbprints of the
#   router's Tang keys (key names of infra/network/rb4011/secrets.sops.yaml).
# - The initrd brings up the infra VLAN only (Tang is published on it), waits
#   for Tang (router slower to boot after a power cut), then imports the pool.
let
  tangUrl = "http://192.168.244.253:7654";

  # Tang may answer after the server boots: up to 10 min, then the passphrase
  tangAttempts = 60;
  tangDelay = 5; # seconds, plus the 5 s timeout of each attempt

  # Thumbprints of the Tang keys: the key names of the router's sops file
  # (kept in clear by sops), as the Proxmox role does
  tangThumbprints = lib.concatMap (
    line:
    let
      m = builtins.match "([A-Za-z0-9_-]+)\\.jwk:.*" line;
    in
    if m == null then [ ] else m
  ) (lib.splitString "\n" (builtins.readFile ../../infra/network/rb4011/secrets.sops.yaml));

  vlan = "infra";
  vlanIf = "vlan-${vlan}"; # same name as in ./networking.nix: stage 2 reuses it
  hostAddress = config.homelab.host.addresses.${vlan}.address;
in
{
  assertions = [
    {
      assertion = tangThumbprints != [ ];
      message = "s3-01: no Tang key name found in infra/network/rb4011/secrets.sops.yaml";
    }
  ];

  clan.core.vars.generators.zfs-crypt = {
    files.passphrase.neededFor = "partitioning";
    runtimeInputs = [ pkgs.xkcdpass ];
    # Words: typed on the console when Tang is down (fr keymap, see below)
    script = ''
      xkcdpass --numwords 6 --delimiter - | tr -d '\n' > "$out/passphrase"
    '';
  };

  clan.core.vars.generators.zfs-crypt-tang = {
    dependencies = [ "zfs-crypt" ];
    prompts.adv = {
      description = "Tang advertisement, from a host of the infra VLAN: ssh root@192.168.240.32 curl -s ${tangUrl}/adv";
      type = "multiline";
      persist = false;
    };
    files.jwe.neededFor = "activation";
    # A new Tang URL or new Tang keys seal the passphrase again
    validation = {
      inherit tangUrl;
      tangThumbprints = toString tangThumbprints; # validation takes no list
    };
    runtimeInputs = [
      pkgs.clevis
      pkgs.jose
    ];
    script = ''
      adv="$prompts/adv"
      advertised=$(jose fmt -j- -g payload -y -o- < "$adv" \
        | jose jwk use -i- -r -u verify -o- \
        | jose jwk thp -i- -a S256)
      known=""
      for thp in $advertised; do
        case " ${toString tangThumbprints} " in
          *" $thp "*) known="$thp" ;;
        esac
      done
      if [ -z "$known" ]; then
        echo "Tang advertises $advertised, none of them is a key of infra/network/rb4011/secrets.sops.yaml" >&2
        exit 1
      fi
      # adv given as a file: sealed offline, no trust question
      clevis encrypt tang "{\"url\":\"${tangUrl}\",\"adv\":\"$adv\"}" \
        < "$in/zfs-crypt/passphrase" > "$out/jwe"
    '';
  };

  # SSH host key of the initrd, not the system's one: the initrd sits in clear
  # on the ESPs. The public key is the known_hosts entry of `just s3-unlock`.
  clan.core.vars.generators.zfs-crypt-ssh = {
    files.ssh_host_ed25519_key.neededFor = "activation";
    files."ssh_host_ed25519_key.pub".secret = false;
    runtimeInputs = [ pkgs.openssh ];
    script = ''
      ssh-keygen -q -t ed25519 -N "" -C "s3-01-initrd" -f "$out/ssh_host_ed25519_key"
    '';
  };

  boot.initrd = {
    # systemd initrd: the only one since NixOS 26.11 (no option to set)

    # No screen on s3-01: when Tang is down, the passphrase is given over SSH
    # (just s3-unlock), on the infra VLAN, port 2222 (own host key). Root's
    # authorized keys of the system (clan sshd service) are used.
    network.ssh = {
      enable = true;
      port = 2222;
      hostKeys = [ config.clan.core.vars.generators.zfs-crypt-ssh.files.ssh_host_ed25519_key.path ];
    };

    clevis = {
      enable = true;
      useTang = true;
      devices."rpool/crypt".secretFile = config.clan.core.vars.generators.zfs-crypt-tang.files.jwe.path;
    };

    # NIC (Broadcom tg3, renamed "trunk" by the .link of ./networking.nix,
    # copied into the initrd) + the infra VLAN, with the host IP on it
    availableKernelModules = [
      "tg3"
      "8021q"
    ];
    # Stage 2 puts vlan-infra in br-infra: drop the initrd address first
    network.flushBeforeStage2 = true;
    systemd.network = {
      enable = true;
      wait-online.extraArgs = [ "--interface=${vlanIf}" ];
      netdevs."20-${vlanIf}" = {
        netdevConfig = {
          Kind = "vlan";
          Name = vlanIf;
        };
        vlanConfig.Id = config.homelab.vlans.${vlan}.id;
      };
      networks."30-trunk" = {
        matchConfig.Name = config.homelab.host.interface;
        networkConfig.LinkLocalAddressing = "no";
        vlan = [ vlanIf ];
      };
      networks."40-${vlanIf}" = {
        matchConfig.Name = vlanIf;
        networkConfig.LinkLocalAddressing = "no";
        address = [ "${hostAddress}/24" ];
      };
    };

    # Clevis tries Tang once: wait for it before the pool import
    systemd.services.wait-for-tang = {
      description = "Wait for Tang before unlocking rpool/crypt";
      wantedBy = [ "zfs-import-rpool.service" ];
      before = [ "zfs-import-rpool.service" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      unitConfig.DefaultDependencies = "no";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for _ in $(seq 1 ${toString tangAttempts}); do
          curl -fsS --max-time 5 -o /dev/null ${tangUrl}/adv && exit 0
          sleep ${toString tangDelay}
        done
        echo "Tang unreachable: just s3-unlock (SSH port 2222) gives the passphrase" >&2
      '';
    };
  };

  # fr keymap in the initrd too, for the passphrase prompt
  console.earlySetup = true;
}
