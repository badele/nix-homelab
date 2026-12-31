{
  config,
  lib,
  pkgs,
  mkFeatureOptions,
  mkServiceAliases,
  ...
}:
with lib;
with types;

# k3s: single-node Kubernetes server (one cluster per VM, see INFRA.md).
#
# - SQLite datastore, flannel CNI, Traefik ingress, klipper load balancer,
#   local-path storage, metrics-server: the k3s defaults.
# - Pinned minor version (package option): upgrade one minor at a time.
# - Network isolation (docs/features/k3s.md « Network isolation »):
#   - API 6443: only from apiAllowedSources (NixOS firewall);
#   - ingress 80/443: only from ingressAllowedSources (nftables, klipper
#     forwards these ports to Traefik with DNAT, the INPUT firewall never
#     sees them);
#   - pods cannot reach the private networks (192.168.0.0/16 by default),
#     except podEgress.allowed (nftables FORWARD, before the NAT: only pods
#     are concerned, not the host processes);
#   - pods → the node itself: only 6443 and 10250 (nftables INPUT: the k3s
#     network policy controller accepts pod traffic before nixos-fw);
#   - Pod Security Admission "baseline" on every namespace except
#     kube-system: no hostNetwork pod can bypass the rules above.
# - Secrets: cluster token in clan vars; Kubernetes Secrets encrypted at rest.
# - Flux (optional, flux.enable): installed by Nix from the manifests embedded
#   in the fluxcd CLI of nixpkgs (offline, version follows flake.lock), then
#   synced to a path of a Git repository. Nix only starts Flux: everything
#   else in the cluster is managed by Flux (INFRA.md, « Layer 3 »).
let
  appName = "k3s";
  appCategory = "Core Services";
  appDisplayName = "k3s";
  appPlatform = "nixos";
  appIcon = "k3s";
  appDescription = "Lightweight Kubernetes (single-node cluster)";
  appUrl = "https://k3s.io";
  appPinnedVersion = cfg.package.version;
  appNixpkgsVersion = pkgs.k3s.version;

  cfg = config.homelab.features.${appName};

  secretsGenerator = "k3s";

  # Pod Security Admission defaults for every namespace
  psaConfig = pkgs.writeText "k3s-psa.yaml" (
    builtins.toJSON {
      apiVersion = "apiserver.config.k8s.io/v1";
      kind = "AdmissionConfiguration";
      plugins = [
        {
          name = "PodSecurity";
          configuration = {
            apiVersion = "pod-security.admission.config.k8s.io/v1";
            kind = "PodSecurityConfiguration";
            defaults = {
              enforce = cfg.podSecurity.enforce;
              enforce-version = "latest";
              audit = "restricted";
              audit-version = "latest";
              warn = "restricted";
              warn-version = "latest";
            };
            exemptions = {
              usernames = [ ];
              runtimeClasses = [ ];
              namespaces = cfg.podSecurity.exemptNamespaces;
            };
          };
        }
      ];
    }
  );

  # Firewall rules by source (works with the iptables and nftables backends)
  allowFrom =
    sources: ports:
    if config.networking.nftables.enable then
      {
        extraInputRules = concatStringsSep "\n" (
          concatMap (src: map (port: "ip saddr ${src} tcp dport ${toString port} accept") ports) sources
        );
      }
    else
      {
        extraCommands = concatStringsSep "\n" (
          concatMap (
            src:
            map (
              port: "iptables -w -A nixos-fw -s ${src} -p tcp --dport ${toString port} -j nixos-fw-accept"
            ) ports
          ) sources
        );
      };

  allowRules = [
    (allowFrom cfg.apiAllowedSources [ 6443 ])
    # Pods → host: API (kubernetes service 10.43.0.1:443 → node:6443) and
    # kubelet (metrics-server). The actual filter is the nftables input chain
    # (kube-router accepts pod traffic before nixos-fw); kept for consistency.
    (allowFrom
      [ cfg.clusterCidr ]
      [
        6443
        10250
      ]
    )
  ];

  # Standalone nftables table: a drop here is final, whatever iptables/k3s
  # accept in their own chains.
  setOrEmpty =
    elements: if elements == [ ] then "" else "elements = { ${concatStringsSep ", " elements} }";

  egressElements =
    proto:
    map (a: "${a.address} . ${toString a.port}") (
      filter (a: a.protocol == proto) cfg.podEgress.allowed
    );

  nftRuleset = pkgs.writeText "k3s-isolation.nft" ''
    table inet k3s-isolation {
      set egress_tcp {
        type ipv4_addr . inet_service
        flags interval
        ${setOrEmpty (egressElements "tcp")}
      }
      set egress_udp {
        type ipv4_addr . inet_service
        flags interval
        ${setOrEmpty (egressElements "udp")}
      }
      set ingress_sources {
        type ipv4_addr
        flags interval
        ${
          setOrEmpty ([ cfg.clusterCidr ] ++ cfg.ingressAllowedSources)
        } # pods: an app calling another one by its public name
      }

      # Pods → the node itself: only the API (kubernetes service 10.43.0.1:443
      # → node:6443) and the kubelet (metrics-server). The k3s network policy
      # controller (kube-router) ACCEPTs pod traffic in INPUT before nixos-fw,
      # so the NixOS firewall never sees it: filtered here (no SSH from pods).
      chain input {
        type filter hook input priority -10; policy accept;
        ip saddr ${cfg.clusterCidr} ct state established,related accept
        ip saddr ${cfg.clusterCidr} tcp dport { 6443, 10250 } accept
        ip saddr ${cfg.clusterCidr} icmp type echo-request accept
        ip saddr ${cfg.clusterCidr} drop
      }

      chain forward {
        type filter hook forward priority -10; policy accept;

        # Ingress: klipper DNATs <node>:80/443 to Traefik, filter on the
        # original destination
        ct original ip daddr ${cfg.nodeIP} ct original proto-dst { 80, 443 } ip saddr != @ingress_sources drop

        # Pod egress to the private networks: denied, except the allowed list
    ${optionalString cfg.podEgress.denyPrivate (
      concatMapStringsSep "\n" (rule: "    ip saddr ${cfg.clusterCidr} ${rule}") (
        [
          "ct state established,related accept"
          # the cluster itself: pod ↔ pod (bridged traffic goes through this
          # hook too) and services (already translated to pod IPs)
          "ip daddr ${cfg.clusterCidr} accept"
          "ip daddr ${cfg.serviceCidr} accept"
          "ip daddr . tcp dport @egress_tcp accept"
          "ip daddr . udp dport @egress_udp accept"
        ]
        ++ map (net: "ip daddr ${net} drop") cfg.podEgress.privateNetworks
      )
    )}
      }
    }
  '';

  nft = "${pkgs.nftables}/bin/nft";

  # Flux
  fluxGenerator = "k3s-flux-age";
  fluxInstall = pkgs.runCommand "flux-install-${pkgs.fluxcd.version}.yaml" { } ''
    ${pkgs.fluxcd}/bin/flux install --export > $out
  '';
  fluxSync = [
    {
      apiVersion = "source.toolkit.fluxcd.io/v1";
      kind = "GitRepository";
      metadata = {
        name = "flux-system";
        namespace = "flux-system";
      };
      spec = {
        interval = cfg.flux.interval;
        url = cfg.flux.url;
        ref.branch = cfg.flux.branch;
      };
    }
    {
      apiVersion = "kustomize.toolkit.fluxcd.io/v1";
      kind = "Kustomization";
      metadata = {
        name = "flux-system";
        namespace = "flux-system";
      };
      spec = {
        interval = cfg.flux.interval;
        path = cfg.flux.path;
        prune = true;
        sourceRef = {
          kind = "GitRepository";
          name = "flux-system";
        };
      }
      // optionalAttrs cfg.flux.sops.enable {
        decryption = {
          provider = "sops";
          secretRef.name = "sops-age";
        };
      };
    }
  ];
  kubectl = "${cfg.package}/bin/k3s kubectl";
