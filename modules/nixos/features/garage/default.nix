{
  config,
  lib,
  pkgs,
  mkFeatureOptions,
  mkFirewallInterfaces,
  mkServiceAliases,
  resolveListenInterfaceAddresses,
  ...
}:
with lib;
with types;

# Garage: single-node S3 object storage (backup target of the k3s clusters).
#
# - S3 API on 127.0.0.1, published over HTTPS by Caddy (cfg.serviceDomain).
# - RPC and admin API on 127.0.0.1 only: single node, never clustered.
# - Redundancy comes from ZFS (replication_factor = 1).
# - Secrets (RPC secret, admin token, S3 keys) are clan vars, so a reinstall
#   gets the same S3 credentials and the clusters' restic configs stay valid.
# - garage-init (oneshot) assigns the node layout on first boot, then imports
#   the declared keys and creates the declared buckets. Idempotent.
let
  appName = "garage";
  appCategory = "Core Services";
  appDisplayName = "Garage";
  appPlatform = "nixos";
  appIcon = "garage";
  appDescription = "S3-compatible object storage (backups)";
  appUrl = pkgs.garage_2.meta.homepage;
  appPinnedVersion = pkgs.garage_2.version;
  appNixpkgsVersion = pkgs.garage_2.version;

  cfg = config.homelab.features.${appName};

  # Ports from the central registry: S3 = 10000 + appId, then RPC, admin
  s3HttpPort = 10000 + config.homelab.portRegistry.${appName}.appId;
  rpcPort = s3HttpPort + 1;
  adminHttpPort = s3HttpPort + 2;

  exposedURL = "https://${cfg.serviceDomain}";
  adminURL = "http://127.0.0.1:${toString adminHttpPort}";

  secretsGenerator = "garage";
  keyGenerator = name: "garage-key-${name}";

  # Every key referenced by a bucket gets its own clan vars generator
  keyNames = lib.unique (
    concatLists (mapAttrsToList (_: bucket: bucket.readWrite ++ bucket.read) cfg.buckets)
  );

  garageExe = "${cfg.package}/bin/garage";

  initScript = pkgs.writeShellScript "garage-init" ''
    set -euo pipefail
    garage() { ${garageExe} "$@"; }

    # Wait for the RPC endpoint
    for _ in $(seq 60); do
      garage status >/dev/null 2>&1 && break
      sleep 1
    done
    garage status >/dev/null

    # 1. Layout: give this (only) node a role, once
    if garage status | grep -q "NO ROLE ASSIGNED"; then
      node=$(garage node id -q | cut -d@ -f1)
      garage layout assign -z ${escapeShellArg cfg.zone} -c ${escapeShellArg cfg.capacity} "$node"
      current=$(garage layout show | sed -n 's/.*[Cc]urrent cluster layout version: *\([0-9]*\).*/\1/p')
      garage layout apply --version $(( ''${current:-0} + 1 ))
    fi

    # 2. Keys: import the clan vars credentials (stable across reinstalls)
    ${concatMapStringsSep "\n" (name: ''
      if ! garage key info ${escapeShellArg name} >/dev/null 2>&1; then
        garage key import --yes -n ${escapeShellArg name} \
          "$(cat "$CREDENTIALS_DIRECTORY/${name}-id")" \
          "$(cat "$CREDENTIALS_DIRECTORY/${name}-secret")"
      fi
    '') keyNames}

    # 3. Buckets and permissions (never deletes anything)
    ${concatStringsSep "\n" (
      mapAttrsToList (bucket: bcfg: ''
        garage bucket info ${escapeShellArg bucket} >/dev/null 2>&1 \
          || garage bucket create ${escapeShellArg bucket}
        ${concatMapStringsSep "\n" (
          key: "garage bucket allow --read --write --key ${escapeShellArg key} ${escapeShellArg bucket}"
        ) bcfg.readWrite}
        ${concatMapStringsSep "\n" (
          key: "garage bucket allow --read --key ${escapeShellArg key} ${escapeShellArg bucket}"
        ) bcfg.read}
        # Quotas: always applied, "none" removes a quota dropped from the config
        garage bucket set-quotas \
          --max-size ${escapeShellArg (if bcfg.quota.maxSize == null then "none" else bcfg.quota.maxSize)} \
          --max-objects ${
            escapeShellArg (
              if bcfg.quota.maxObjects == null then "none" else toString bcfg.quota.maxObjects
            )
          } \
          ${escapeShellArg bucket}
      '') cfg.buckets
    )}
  '';
