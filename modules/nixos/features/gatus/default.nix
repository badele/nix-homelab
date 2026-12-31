{
  config,
  lib,
  pkgs,
  mkFeatureOptions,
  mkFirewall,
  mkServiceAliases,
  mkSharedIntegrationAssertions,
  resolveListenInterfaceAddresses,
  selectSharedIntegrationServices,
  ...
}:
with lib;
with types;

let
  appName = "gatus";
  cfg = config.homelab.features.${appName};

  listenHttpPort = 10000 + config.homelab.portRegistry.${appName}.appId;

  exposedURL = "https://${cfg.serviceDomain}";
  internalURL = "http://127.0.0.1:${toString listenHttpPort}";
  monitoringURL = internalURL;
  integrationServices =
    config.homelab.integrations.services
    // selectSharedIntegrationServices "gatus" cfg.collectIntegrations;

  # Collect all features with homepage configuration
  featuresWithGatus = lib.filterAttrs (
    name: feature: feature.enable or false && feature.gatus != null
  ) config.homelab.features;

  integrationServicesWithGatus = lib.filterAttrs (
    _: service: (service.gatus or null) != null
  ) integrationServices;

  integrationEndpoints = lib.mapAttrsToList (
    _: service:
    {
      name = service.displayName;
      group = service.category;
    }
    // service.gatus
  ) integrationServicesWithGatus;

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
      openTailscale = mkEnableOption "Open firewall ports for tailscale (incoming)";
    };
  };

  ############################################################################
  # Configuration
  ############################################################################
  config =
    with lib;
    mkMerge [
      {
        homelab.features.${appName} = {
          appInfos = {
            category = "System Health";
            displayName = "Gatus";
            icon = "gatus";
            platform = "nixos";
            description = "${pkgs.${appName}.meta.description}";
            url = pkgs.${appName}.meta.homepage;
            pinnedVersion = pkgs.${appName}.version;
            serviceURL = exposedURL;
          };

        };
      }

      # Only apply when enabled
      (mkIf cfg.enable {
        assertions = mkSharedIntegrationAssertions appName [ "gatus" ] cfg.collectIntegrations;

        homelab.features.${appName} = {
          homepage = mkIf config.services.homepage-dashboard.enable {
            icon = cfg.appInfos.icon;
            href = exposedURL;
            description = "${cfg.serviceDomain} // ${cfg.appInfos.description}";
            siteMonitor = monitoringURL;
          };
        };

        # Open firewall ports if openFirewall is enabled
        networking.firewall = mkFirewall cfg [
          443
        ];

        # Add domain alias
        homelab.alias = [ "${cfg.serviceDomain}" ];

        # Add service alias
        programs.bash.shellAliases = (mkServiceAliases appName) // {
          "@service-${appName}-config" =
            "cat $(systemctl cat ${appName} | grep GATUS_CONFIG_PATH | sed  -E 's/.*GATUS_CONFIG_PATH=(.*)\"/\\1/')";
        };

        # Enable Gatus service
        services.${appName} = {
          enable = true;
          settings = {
            web.port = listenHttpPort;
            storage = {
              type = "sqlite";
              path = "/var/lib/gatus/gatus.db";
            };

            endpoints =
              (lib.mapAttrsToList (_: feature: feature.gatus) featuresWithGatus) ++ integrationEndpoints;
          };
        };

        # Enable gatus in TLS mode with caddy reverse proxy if openFirewall is enabled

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

                # Allow only specific sources to load content.
                Content-Security-Policy "default-src 'self'; font-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; img-src 'self' data:; media-src 'self' blob: https:; connect-src 'self' https:;"

                # Modern cross-origin isolation headers.
                Cross-Origin-Opener-Policy "same-origin"
                Cross-Origin-Resource-Policy "same-origin"
                Cross-Origin-Embedder-Policy "require-corp"

                # Cross-domain policy.
                X-Permitted-Cross-Domain-Policies "none"
              }
            '';
          };
        };
      })
    ];
}
