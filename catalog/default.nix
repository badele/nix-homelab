# Catalog of the homelab components that are not NixOS features: bare-metal
# (Proxmox VE), devshell tools (OpenTofu) and Kubernetes components installed by
# Nix (Flux). Same schema as homelab.features.<x>.appInfos, validated by the
# module system, read by scripts/get_app_list.py (just doc-update).
#
# Versions come from where they live, never typed twice:
# - Nix packages: pkgs.<x>.version (follows flake.lock);
# - Proxmox VE: infra/proxmox/versions.json (version of the installed ISO).
# Kubernetes applications deployed by Flux are not here: their metadata are
# annotations of their HelmRelease (homelab/*), read by the same script.
{ lib, pkgs }:
let
  helpers = import ../modules/nixos/homelab/helpers.nix { inherit lib; };
  proxmoxVersions = lib.importJSON ../infra/proxmox/versions.json;

  entries = {
    proxmox-ve = {
      category = "Core Services";
      displayName = "Proxmox VE";
      platform = "bare-metal";
      icon = "proxmox";
      description = "Hypervisor of the homelab: VMs (k3s, gpu) and LXC";
      url = "https://www.proxmox.com/en/proxmox-virtual-environment";
      pinnedVersion = proxmoxVersions.proxmox_ve;
      serviceURL = "https://192.168.240.16:8006";
      source = "infra/proxmox";
    };

    opentofu = {
      category = "Core Services";
      displayName = "OpenTofu";
      platform = "nixos"; # devshell tool
      icon = "si-opentofu";
      description = "Creates the VMs on Proxmox (provider bpg/proxmox ${pkgs.terraform-providers.bpg_proxmox.version})";
      url = "https://opentofu.org";
      pinnedVersion = pkgs.opentofu.version;
      nixpkgsVersion = pkgs.opentofu.version;
      source = "infra/tofu";
    };

    flux = {
      category = "Core Services";
      displayName = "Flux";
      platform = "k8s";
      icon = "si-flux";
      description = "GitOps: each k3s cluster applies its folder of kubernetes/clusters (installed by the k3s feature)";
      url = "https://fluxcd.io";
      pinnedVersion = pkgs.fluxcd.version;
      nixpkgsVersion = pkgs.fluxcd.version;
      source = "kubernetes";
    };
  };

  evaluated = lib.evalModules {
    modules = [
      {
        options.entries = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule { options = helpers.appInfosOptions; });
        };
        config.entries = entries;
      }
    ];
  };
in
# Same shape as homelab.features: { <name> = { enable; appInfos; }; }
lib.mapAttrs (_: appInfos: {
  enable = true;
  inherit appInfos;
}) evaluated.config.entries
