{
  clan-core,
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (config.homelab.host) nproc;
  buildCores = lib.min 4 nproc;
in
{
  imports = [
    self.nixosModules.homelab
    self.inputs.srvos.nixosModules.mixins-terminfo

    ./system/network.nix
    ./system/sshd.nix
    ./system/yubikey.nix
    ./virtualisation/podman.nix
  ];

  console.keyMap = "fr"; # French keyboard layout

  # Enable proprietary firmware
  hardware.enableRedistributableFirmware = true;

  # for detecting port scan with vector & reaction
  networking.firewall.logRefusedConnections = true;

  # Enable earlyoom to improve system responsiveness under low memory conditions
  services.earlyoom = {
    enable = true;
    enableNotifications = true;
    freeMemThreshold = 10; # kill when <10% RAM free
    freeSwapThreshold = 10; # kill when <10% zram free
  };

  # Nixpkgs configuration
  nixpkgs = {
    config = {
      allowUnfree = true; # Allow unfree packages system-wide
      allowUnfreePredicate = (_: true); # Allow all unfree packages
    };

    # Apply custom overlays globally for all machines
    overlays = [
      self.inputs.nur.overlays.default
    ]
    ++ (import ../../flakes/overlays/default.nix { inherit (self) inputs; });
  };

  nix = {
    # Garbage collection settings
    gc.automatic = true; # Enable automatic garbage collection
    gc.dates = "weekly"; # Run garbage collection weekly
    gc.options = "--delete-older-than 14d"; # Delete generations older than 14 days

    # Flake registry configuration
    # Add all flake inputs to registry / CMD: nix registry list
    registry = lib.mapAttrs (_: value: { flake = value; }) self.inputs;

    # Legacy nix path configuration
    # Add all flake inputs to legacy / CMD: echo $NIX_PATH | tr ":" "\n"
    nixPath = lib.mapAttrsToList (key: value: "${key}=${value.to.path}") config.nix.registry;

    # Nix package version
    package = lib.mkForce pkgs.nix; # Force use of nixpkgs nix package

    # Nix settings
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      warn-dirty = false; # Don't warn about dirty git repositories

      # Deduplicate identical files in the store (hard links), typically -20/30 %
      auto-optimise-store = true;
      # GC on the fly during builds: when free space < min-free, collect until max-free
      # (defaults 512 MiB / 3 GiB are too low for a 26.11 desktop closure of ~40 GiB)
      min-free = 10 * 1024 * 1024 * 1024;
      max-free = 30 * 1024 * 1024 * 1024;
    }
    # Limit build parallelism from homelab.host.nproc: max-jobs × cores ≈ nproc
    # (Nix default max-jobs=auto, cores=0 → up to nproc² threads, e.g. CUDA builds)
    // lib.optionalAttrs (nproc > 0) {
      cores = lib.mkDefault buildCores; # threads per derivation (NIX_BUILD_CORES)
      max-jobs = lib.mkDefault (lib.max 1 (nproc / buildCores)); # derivations in parallel
    };
  };

  # Fix terminal info for kitty to enable features like true color and ligatures
  # environment.systemPackages = with pkgs; [
  #   kitty.terminfo
  # ];
}
