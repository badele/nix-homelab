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
  appName = "grafana";
  appCategory = "System Health";
  appDisplayName = "Grafana";
  appIcon = "grafana";
  appPlatform = "nixos";
  appUrl = pkgs.${appName}.meta.homepage;
  appDescription = "${pkgs.${appName}.meta.description}";
  appPinnedVersion = pkgs.${appName}.version;

  cfg = config.homelab.features.${appName};

  # Get port from central registry
  listenHttpPort = 10000 + config.homelab.portRegistry.${appName}.appId;

  exposedURL = "https://${cfg.serviceDomain}";
  internalURL = "http://127.0.0.1:${toString listenHttpPort}";
  monitoringURL = internalURL;
  integrationServices =
    config.homelab.integrations.services
    // selectSharedIntegrationServices "grafana" cfg.collectIntegrations;
  integrationServicesWithGrafana = lib.filterAttrs (
    _: service: (service.grafana or null) != null
  ) integrationServices;
  integrationGrafanaDashboards = lib.flatten (
    lib.mapAttrsToList (_: service: service.grafana.dashboards or [ ]) integrationServicesWithGrafana
  );
  integrationGrafanaDatasources = lib.flatten (
    lib.mapAttrsToList (_: service: service.grafana.datasources or [ ]) integrationServicesWithGrafana
  );
  integrationGrafanaDeleteDatasources = lib.flatten (
    lib.mapAttrsToList (
      _: service: service.grafana.deleteDatasources or [ ]
    ) integrationServicesWithGrafana
  );
  integrationGrafanaAlertRuleGroups = lib.flatten (
    lib.mapAttrsToList (
      _: service: service.grafana.alerting.rules.groups or [ ]
    ) integrationServicesWithGrafana
  );
  integrationGrafanaDeleteAlertRules = lib.flatten (
    lib.mapAttrsToList (
      _: service: service.grafana.alerting.rules.deleteRules or [ ]
    ) integrationServicesWithGrafana
  );
  defaultGrafanaPlugins = [
    pkgs.grafanaPlugins.grafana-metricsdrilldown-app
  ];
  integrationGrafanaPlugins = lib.unique (
    defaultGrafanaPlugins
    ++ lib.flatten (
      lib.mapAttrsToList (_: service: service.grafana.plugins or [ ]) integrationServicesWithGrafana
    )
  );

in
{
  ############################################################################
  # Options
  ############################################################################
  options.homelab.features.${appName} = mkFeatureOptions {
    extraOptions = {
      enable = lib.mkEnableOption appName;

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

    # Only apply when enabled
    (lib.mkIf cfg.enable {
      assertions = mkSharedIntegrationAssertions appName [ "grafana" ] cfg.collectIntegrations;

      homelab.features.${appName} = {
        homepage = mkIf config.services.homepage-dashboard.enable {
          icon = appIcon;
          href = exposedURL;
          description = "${appDescription} [${cfg.serviceDomain}]";
          siteMonitor = monitoringURL;
        };

        gatus = mkIf config.services.gatus.enable {
          name = appDisplayName;
          url = "${monitoringURL}/api/health";
          group = appCategory;
          type = "HTTP";
          interval = "5m";
          conditions = [
            "[STATUS] == 200"
            "[BODY].database == ok"
          ];
          ui.hide-hostname = true;
        };
      };

      clan.core.vars.generators.${appName} = {
        files.admin_password = {
          owner = "grafana";
          group = "grafana";
          mode = "0400";
        };
        files.secret_key = {
          owner = "grafana";
          group = "grafana";
          mode = "0400";
        };

        runtimeInputs = [
          pkgs.pwgen
          pkgs.authelia
          pkgs.gnugrep
          pkgs.gawk
        ];

        script = ''
          # CLIENTSECRET="$(pwgen -s 48 1)"
          # DIGETSECRET="$(authelia crypto hash generate argon2 --password "$CLIENTSECRET" | grep Digest | awk '{ print $2 }')";

          ADMINPASSWORD="$(pwgen -s 48 1)"
          SECRETKEY="$(pwgen -s 48 1)"

          # echo "$CLIENTSECRET" > "$out/oauth2-client-secret"
          # echo "$DIGETSECRET" > "$out/digest-client-secret"

          echo "$ADMINPASSWORD" > "$out/admin_password"
          echo "$SECRETKEY" > "$out/secret_key"
        '';
      };

      networking.firewall = mkFirewall cfg [
        443
      ];

      homelab.alias = [ "${cfg.serviceDomain}" ];
      programs.bash.shellAliases = (mkServiceAliases appName) // {
        "@service-${appName}-config" =
          "cat $(cat $(systemctl cat ${appName} | grep -oP '(?<=ExecStart=)\\S+') | grep -oP '(?<=-config )\\S+')";
      };

      services.grafana = {
        enable = true;
        provision.enable = true;

        settings = {
          server = {
            http_port = listenHttpPort;
            http_addr = "127.0.0.1";
            domain = cfg.serviceDomain;
            root_url = "https://${cfg.serviceDomain}";
            protocol = "http";
          };

          # PREVIEW FEATURES
          feature_toggles = {
            dashboardSectionVariables = true;
          };

          users = {
            allow_signup = false;
          };
          # TODO: enable anonymous access from NixOS option
          "auth.anonymous" = {
            enabled = true;
            org_name = "ma cabane";
            org_role = "Viewer";
            hide_version = true;
          };
          security = {
            cookie_secure = true;
            admin_password = "$__file{${
              config.clan.core.vars.generators."grafana".files."admin_password".path
            }}";
            secret_key = "$__file{${config.clan.core.vars.generators."grafana".files."secret_key".path}}";
          };

          analytics = {
            reporting_enabled = false;
            check_for_updates = false;
          };

        };
      };

      services.grafana.declarativePlugins = lib.mkIf (
        integrationGrafanaPlugins != [ ]
      ) integrationGrafanaPlugins;
      services.grafana.provision.dashboards.settings.providers = lib.mkIf (
        integrationGrafanaDashboards != [ ]
      ) integrationGrafanaDashboards;
      services.grafana.provision.datasources.settings.datasources = lib.mkIf (
        integrationGrafanaDatasources != [ ]
      ) integrationGrafanaDatasources;
      services.grafana.provision.datasources.settings.deleteDatasources = lib.mkIf (
        integrationGrafanaDeleteDatasources != [ ]
      ) integrationGrafanaDeleteDatasources;
      services.grafana.provision.alerting.rules.settings =
        lib.mkIf (integrationGrafanaAlertRuleGroups != [ ] || integrationGrafanaDeleteAlertRules != [ ])
          {
            apiVersion = 1;
            groups = integrationGrafanaAlertRuleGroups;
            deleteRules = integrationGrafanaDeleteAlertRules;
          };

      services.caddy.virtualHosts = lib.mkIf cfg.openFirewall {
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
              Content-Security-Policy "default-src 'self'; font-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; img-src 'self' data:; media-src 'self' blob: https:; connect-src 'self' https:;"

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
