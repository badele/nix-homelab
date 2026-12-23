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
  appName = "open-webui";
  appCategory = "AI";
  appDisplayName = "Open WebUI";
  appIcon = "open-webui";
  appPlatform = "nixos";
  appDescription = "Web interface for Ollama LLM management";
  appUrl = "https://openwebui.com";
  appPinnedVersion = pkgs.open-webui.version;

  cfg = config.homelab.features.${appName};

  listenHttpPort = 10000 + config.homelab.portRegistry.${appName}.appId;
  ollamaPort = 10000 + config.homelab.portRegistry.ollama.appId;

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
    };
  };

  ############################################################################
  # Configuration
  ############################################################################
  config = lib.mkMerge [
    {
      homelab.features.${appName} = {
        manualConfiguration = true;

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
      clan.core.vars.generators."${appName}-admin" = {
        prompts."admin_username" = {
          description = "Open WebUI admin username";
          persist = true;
        };
        prompts."admin_password" = {
          description = "Open WebUI admin password (set manually on first login)";
          type = "hidden";
          persist = true;
        };
      };

      homelab.features.${appName} = {
        homepage = {
          icon = appIcon;
          href = exposedURL;
          description = "${appDescription}  [${cfg.serviceDomain}]";
          siteMonitor = monitoringURL;
        };

        gatus = mkIf config.services.gatus.enable {
          name = appDisplayName;
          url = "${monitoringURL}/health";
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

      services.open-webui = {
        enable = true;
        host = "127.0.0.1";
        port = listenHttpPort;
        environment = {
          OLLAMA_API_BASE_URL = "http://127.0.0.1:${toString ollamaPort}";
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
            reverse_proxy 127.0.0.1:${toString listenHttpPort}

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
