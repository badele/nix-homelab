{
  config,
  lib,
  pkgs,
  mkFeatureOptions,
  mkFirewall,
  mkServiceAliases,
  resolveListenInterfaceAddresses,
  ...
}:
with lib;
with types;
let
  appName = "ollama";
  appCategory = "AI";
  appDisplayName = "Ollama";
  appIcon = "ollama";
  appPlatform = "nixos";
  appDescription = "Local LLM inference server";
  appUrl = "https://ollama.com";
  appPinnedVersion = pkgs.ollama-cuda.version;

  cfg = config.homelab.features.${appName};

  listenHttpPort = 10000 + config.homelab.portRegistry.${appName}.appId;

  exposedURL = "https://${cfg.serviceDomain}";
  internalURL = "http://127.0.0.1:${toString listenHttpPort}";
  monitoringURL = internalURL;

in
{
  ############################################################################
  # Options
  ############################################################################
  options.homelab.features.${appName} = mkFeatureOptions {
    extraOptions = {
      enable = mkEnableOption appName;

      serviceDomain = mkOption {
        type = str;
        default = "${appName}.${config.homelab.domain}";
        description = "${appName} service domain name";
      };

      openFirewall = mkEnableOption "Open firewall ports (incoming)";

      loadModels = mkOption {
        type = listOf str;
        default = [ ];
        description = "Liste de modèles Ollama à télécharger automatiquement au démarrage (ollama pull).";
        example = [
          "llama3.2:3b"
          "qwen2.5-coder:7b"
        ];
      };

      syncModels = mkEnableOption "Supprimer les modèles absents de loadModels (synchronisation stricte)";
    };
  };

  ############################################################################
  # Configuration
  ############################################################################
  config = lib.mkMerge [
    {
      homelab.features.${appName} = {
        appInfos = {
          category = appCategory;
          displayName = appDisplayName;
          icon = appIcon;
          platform = appPlatform;
          url = appUrl;
          description = appDescription;
          pinnedVersion = appPinnedVersion;
          serviceURL = exposedURL;
        };
      };
    }

    (lib.mkIf cfg.enable {
      homelab.features.${appName} = {
        homepage = {
          icon = appIcon;
          href = exposedURL;
          description = "${appDescription}  [${cfg.serviceDomain}]";
          siteMonitor = monitoringURL;
        };

        gatus = mkIf config.services.gatus.enable {
          name = appDisplayName;
          url = "${monitoringURL}/api/tags";
          group = appCategory;
          type = "HTTP";
          interval = "5m";
          conditions = [ "[STATUS] == 200" ];
          ui.hide-hostname = true;
        };
      };

      networking.firewall = mkFirewall cfg [ 443 ];

      homelab.alias = [ "${cfg.serviceDomain}" ];

      programs.bash.shellAliases = mkServiceAliases appName;

      services.ollama = {
        enable = true;
        package = pkgs.ollama-cuda;
        host = "127.0.0.1";
        port = listenHttpPort;
        loadModels = cfg.loadModels;
        syncModels = cfg.syncModels;
        environmentVariables = mkIf (cfg.publish.victoriametrics != [ ]) {
          OLLAMA_METRICS = "1";
        };
      };

      homelab.integrations.services.${appName} = mkIf (cfg.publish.victoriametrics != [ ]) {
        displayName = appDisplayName;
        category = appCategory;
        icon = appIcon;
        description = appDescription;
        victoriametrics = {
          metrics_path = "/metrics";
          static_configs = [
            { targets = [ "127.0.0.1:${toString listenHttpPort}" ]; }
          ];
        };
      };

      services.caddy.virtualHosts = mkIf cfg.openFirewall {
        "${cfg.serviceDomain}" = {
          listenAddresses = resolveListenInterfaceAddresses appName cfg.listenInterfaces;
          logFormat = ''
            output file /var/log/caddy/public.log {
              mode 0644
            }
            format json
          '';

          extraConfig = ''
            reverse_proxy 127.0.0.1:${toString listenHttpPort} {
                header_up Host localhost
            }

            header {
              # Force HTTPS for one year.
              Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"

              # XSS and clickjacking protection.
              X-Frame-Options "SAMEORIGIN"

              # Prevent execution of untrusted MIME types.
              X-Content-Type-Options "nosniff"

              # Send only the origin as referrer for cross-origin requests.
              Referrer-Policy "strict-origin-when-cross-origin"

              # Disable unused browser features for better privacy.
              Permissions-Policy "geolocation=(), microphone=(), camera=()"

              # Modern cross-origin isolation headers.
              Cross-Origin-Opener-Policy "same-origin"
              Cross-Origin-Resource-Policy "same-origin"

              # Cross-domain policy.
              X-Permitted-Cross-Domain-Policies "none"
            }
          '';
        };
      };
    })
  ];
}