in
{
  ############################################################################
  # Options
  ############################################################################
  options.homelab.features.${appName} = mkFeatureOptions {
    extraOptions = {
      package = mkOption {
        type = package;
        default = pkgs.k3s_1_36;
        defaultText = literalExpression "pkgs.k3s_1_36";
        description = ''
          k3s package, pinned to a minor version. Upgrade one minor at a time
          (1.36 → 1.37), never downgrade.
        '';
      };

      nodeIP = mkOption {
        type = str;
        default = config.homelab.host.address;
        defaultText = literalExpression "config.homelab.host.address";
        description = "IP of the node in the cluster (API, flannel, ingress)";
      };

      flannelIface = mkOption {
        type = str;
        default = config.homelab.host.interface;
        defaultText = literalExpression "config.homelab.host.interface";
        description = "Interface used by flannel";
      };

      tlsSans = mkOption {
        type = listOf str;
        default = [ ];
        example = [ "k3s-priv-01.ma-cabane.net" ];
        description = ''
          Extra names or IPs in the API certificate (the node IP is always
          included).
        '';
      };

      clusterCidr = mkOption {
        type = str;
        default = "10.42.0.0/16";
        description = "Pod network. Use a different one per cluster (INFRA.md).";
      };

      serviceCidr = mkOption {
        type = str;
        default = "10.43.0.0/16";
        description = "Service network (ClusterIP)";
      };

      clusterDns = mkOption {
        type = str;
        default = "10.43.0.10";
        description = "CoreDNS service IP, inside serviceCidr";
      };

      disable = mkOption {
        type = listOf (enum [
          "coredns"
          "servicelb"
          "traefik"
          "local-storage"
          "metrics-server"
        ]);
        default = [ ];
        description = "Bundled k3s components to disable";
      };

      zfsStorage = {
        enable = mkEnableOption ''
          ZFS LocalPV storage: one dataset per PVC under rpool/k3s (disko
          template zfs-k3s-node), snapshots for the VolSync backups. The
          operator itself is deployed by Flux (kubernetes/infra)
        '';
        arcMaxMiB = mkOption {
          type = int;
          default = 1024;
          description = ''
            ZFS ARC cap, in MiB. On a Proxmox VM the host caches the disk too
            (ZFS on ZFS): keep it small, the RAM goes to the pods.
          '';
        };
      };

      apiAllowedSources = mkOption {
        type = listOf str;
        default = [ ];
        example = [ "192.168.254.224" ];
        description = ''
          IPs or CIDRs allowed to reach the API (6443): the admin workstation.
          Empty: the API is only reachable from the node itself.
        '';
      };

      ingressAllowedSources = mkOption {
        type = listOf str;
        default = [ ];
        example = [
          "192.168.254.0/24"
          "192.168.244.0/24"
        ];
        description = ''
          IPs or CIDRs allowed to reach the ingress (Traefik, 80/443 on the
          node IP). Empty: nobody.
        '';
      };

      podEgress = {
        denyPrivate = mkOption {
          type = bool;
          default = true;
          description = ''
            Deny the pods access to the private networks (privateNetworks),
            except the allowed destinations. Host processes are not concerned.
          '';
        };

        privateNetworks = mkOption {
          type = listOf str;
          default = [
            "192.168.0.0/16"
            "172.16.0.0/12"
            "10.0.0.0/8"
          ];
          description = ''
            Networks the pods cannot reach. The cluster's own networks
            (clusterCidr, serviceCidr) are not affected: services are
            translated to pod IPs before this filter.
          '';
        };

        allowed = mkOption {
          type = listOf (submodule {
            options = {
              address = mkOption {
                type = str;
                description = "IP or CIDR";
              };
              port = mkOption {
                type = either port str;
                description = "Port or range (\"8000-8100\")";
              };
              protocol = mkOption {
                type = enum [
                  "tcp"
                  "udp"
                ];
                default = "tcp";
              };
            };
          });
          default =
            map (ns: {
              address = ns;
              port = 53;
              protocol = "udp";
            }) config.networking.nameservers
            ++ map (ns: {
              address = ns;
              port = 53;
              protocol = "tcp";
            }) config.networking.nameservers;
          defaultText = literalExpression "DNS (53/udp, 53/tcp) to networking.nameservers";
          example = literalExpression ''
            [ { address = "192.168.244.32"; port = 443; } ] # an app allowed to use Garage
          '';
          description = ''
            Private destinations the pods may still reach. The default keeps
            DNS to the host name servers (CoreDNS forwards to them). Restrict
            further with NetworkPolicies which pods may use an exception.
          '';
        };
      };

      podSecurity = {
        enforce = mkOption {
          type = enum [
            "privileged"
            "baseline"
            "restricted"
          ];
          default = "baseline";
          description = ''
            Pod Security level enforced by default on every namespace.
            "baseline" forbids hostNetwork, hostPID, privileged pods… which
            would bypass the network isolation.
          '';
        };

        exemptNamespaces = mkOption {
          type = listOf str;
          default = [ "kube-system" ];
          description = "Namespaces not checked (k3s components: svclb, Traefik…)";
        };
      };

      flux = {
        enable = mkEnableOption ''
          Flux (GitOps): installed by Nix, then it applies `path` of the Git
          repository `url` to the cluster'';

        url = mkOption {
          type = nullOr str;
          default = null;
          example = "https://github.com/badele/nix-homelab";
          description = ''
            Git repository read by Flux (HTTPS, public: no credentials).
          '';
        };

        branch = mkOption {
          type = str;
          default = "main";
          description = "Branch followed by Flux";
        };

        path = mkOption {
          type = nullOr str;
          default = null;
          example = "./kubernetes/clusters/private";
          description = "Folder of the repository applied to this cluster";
        };

        interval = mkOption {
          type = str;
          default = "5m";
          description = "How often Flux checks the repository and the cluster";
        };

        sops.enable = mkOption {
          type = bool;
          default = true;
          description = ''
            Decrypt the SOPS secrets of the repository. The age key is a clan
            var (generator k3s-flux-age), put in the cluster as the secret
            flux-system/sops-age; its public key goes in .sops.yaml for the
            files of this cluster.
          '';
        };
      };

      apps = mkOption {
        type = attrsOf (
          submodule (
            { name, ... }:
            {
              options = {
                serviceDomain = mkOption {
                  type = str;
                  default = "${name}.${config.homelab.domain}";
                  defaultText = literalExpression ''"<name>.''${config.homelab.domain}"'';
                  description = "Host of the app's Ingress (kubernetes/apps/…)";
                };

                publish = {
                  dns = mkOption {
                    type = listOf str;
                    default = [ ];
                    example = [ "private" ];
                    description = ''
                      DNS scopes: the blocky instances with a matching collect.dns
                      resolve serviceDomain to the node IP (Traefik).
                    '';
                  };

                  menu = mkOption {
                    type = listOf str;
                    default = [ ];
                    example = [ "private" ];
                    description = ''
                      Menu scopes: the homepage instances with a matching
                      collect.menu show the app.
                    '';
                  };
                };

                displayName = mkOption {
                  type = str;
                  default = name;
                  description = "Name shown in the menu";
                };

                category = mkOption {
                  type = str;
                  default = "Services";
                  description = "Menu category";
                };

                icon = mkOption {
                  type = str;
                  default = name;
                  description = "Homepage icon";
                };

                description = mkOption {
                  type = str;
                  default = "";
                  description = "Description shown in the menu";
                };
              };
            }
          )
        );
        default = { };
        example = literalExpression ''
          {
            it-tools = {
              publish.dns = [ "private" ];
              publish.menu = [ "private" ];
              category = "Essentials";
              description = "Handy online tools for developers";
            };
          }
        '';
        description = ''
          Apps deployed by Flux on this cluster, published like the NixOS
          features: DNS (blocky) and menu (homepage), both pointing to the node
          IP. Flux deploys the app; this option only publishes its name.
        '';
      };

      extraFlags = mkOption {
        type = listOf str;
        default = [ ];
        description = "Extra flags passed to `k3s server`";
      };
    };
  };

  ############################################################################
  # Configuration
  ############################################################################
  config = mkMerge [
    {
      homelab.features.${appName} = {
        appInfos = {
          category = appCategory;
          displayName = appDisplayName;
          platform = appPlatform;
          icon = appIcon;
          description = appDescription;
          url = appUrl;
          pinnedVersion = appPinnedVersion;
          nixpkgsVersion = appNixpkgsVersion;
          serviceURL = "https://${cfg.nodeIP}:6443";
        };
      };
    }

    (mkIf cfg.enable {
      ##########################################################################
      # Secrets
      ##########################################################################
      clan.core.vars.generators.${secretsGenerator} = {
        files.token = { };
        runtimeInputs = [ pkgs.openssl ];
        script = ''
          openssl rand -hex 32 | tr -d '\n' > $out/token
        '';
      };

      ##########################################################################
      # k3s
      ##########################################################################
      services.k3s = {
        enable = true;
        role = "server";
        package = cfg.package;
        tokenFile = config.clan.core.vars.generators.${secretsGenerator}.files.token.path;
        nodeIP = cfg.nodeIP;
        disable = cfg.disable;
        gracefulNodeShutdown.enable = true;
        extraFlags = [
          "--cluster-cidr=${cfg.clusterCidr}"
          "--service-cidr=${cfg.serviceCidr}"
          "--cluster-dns=${cfg.clusterDns}"
          "--flannel-iface=${cfg.flannelIface}"
          "--write-kubeconfig-mode=0600"
          "--secrets-encryption"
          "--kube-apiserver-arg=admission-control-config-file=${psaConfig}"
        ]
        ++ map (san: "--tls-san=${san}") cfg.tlsSans
        ++ cfg.extraFlags;
      };

      # ZFS LocalPV: the node plugin runs the zfs binary of the host
      # (chroot /host, zfs.bin = /run/current-system/sw/bin/zfs)
      boot.supportedFilesystems = mkIf cfg.zfsStorage.enable [ "zfs" ];
      boot.kernelParams = mkIf cfg.zfsStorage.enable [
        "zfs.zfs_arc_max=${toString (cfg.zfsStorage.arcMaxMiB * 1024 * 1024)}"
      ];
      assertions = [
        {
          assertion = cfg.zfsStorage.enable -> config.networking.hostId != null;
          message = "homelab.features.k3s.zfsStorage: networking.hostId must be set";
        }
      ];

      # local-path PVC data: never start k3s before its mount (subvolume
      # @k3s-storage of btrfs-k3s-node, dataset local/k3s-storage of
      # zfs-k3s-node), or it would write into the root filesystem
      systemd.services.k3s.unitConfig.RequiresMountsFor = [ "/var/lib/rancher/k3s/storage" ];

      # root on the node (console, SSH): kubectl / k9s without extra setup
      environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      # nftables: inspect the isolation table (nft list table inet k3s-isolation)
      environment.systemPackages = [
        pkgs.k9s
        pkgs.nftables
      ];

      ##########################################################################
      # Network isolation
      ##########################################################################
      networking.firewall = mkMerge allowRules;

      systemd.services.k3s-isolation = {
        description = "k3s network isolation (ingress sources, pod egress)";
        wantedBy = [ "multi-user.target" ];
        before = [ "k3s.service" ];
        requiredBy = [ "k3s.service" ];
        after = [ "network-pre.target" ];
        restartTriggers = [ nftRuleset ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStartPre = "-${nft} delete table inet k3s-isolation";
          ExecStart = "${nft} -f ${nftRuleset}";
          ExecStop = "${nft} delete table inet k3s-isolation";
          ExecReload = [
            "-${nft} delete table inet k3s-isolation"
            "${nft} -f ${nftRuleset}"
          ];
        };
      };

      environment.etc."k3s/isolation.nft".source = nftRuleset;

      ##########################################################################
      # Apps deployed by Flux: DNS and menu entries (same registries as the
      # NixOS features, collected by blocky and homepage)
      ##########################################################################
      homelab.domains.localEntries = mapAttrs' (
        name: app:
        nameValuePair "k3s-${name}" {
          domain = app.serviceDomain;
          service = name;
          host = config.networking.hostName;
          registerScope = app.publish.dns;
          targetAddress = cfg.nodeIP;
        }
      ) (filterAttrs (_: app: app.publish.dns != [ ]) cfg.apps);

      homelab.menus.localEntries = mapAttrs' (
        name: app:
        nameValuePair "k3s-${name}" {
          service = name;
          host = config.networking.hostName;
          registerScope = app.publish.menu;
          inherit (app)
            displayName
            category
            icon
            description
            ;
          href = "https://${app.serviceDomain}";
          siteMonitor = "https://${app.serviceDomain}";
        }
      ) (filterAttrs (_: app: app.publish.menu != [ ]) cfg.apps);

      programs.bash.shellAliases = (mkServiceAliases appName) // {
        "@service-${appName}-nodes" = "kubectl get nodes -o wide";
        "@service-${appName}-pods" = "kubectl get pods -A -o wide";
        "@service-${appName}-isolation" = "nft list table inet k3s-isolation";
      };
    })

    ############################################################################
    # Flux
    ############################################################################
    (mkIf (cfg.enable && cfg.flux.enable) {
      assertions = [
        {
          assertion = cfg.flux.url != null && cfg.flux.path != null;
          message = "homelab.features.k3s.flux: url and path must be set";
        }
      ];

      # Applied by k3s (deploy controller) at start and on change. Removing a
      # file does not delete its objects.
      services.k3s.manifests = {
        flux-install.source = fluxInstall;
        flux-sync.content = fluxSync;
      };

      clan.core.vars.generators.${fluxGenerator} = mkIf cfg.flux.sops.enable {
        files.key = { };
        files.pub.secret = false;
        runtimeInputs = [ pkgs.age ];
        script = ''
          age-keygen -o $out/key 2>/dev/null
          age-keygen -y $out/key | tr -d '\n' > $out/pub
        '';
      };

      # The age key goes in the cluster from the clan var, never through the
      # Nix store (INFRA.md, « k3s installed by NixOS », rule 1)
      systemd.services.k3s-flux-sops = mkIf cfg.flux.sops.enable {
        description = "Flux SOPS age key (secret flux-system/sops-age)";
        after = [ "k3s.service" ];
        requires = [ "k3s.service" ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ config.clan.core.vars.generators.${fluxGenerator}.files.pub.value ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          LoadCredential = "age.agekey:${config.clan.core.vars.generators.${fluxGenerator}.files.key.path}";
        };
        script = ''
          # Wait for the API and the flux-system namespace (created by k3s
          # from the flux-install manifest)
          for _ in $(seq 120); do
            ${kubectl} get namespace flux-system >/dev/null 2>&1 && break
            sleep 5
          done
          ${kubectl} create secret generic sops-age -n flux-system \
            --from-file=age.agekey="$CREDENTIALS_DIRECTORY/age.agekey" \
            --dry-run=client -o yaml | ${kubectl} apply -f -
        '';
      };

      environment.systemPackages = [ pkgs.fluxcd ];

      programs.bash.shellAliases = {
        "@service-${appName}-flux" = "flux get all -A";
        "@service-${appName}-flux-reconcile" = "flux reconcile kustomization flux-system --with-source";
      };
    })
  ];
}
