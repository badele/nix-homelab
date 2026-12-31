{ inputs, ... }:
{
  perSystem =
    {
      inputs', # flake-parts provides this (perSystem)
      pkgs,
      system,
      ...
    }:
    let
      uefi_file = "${pkgs.OVMF.fd}/FV/OVMF.fd";

      convert2Tofu =
        provider:
        provider.override (prev: {
          homepage =
            builtins.replaceStrings
              [ "registry.terraform.io/providers" ]
              [
                "registry.opentofu.org"
              ]
              prev.homepage;
        });
    in
    {
      devShells.default = pkgs.mkShellNoCC {
        packages = with pkgs; [
          inputs'.clan-core.packages.clan-cli

          # Required by clan or used for debugging
          tor
          torsocks

          # Required by nix-homelab project
          borgbackup
          deno
          git
          hcloud
          home-manager
          just
          jq
          nix
          plantuml
          pre-commit
          nixfmt # pre-commit hook (just precommit-check)
          inputs'.nixpkgs-master.legacyPackages.termshot

          # Testing nix-homelab
          qemu
          qemu_kvm
          OVMF

          # Nix unentended installation
          nixos-anywhere

          # Credentials
          age
          gnupg
          pass
          pwgen
          sops
          ssh-to-age
          git-crypt

          # diagrams
          graphviz
          d2

          # Wireguard
          wireguard-tools
          openssl.bin

          # Openstack
          openstackclient

          # Proxmox nodes configuration (infra/proxmox/ansible)
          ansible

          # Terraform
          (opentofu.withPlugins (
            p:
            builtins.map convert2Tofu [
              p.hashicorp_external
              p.timohirt_hetznerdns
              p.hetznercloud_hcloud
              p.hashicorp_local
              p.hashicorp_null
              p.bpg_proxmox # infra/tofu/proxmox
            ]
          ))

          # Kubernetes (k3s clusters, docs/K3S-ACCESS.md). fluxcd comes from the
          # same nixpkgs as the Flux installed by the k3s feature: same version.
          kubectl
          fluxcd
          kubernetes-helm # scripts/k8s_render.py (just k8s-scan)
          trivy # security scans (just k8s-scan)
          kubescape # posture scans (just k8s-kubescape)
          renovate # just renovate-check (renovate.json5)
          restic # just k3s-backup-list (VolSync repositories in Garage)

          # Certificate
          step-cli

          # Documentation generator (scripts/get_app_list.py reads the HelmReleases)
          (python3.withPackages (p: [ p.pyyaml ]))

          # markdown web server
          inputs.gosect.packages.${system}.gosect
          go-grip
          #
        ];
        env.UEFI_FILE = uefi_file;
      };

      # Light shell for the pre-commit hooks (just precommit-ci, .github/workflows/pre-commit.yml):
      # only packages of the binary cache, no clan-cli, OpenTofu plugins or nixpkgs-master.
      devShells.ci = pkgs.mkShellNoCC {
        packages = with pkgs; [
          git
          just
          pre-commit
          nixfmt # hook nixfmt
          (python3.withPackages (p: [ p.pyyaml ])) # hook k8s-check
        ];
      };
    };
}
#
# { inputs, ... }:
# {
#   perSystem =
#     { system, ... }:
#     {
#       # Devshell for bootstrapping
#       # Acessible through 'nix develop' or 'nix-shell' (legacy)
#       devShells.default =
#         let
#           pkgs = inputs.nixpkgs.legacyPackages.${system};
#         in
#         import ../shell.nix { inherit pkgs system; };
#     };
# }