in
{
  ############################################################################
  # Options
  ############################################################################
  options.homelab.features.${appName} = mkFeatureOptions {
    extraOptions = {
      package = mkOption {
        type = package;
        default = pkgs.garage_2;
        defaultText = literalExpression "pkgs.garage_2";
        description = ''
          Garage package. Pinned to a major version: read the Garage
          migration notes before changing it.
        '';
      };

      serviceDomain = mkOption {
        type = str;
        default = "${appName}.${config.homelab.domain}";
        description = "${appName} S3 endpoint domain name";
      };

      dataDir = mkOption {
        type = str;
        default = "/var/lib/garage/data";
        description = "Directory holding the object blocks";
      };

      metadataDir = mkOption {
        type = str;
        default = "/var/lib/garage/meta";
        description = "Directory holding the metadata database (LMDB)";
      };

      zone = mkOption {
        type = str;
        default = "home";
        description = "Zone name of this node in the Garage layout";
      };

      capacity = mkOption {
        type = nullOr str;
        default = null;
        example = "1.5T";
        description = ''
          Capacity announced for this node in the Garage layout (only used
          when the role is assigned for the first time). Keep it below the
          usable size of the pool.
        '';
      };

      region = mkOption {
        type = str;
        default = "garage";
        description = "S3 region name (clients must use the same one)";
      };

      buckets = mkOption {
        type = attrsOf (submodule {
          options = {
            readWrite = mkOption {
              type = listOf str;
              default = [ ];
              description = "Keys allowed to read and write this bucket";
            };
            read = mkOption {
              type = listOf str;
              default = [ ];
              description = "Keys allowed to read this bucket only";
            };
            quota = {
              maxSize = mkOption {
                type = nullOr str;
                default = null;
                example = "50G";
                description = ''
                  Maximum size of the bucket (null = unlimited). Writes are
                  refused beyond it. Use it on test buckets so they can never
                  fill the pool needed by the backups.
                '';
              };
              maxObjects = mkOption {
                type = nullOr ints.positive;
                default = null;
                description = "Maximum number of objects (null = unlimited)";
              };
            };
          };
        });
        default = { };
        example = literalExpression ''
          {
            backup-private.readWrite = [ "k3s-private" ];
            backup-public.readWrite = [ "k3s-public" ];
            test-myproject = {
              readWrite = [ "myproject" ];
              quota.maxSize = "50G";
            };
          }
        '';
        description = ''
          Buckets to create, with the keys allowed on each one. Every key
          name gets a clan vars generator `garage-key-<name>` holding its
          access key id and secret. Removing a bucket or a key here does
          not delete it from Garage.
        '';
      };

      openFirewall = mkEnableOption "Open firewall ports (incoming)";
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
          serviceURL = exposedURL;
        };
      };
    }

    (mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.capacity != null;
          message = "homelab.features.garage.capacity must be set (e.g. \"1.6T\")";
        }
      ];

      homelab.features.${appName} = {
        homepage = {
          icon = appIcon;
          href = exposedURL;
          description = "${appDescription} [${cfg.serviceDomain}]";
          siteMonitor = "${adminURL}/health";
        };

        gatus = mkIf config.services.gatus.enable {
          name = appDisplayName;
          url = "${adminURL}/health";
          group = appCategory;
          type = "HTTP";
          interval = "5m";
          conditions = [
            "[STATUS] == 200"
          ];
          ui.hide-hostname = true;
        };
      };

      ##########################################################################
      # Secrets
      ##########################################################################
      clan.core.vars.generators = {
        ${secretsGenerator} = {
          files.rpc-secret = { };
          files.admin-token = { };
          files.envfile = { };
          runtimeInputs = [ pkgs.openssl ];
          script = ''
            openssl rand -hex 32 > $out/rpc-secret
            openssl rand -base64 32 | tr -d '\n' > $out/admin-token
            {
              echo "GARAGE_RPC_SECRET=$(cat $out/rpc-secret)"
              echo "GARAGE_ADMIN_TOKEN=$(cat $out/admin-token)"
            } > $out/envfile
          '';
        };
      }
      // listToAttrs (
        map (
          name:
          nameValuePair (keyGenerator name) {
            # Key id format imposed by Garage: "GK" + 12 bytes hex
            files.access-key-id.secret = false;
            files.secret-access-key = { };
            runtimeInputs = [ pkgs.openssl ];
            script = ''
              printf 'GK%s' "$(openssl rand -hex 12)" > $out/access-key-id
              openssl rand -hex 32 | tr -d '\n' > $out/secret-access-key
            '';
          }
        ) keyNames
      );

      ##########################################################################
      # Garage
      ##########################################################################
      services.garage = {
        enable = true;
        package = cfg.package;
        environmentFile = config.clan.core.vars.generators.${secretsGenerator}.files.envfile.path;
        settings = {
          replication_factor = 1; # single node, ZFS handles disk redundancy
          db_engine = "lmdb";
          metadata_dir = cfg.metadataDir;
          data_dir = cfg.dataDir;
          # Backups are restic repositories (already compressed + encrypted)
          compression_level = "none";
          metadata_auto_snapshot_interval = "6h";

          rpc_bind_addr = "127.0.0.1:${toString rpcPort}";
          rpc_public_addr = "127.0.0.1:${toString rpcPort}";

          s3_api = {
            api_bind_addr = "127.0.0.1:${toString s3HttpPort}";
            s3_region = cfg.region;
          };

          admin = {
            api_bind_addr = "127.0.0.1:${toString adminHttpPort}";
          };
        };
      };

      # Static user instead of the module's DynamicUser: with DynamicUser,
      # /var/lib/garage is a symlink to /var/lib/private/garage and dataDir
      # cannot be a mount point (s3-01: unencrypted dataset for the blocks,
      # under the encrypted /var/lib).
      users.users.${appName} = {
        isSystemUser = true;
        group = appName;
      };
      users.groups.${appName} = { };
      systemd.services.garage = {
        unitConfig.RequiresMountsFor = [
          cfg.dataDir
          cfg.metadataDir
        ];
        serviceConfig = {
          DynamicUser = false;
          User = appName;
          Group = appName;
        };
      };
      # Owner of the mount point roots as well
      systemd.tmpfiles.settings.${appName} = genAttrs [ cfg.dataDir cfg.metadataDir ] (_: {
        d = {
          user = appName;
          group = appName;
          mode = "0700";
        };
      });

      systemd.services.garage-init = {
        description = "Garage layout, keys and buckets";
        after = [ "garage.service" ];
        requires = [ "garage.service" ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ initScript ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # root: the CLI reads the node key in metadata_dir
          EnvironmentFile = config.services.garage.environmentFile;
          LoadCredential = concatMap (name: [
            "${name}-id:${config.clan.core.vars.generators.${keyGenerator name}.files.access-key-id.path}"
            "${name}-secret:${
              config.clan.core.vars.generators.${keyGenerator name}.files.secret-access-key.path
            }"
          ]) keyNames;
          ExecStart = initScript;
        };
      };

      ##########################################################################
      # HTTPS endpoint
      ##########################################################################
      networking.firewall.interfaces = mkFirewallInterfaces cfg [
        443
      ];

      homelab.alias = [ cfg.serviceDomain ];

      services.caddy.virtualHosts = mkIf cfg.openFirewall {
        "${cfg.serviceDomain}" = {
          listenAddresses = resolveListenInterfaceAddresses appName cfg.listenInterfaces;
          logFormat = ''
            output file /var/log/caddy/public.log {
              mode 0644
            }
            format json
          '';
          # S3 API: no browser headers (CSP…), the Host header must reach
          # Garage unchanged (part of the request signature).
          extraConfig = ''
            reverse_proxy 127.0.0.1:${toString s3HttpPort}
          '';
        };
      };

      programs.bash.shellAliases = (mkServiceAliases appName) // {
        "@service-${appName}-config" = "cat /etc/garage.toml";
        "@service-${appName}-init-journal" = "journalctl -u garage-init";
        "@service-${appName}-health" = "curl -fsS ${adminURL}/health";
      };
    })
  ];
}
