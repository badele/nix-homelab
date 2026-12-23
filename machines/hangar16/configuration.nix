{
  config,
  lib,
  pkgs,
  self,
  allocateIPForService,
  ...
}:
# Network configuration is in ./networking.nix

# The Host configuration use the tag
# See the machines/flake-module.nix for the tag definition and usage
# in the clan-core module

let
  suffix = "16";
  internetMachine = self.clan.inventory.instances.internet.roles.default.machines.hangar16;
  # Clan inventory may expose machine settings directly or through imported fragments.
  targetHost =
    if internetMachine.settings ? host then
      internetMachine.settings.host
    else
      (builtins.head (builtins.head internetMachine.settings.imports).imports).host;
in
{
  imports = [ ./networking.nix ];

  programs.zsh.enable = true;

  # Make userconf options available to all Home Manager users on this host.
  home-manager.sharedModules = [
    ../../modules/home-manager/modules/userconf.nix
  ];

  homelab = {
    nameServer = "192.168.254.1";
    host = {
      hostname = "hangar16";
      description = "Virtualization server for the homelab";
      interface = "trunk";
      address = "192.168.244.${suffix}";
      gateway = "192.168.254.254";
      addresses = {
        lan = {
          interface = "br-lan";
          address = "192.168.254.${suffix}";
          prefixLength = 24;
        };
        mgmt = {
          interface = "br-mgmt";
          address = "192.168.240.${suffix}";
          prefixLength = 24;
        };
        infra = {
          interface = "br-infra";
          address = "192.168.244.${suffix}";
          prefixLength = 24;
        };
        dmz = {
          interface = "br-dmz";
          address = "192.168.32.${suffix}";
          prefixLength = 24;
        };
        iot = {
          interface = "br-iot";
          address = "192.168.40.${suffix}";
          prefixLength = 24;
        };
      };
      defaultAddressRef = "infra";
      managementAddressRef = "mgmt";

      nproc = 20;
    };

    features = {

      homelab-summary.enable = true;
      tailscale.enable = false;
      caddy.enable = true;

      ##########################################################################
      # Private homelab DNS server
      ##########################################################################
      blocky.enable = true;
      blocky.openFirewall = true;
      blocky.enableMetrics = true;
      blocky.listenInterfaces = lib.mkForce [
        "br-lan"
        "br-dmz"
      ];

      blocky.serviceDomain = "blocky.${config.homelab.domain}"; # blocky domain name
      blocky.dnsTargetAddress = lib.mkForce config.homelab.host.address; # blocky DNS server address
      blocky.publish.dns = [ "private" ]; # Register this service in the private DNS zone of the homelab
      blocky.collect.dns = [ "private" ]; # Add all private service on this blocky instance service

      open-webui.enable = true;
      open-webui.openFirewall = true;
      open-webui.listenInterfaces = lib.mkForce [ "br-infra" ];
      open-webui.serviceDomain = "openwebui.${config.homelab.domain}";
      open-webui.publish.dns = [ "private" ];
      open-webui.publish.menu = [ "private" ];
      open-webui.dnsTargetAddress = allocateIPForService "infra" "open-webui";

      ollama.enable = true;
      ollama.openFirewall = true;
      ollama.listenInterfaces = lib.mkForce [ "br-infra" ];
      ollama.serviceDomain = "ollama.${config.homelab.domain}";
      ollama.publish.dns = [ "private" ];
      ollama.publish.menu = [ "private" ];
      ollama.publish.victoriametrics = [ "private" ];
      ollama.dnsTargetAddress = allocateIPForService "infra" "ollama";
      ollama.loadModels = [
        "mistral:7b-instruct"
        "llama3.2:3b"
        "gemma4:e4b"
        "qwen3.5:4b-q4_K_M"
      ];
      ollama.syncModels = true;

      homepage-dashboard.enable = true;
      homepage-dashboard.openFirewall = true;
      homepage-dashboard.listenInterfaces = lib.mkForce [ "br-infra" ];
      homepage-dashboard.serviceDomain = "labrique-v2.${config.homelab.domain}";
      homepage-dashboard.publish.dns = [ "private" ];
      homepage-dashboard.dnsTargetAddress = allocateIPForService "infra" "homepage-dashboard";

      gatus.enable = true;
      gatus.openFirewall = true;
      gatus.listenInterfaces = lib.mkForce [ "br-infra" ];
      gatus.serviceDomain = "signalisations-v2.${config.homelab.domain}";
      gatus.publish.dns = [ "private" ];
      gatus.dnsTargetAddress = allocateIPForService "infra" "gatus";

      grafana.enable = true;
      grafana.openFirewall = true;
      grafana.listenInterfaces = lib.mkForce [ "br-infra" ];
      grafana.serviceDomain = "lampiotes-v2.${config.homelab.domain}";
      grafana.publish.dns = [ "private" ];
      grafana.dnsTargetAddress = allocateIPForService "infra" "grafana";

      victoriametrics.enable = true;
      victoriametrics.openFirewall = true;
      victoriametrics.listenInterfaces = lib.mkForce [ "br-infra" ];
      victoriametrics.serviceDomain = "sondes-v2.${config.homelab.domain}";
      victoriametrics.publish.dns = [ "private" ];
      victoriametrics.dnsTargetAddress = allocateIPForService "infra" "victoriametrics";

      # proxmox = {
      #   enable = true;
      #
      #   vms.hello-adm = {
      #     vmid = 100;
      #     memory = 1024;
      #     cores = 1;
      #     sockets = 1;
      #     onboot = false;
      #     # This smoke-test VM validates Proxmox networking and VM provisioning.
      #     net = [
      #       {
      #         model = "virtio";
      #         bridge = "br-adm";
      #         firewall = true;
      #       }
      #     ];
      #     scsi = [ { file = "local:8"; } ];
      #   };
      # };
    };

  };

  ##############################################################################
  # GPU — NVIDIA RTX 4050 Max-Q (Ada Lovelace) + Intel Iris Xe (PRIME Offload)
  ##############################################################################

  boot.blacklistedKernelModules = [ "nouveau" ];

  # Éteint l'écran de la console TTY après 5 min d'inactivité clavier.
  # Avec un driver DRM (i915), fbcon blank → DPMS off (rétroéclairage coupé).
  boot.kernelParams = [ "consoleblank=300" ];

  # Active le module NixOS NVIDIA même sans serveur X démarré
  services.xserver.videoDrivers = [ "nvidia" ];

  # Accès GPU depuis les conteneurs Podman/Docker (pour Ollama)
  hardware.nvidia-container-toolkit.enable = true;

  # ---------------------------------------------------------------------------
  # VERIFICATION — après nixos-rebuild switch sur hangar16 :
  #   lsmod | grep -E 'nvidia|nouveau'          # nvidia chargé, nouveau absent
  #   nvidia-smi                                 # doit montrer RTX 4050 Max-Q
  #   podman run --rm --device nvidia.com/gpu=all ubuntu:22.04 nvidia-smi
  # ---------------------------------------------------------------------------

  hardware.nvidia = {
    open = true; # Ada Lovelace (Turing+) supporte les open kernel modules
    modesetting.enable = true;
    powerManagement.enable = false;
    powerManagement.finegrained = false;
    nvidiaSettings = false;
    prime = {
      offload = {
        enable = true;
        enableOffloadCmd = true;
      };
      intelBusId = "PCI:0:2:0"; # 0000:00:02.0 — Intel Iris Xe (i915)
      nvidiaBusId = "PCI:1:0:0"; # 0000:01:00.0 — RTX 4050 Max-Q
    };
  };

  hardware.graphics.enable = true;

  ##############################################################################
  # badele User configuration
  ##############################################################################

  # Enable ZSH NixosConfiguration
  users.users.badele.shell = pkgs.zsh;

  home-manager.users.badele = {

    home.stateVersion = "26.05";

    # User packages
    home.packages = [
      pkgs.llmfit
    ];

    # Ollama CLI pointe vers le port interne (10000 + appId 410)
    home.sessionVariables = {
      OLLAMA_HOST = "http://127.0.0.1:10410";
    };

    # Pass flake inputs to home-manager modules
    _module.args.inputs = self.inputs;

    # home-manager imports
    imports = [
      self.inputs.stylix.homeModules.stylix

      ##########################################################################
      # Commons User configuration
      ##########################################################################
      ../../users/badele/base.nix
      ../../users/badele/term.nix

      ##########################################################################
      # Customize on this computer
      ##########################################################################

      # Base
      ../../modules/home-manager/base.nix

      # Security (GPG, SSH)
      ../../modules/home-manager/term/security/gpg.nix
      ../../modules/home-manager/term/security/pass.nix
      ../../modules/home-manager/term/security/ssh.nix

      # Desktop Apps
      # ../../home-manager/desktop/apps/cad.nix
      # ../../home-manager/desktop/apps/chess.nix
      # ../../home-manager/desktop/apps/graphics.nix
      # ../../home-manager/desktop/apps/vscode.nix

      # Multimedia
      # ../../home-manager/desktop/apps/spotify.nix

      # Web browser
      # ../../home-manager/desktop/apps/google-chrome.nix
      # ../../users/badele/modules/firefox.nix
    ];
  };

  clan.core.networking.targetHost = "root@${targetHost}";
  # clan.core.networking.buildHost = "badele@${buildHost}";
}
