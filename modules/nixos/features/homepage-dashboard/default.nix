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
  appName = "homepage-dashboard";
  appCategory = "System Health";
  appDisplayName = "Homepage";
  appPlatform = "nixos";
  appIcon = "homepage";
  appDescription = "${pkgs.${appName}.meta.description}";
  appUrl = pkgs.${appName}.meta.homepage;
  appPinnedVersion = pkgs.${appName}.version;

  cfg = config.homelab.features.${appName};

  listenHttpPort = 10000 + config.homelab.portRegistry.${appName}.appId;

  exposedURL = "https://${cfg.serviceDomain}";
  internalURL = "http://127.0.0.1:${toString listenHttpPort}";
  monitoringURL = internalURL;
  integrationServices =
    config.homelab.integrations.services
    // selectSharedIntegrationServices "homepage" cfg.collectIntegrations;

  # Scope-based cross-machine menu entries (mirrors blocky dnsRegistrationScopes pattern)
  allSharedMenuEntries = lib.flatten (
    map lib.attrValues (lib.attrValues config.homelab.menus.sharedEntries)
  );

  scopedMenuEntries = lib.filter (
    entry:
    entry.enabled
    && entry.host != config.networking.hostName
    && lib.any (scope: lib.elem scope cfg.collect.menu) (entry.registerScope or [ ])
  ) allSharedMenuEntries;

  scopedMenuEntriesByCategory = lib.foldl' (
    acc: entry:
    acc
    // {
      ${entry.category} = (acc.${entry.category} or [ ]) ++ [
        {
          ${entry.displayName} = {
            icon = entry.icon;
            href = entry.href;
            description = entry.description;
          }
          // lib.optionalAttrs (entry.siteMonitor != null) { siteMonitor = entry.siteMonitor; };
        }
      ];
    }
  ) { } scopedMenuEntries;

  categoryOrder = [
    "Essentials"
    "Media"
    "System Health"
    "Core Services"
  ];

  # Collect all features with homepage configuration
  featuresWithHomepage = lib.filterAttrs (
    name: feature: feature.enable or false && feature.homepage != null
  ) config.homelab.features;

  integrationServicesWithHomepage = lib.filterAttrs (
    _: service: (service.homepage or null) != null
  ) integrationServices;

  # Group services by category
  featureServicesByCategory = lib.foldl' (
    acc: featureName:
    let
      feature = config.homelab.features.${featureName};
      category = feature.appInfos.category;
      serviceEntry = {
        ${featureName} = feature.homepage;
      };
    in
    acc
    // {
      ${category} = (acc.${category} or [ ]) ++ [ serviceEntry ];
    }
  ) { } (builtins.attrNames featuresWithHomepage);

  integrationServicesByCategory = lib.foldl' (
    acc: serviceName:
    let
      service = integrationServices.${serviceName};
      category = service.category;
      serviceEntry = {
        ${service.displayName} = {
          icon = service.icon;
          description = service.description;
        }
        // service.homepage;
      };
    in
    acc
    // {
      ${category} = (acc.${category} or [ ]) ++ [ serviceEntry ];
    }
  ) { } (builtins.attrNames integrationServicesWithHomepage);

  allCategories = lib.unique (
    (builtins.attrNames featureServicesByCategory)
    ++ (builtins.attrNames integrationServicesByCategory)
    ++ (builtins.attrNames scopedMenuEntriesByCategory)
  );

  servicesByCategory = builtins.listToAttrs (
    map (category: {
      name = category;
      value =
        (featureServicesByCategory.${category} or [ ])
        ++ (integrationServicesByCategory.${category} or [ ])
        ++ (scopedMenuEntriesByCategory.${category} or [ ]);
    }) allCategories
  );

  # Convert to homepage-dashboard format: [ { "Category" = [ ... ]; } ]
  # Respect categoryOrder for categories that exist
  orderedCategories =
    # First, get categories from categoryOrder that exist in servicesByCategory
    (lib.filter (cat: servicesByCategory ? ${cat}) categoryOrder)
    # Then add remaining categories not in categoryOrder (sorted alphabetically)
    ++ (lib.sort (a: b: a < b) (
      lib.filter (cat: !(builtins.elem cat categoryOrder)) (builtins.attrNames servicesByCategory)
    ));

  homepageServices = map (category: {
    ${category} = servicesByCategory.${category};
  }) orderedCategories;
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
  config =
    with lib;
    mkMerge [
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
            serviceURL = exposedURL;
          };
        };
      }

      # Only apply when enabled
      (mkIf cfg.enable {
        assertions = mkSharedIntegrationAssertions appName [ "homepage" ] cfg.collectIntegrations;

        homelab.features.${appName} = {
          gatus = mkIf config.services.gatus.enable {
            name = appDisplayName;
            url = monitoringURL;
            group = appCategory;
            type = "HTTP";
            interval = "5m";
            conditions = [
              "[STATUS] == 200"
              ''[BODY] == pat(*<title data-next-head="">*</title>*)''
            ];
            ui.hide-hostname = true;
          };
        };

        services.homepage-dashboard = {
          enable = true;
          listenPort = listenHttpPort;
          allowedHosts = "${cfg.serviceDomain}";

          settings = {
            title = "Ma Cabane";
            description = "Bienvenue dans ma cabane, trouvez l'ensemble de mes services web.";

            statusStyle = "dot";
            useEqualHeights = true;
          };

          widgets = [
            {
              openmeteo = {
                label = "Montpellier";
                latitude = 43.625;
                longitude = 3.862038;
                units = "metric";
                cache = 5;
              };
            }
            {
              resources = {
                cpu = true;
                disk = "/";
                memory = true;
              };
            }

            {
              search = {
                provider = "google";
                focus = true;
                showSearchSuggestions = true;
                target = "_self";
              };
            }
          ];

          services = homepageServices;

          bookmarks = [
            {
              "Applications publiques" = [
                {
                  "Bonnes adresses" = [
                    {
                      icon = "sh-linkding";
                      href = "https://bonnes-adresses.ma-cabane.eu/bookmarks/shared";
                      description = "Mes liens (linkding)";
                    }
                  ];
                }

                {
                  Codes = [
                    {
                      icon = "sh-wastebin";
                      href = "https://codes.ma-cabane.eu";
                      description = "Mes codes copié/collé";
                    }
                  ];
                }

                {
                  Encyclopedie = [
                    {
                      icon = "sh-dokuwiki";
                      href = "https://encyclopedie.ma-cabane.eu/";
                      description = "Partage de notes (dokuwiki)";
                    }
                  ];
                }

                {
                  Lampiotes = [
                    {
                      icon = "sh-grafana";
                      href = "https://lampiotes.ma-cabane.eu";
                      description = "C'est vert ?";
                    }
                  ];
                }

                {
                  Megaphone = [
                    {
                      icon = "sh-shaarli";
                      href = "https://megaphone.ma-cabane.eu/";
                      description = "Partage de liens (Shaarli)";
                    }
                  ];
                }

                {
                  Radio = [
                    {
                      icon = "si-overcast";
                      href = "https://radio.ma-cabane.eu/";
                      description = "Flux radios";
                    }
                  ];
                }

                {
                  "Visiteurs" = [
                    {
                      icon = "sh-goaccess";
                      href = "https://stats.ma-cabane.eu";
                      description = "Website log stats (goaccess)";
                    }
                  ];
                }

              ];
            }

            {
              "Applications avec authentifications" = [
                {
                  Douane = [
                    {
                      icon = "sh-authelia";
                      href = "https://douane.ma-cabane.eu";
                      description = "Authelia authentification (sso)";
                    }
                  ];
                }

                {
                  Encyclopedie = [
                    {
                      icon = "sh-dokuwiki";
                      href = "https://encyclopedie.ma-cabane.eu/login";
                      description = "dokuwiki (sso)";
                    }
                  ];
                }

                {
                  Journaliste = [
                    {
                      icon = "sh-miniflux";
                      href = "https://journaliste.ma-cabane.eu";
                      description = "Veille flux RSS (sso)";
                    }
                  ];
                }

                {
                  Megaphone = [
                    {
                      icon = "sh-shaarli";
                      href = "https://megaphone.ma-cabane.eu/login";
                      description = "Shaarli (admin)";
                    }
                  ];
                }

                {
                  Radio = [
                    {
                      icon = "si-overcast";
                      href = "https://radio.ma-cabane.eu/panel";
                      description = "radios (admin)";
                    }
                  ];
                }

                {
                  "Bonnes adresses" = [
                    {
                      abbr = "bm";
                      icon = "sh-linkding";
                      href = "https://bonnes-adresses.ma-cabane.eu";
                      description = "linkding (sso)";
                    }
                  ];
                }

                {
                  "Le metro" = [
                    {
                      icon = "sh-netbird";
                      href = "https://metro.ma-cabane.eu";
                      description = "netbird (sso)";
                    }
                  ];
                }

              ];
            }

            {
              "Homelab use" = [

                {
                  authelia = [
                    {
                      icon = "sh-authelia";
                      href = "https://www.authelia.com/";
                      description = "Athentication and authorization server";
                    }
                  ];
                }

                {
                  borgbackup = [
                    {
                      icon = "sh-borg";
                      href = "https://www.borgbackup.org/";
                      description = "Deduplicating archiver(backup)";
                    }
                  ];
                }

                {
                  clan = [
                    {
                      icon = "sh-nixos";
                      href = "https://clan.lol/";
                      description = "Kill the cloud, build your own darknet ♥️";
                    }
                  ];
                }

                {
                  dokuwiki = [
                    {
                      icon = "sh-dokuwiki";
                      href = "https://www.dokuwiki.org/dokuwiki";
                      description = "The Open Source Wiki Engine ";
                    }
                  ];
                }

                {
                  goaccess = [
                    {
                      icon = "sh-goaccess";
                      href = "https://goaccess.io/";
                      description = "Real-time web log analyzer";
                    }
                  ];
                }

                {
                  grafana = [
                    {
                      icon = "sh-grafana";
                      href = "https://github.com/grafana/grafana";
                      description = "The open and composable observability";
                    }
                  ];
                }

                {
                  influxdb = [
                    {
                      icon = "sh-influxdb";
                      href = "https://github.com/influxdata/influxdb";
                      description = "Scalable datastore for metrics, events";
                    }
                  ];
                }

                {
                  hetzner = [
                    {
                      icon = "sh-hetzner";
                      href = "https://www.hetzner.com/";
                      description = "German low-cost provider";
                    }
                  ];
                }
                {
                  linkding = [
                    {
                      icon = "sh-linkding";
                      href = "https://linkding.link/";
                      description = "Bookmark manager designed to be minimal, fast";
                    }
                  ];
                }

                {
                  miniflux = [
                    {
                      icon = "sh-miniflux";
                      href = "https://miniflux.app/";
                      description = "Minimalist and opinionated feed reader.";
                    }
                  ];
                }

                {
                  nixos = [
                    {
                      icon = "sh-nixos";
                      href = "https://nixos.org/";
                      description = "Declarative Linux distribution ♥️";
                    }
                  ];
                }

                {
                  opentofu = [
                    {
                      icon = "sh-opentofu";
                      href = "https://opentofu.org/";
                      description = "Infrastructure as Code";
                    }
                  ];
                }

                {
                  postgresql = [
                    {
                      icon = "sh-postgresql";
                      href = "https://www.postgresql.org/";
                      description = "The World's Most Advanced Relational Database";
                    }
                  ];
                }

                {
                  pawtunes = [
                    {
                      icon = "mdi-paw";
                      href = "https://github.com/Jackysi/PawTunes";
                      description = "The Ultimate HTML5 Internet Radio Player";
                    }
                  ];
                }

                {
                  reaction = [
                    {
                      icon = "sh-github";
                      href = "https://reaction.ppom.me/";
                      description = "Scan logs and take action";
                    }
                  ];
                }

                {
                  shaarli = [
                    {
                      icon = "sh-shaarli";
                      href = "https://github.com/shaarli/Shaarli";
                      description = "minimalist, super-fast, bookmarking service";
                    }
                  ];
                }
                {
                  telegrag = [
                    {
                      icon = "sh-telegraf";
                      href = "https://github.com/influxdata/telegraf";
                      description = "Agent for collecting, processing, aggregating";
                    }
                  ];
                }

                {
                  vector = [
                    {
                      icon = "sh-vector";
                      href = "https://github.com/vectordotdev/vector";
                      description = "A high-performance observability data pipeline";
                    }
                  ];
                }

                {
                  wastebin = [
                    {
                      icon = "sh-wastebin";
                      href = "https://github.com/matze/wastebin";
                      description = "Pastebin alternative";
                    }
                  ];
                }

                {
                  zerotier = [
                    {
                      icon = "sh-zerotier";
                      href = "https://zerotier.com/";
                      description = "Global Networking Solution for IoT, SD-WAN, and VPN";
                    }
                  ];
                }
              ];
            }

            {
              "My other stufs" = [
                {
                  blog = [
                    {
                      icon = "sh-hugo";
                      href = "https://blog.jesuislibre.org";
                      description = "My blog";
                    }
                  ];
                }

                {
                  github = [
                    {
                      icon = "sh-github";
                      href = "https://github.com/badele";
                      description = "My contributions";
                    }
                  ];
                }

                {
                  cv = [
                    {
                      icon = "sh-adobe-acrobat";
                      href = "https://badele.github.io/cv/";
                      description = "My curriculum vitae";
                    }
                  ];
                }
              ];
            }

          ];
        };

        # Open firewall ports if openFirewall is enabled
        networking.firewall = mkFirewall cfg [
          443
        ];

        # Add domain alias
        homelab.alias = [ "${cfg.serviceDomain}" ];

        # Add service alias
        # programs.bash.shellAliases = (mkServiceAliases appName) // {
        #   "@service-${appName}-config" =
        #     "cat $(systemctl cat ${appName} | grep ExecStart= | grep -oP '(?<=--config )\\S+')";
        # };

        # Enable homepage-dashboard in TLS mode with caddy reverse proxy if openFirewall is enabled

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
            '';
          };
        };
      })
    ];
}
