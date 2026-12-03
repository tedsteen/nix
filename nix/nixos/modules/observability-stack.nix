{ config, lib, pkgs, ... }:

let
  cfg = config.services.observabilityStack;
  lgtmImage = "grafana/otel-lgtm:0.41.1";
  pinPrometheus = ''
    def pin($ds):
      walk(
        if type == "object" and has("datasource") then
          ( if (.datasource | type) == "string" and (.datasource | startswith("$"))
            then .datasource = $ds
            elif (.datasource | type) == "object" and (.datasource.type? == "prometheus")
            then .datasource = $ds
            else . end )
        else . end );
  '';
  fetchDashboard = { name, id, revision, hash, transform }:
    let
      raw = pkgs.fetchurl {
        url = "https://grafana.com/api/dashboards/${toString id}/revisions/${toString revision}/download";
        inherit hash;
        name = "grafana-dashboard-${toString id}-rev${toString revision}.json";
      };
      jq = pkgs.writeText "${name}-transform.jq" transform;
    in
    pkgs.runCommand "dashboard-${name}" { nativeBuildInputs = [ pkgs.jq ]; } ''
      mkdir -p "$out"
      jq -f ${jq} ${raw} > "$out/${name}.json"
    '';
  commonDashboards = [
    (fetchDashboard {
      name = "node-exporter-full";
      id = 1860;
      revision = 46;
      hash = "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
      transform = pinPrometheus + ''
        def scopejob($q):
          .templating.list |= map(
            if .name == "job" then
              .definition = $q
              | .query = (if (.query | type) == "object" then .query + {query: $q} else $q end)
            else . end );

        # Alloy embeds the node exporter, so there is no exporter process to
        # report on and these panels can never show data.
        def dropexporterprocess:
          map(select((.title // "") | test("^Exporter (Process|Processes|File Descriptor)") | not));

        del(.__inputs)
        | del(.__requires)
        | pin({type: "prometheus", uid: "prometheus"})
        | scopejob("label_values(node_uname_info{job=\"integrations/node_exporter\"}, job)")
        | .panels |= (dropexporterprocess | map(if has("panels") then .panels |= dropexporterprocess else . end))
      '';
    })
    (fetchDashboard {
      name = "docker-monitoring";
      id = 15798;
      revision = 16;
      hash = "sha256-GvajW+2F6SvaVySaq8N9DsinoMMFzL8ly0SB4IcDoBs=";
      transform = pinPrometheus + ''
        def variable_query($name; $q):
          .templating.list |= map(
            if .name == $name then
              .definition = $q
              | .query = (if (.query | type) == "object" then .query + {query: $q} else $q end)
            else . end );

        del(.__inputs)
        | del(.__requires)
        | del(.__elements)
        | pin({type: "prometheus", uid: "prometheus"})
        | variable_query("job"; "label_values(container_memory_usage_bytes{job=\"integrations/cadvisor\", image!=\"\"}, job)")
        | variable_query("service"; "label_values(container_memory_usage_bytes{job=~\"$job\", image!=\"\"}, service)")
        | variable_query("node"; "label_values(container_memory_usage_bytes{job=~\"$job\", image!=\"\", service=~\"$service\"}, instance)")
        | variable_query("container"; "label_values(container_memory_usage_bytes{job=~\"$job\", image!=\"\", service=~\"$service\", instance=~\"$node\"}, container)")
      '';
    })
  ];
  dashboardsDir = pkgs.runCommand "observability-dashboards" { } ''
    mkdir -p "$out"
    ${lib.concatMapStrings (dashboard: ''
      cp ${dashboard}/*.json "$out"/
    '') commonDashboards}
    ${lib.concatMapStrings (dashboard: ''
      cp ${dashboard} "$out"/
    '') cfg.extraDashboardPaths}
  '';
  dashboardProvider = pkgs.writeText "observability-dashboards.yaml" ''
    apiVersion: 1

    providers:
      - name: Observability
        orgId: 1
        folder: Observability
        type: file
        disableDeletion: false
        updateIntervalSeconds: 30
        allowUiUpdates: false
        options:
          path: /otel-lgtm/observability-dashboards
          foldersFromFilesStructure: false
  '';
  homeDashboard = pkgs.writeText "observability-home.json" (builtins.toJSON {
    uid = "observability-home";
    title = "Home";
    editable = false;
    schemaVersion = 39;
    version = 1;
    panels = [
      {
        type = "text";
        gridPos = { h = 3; w = 24; x = 0; y = 0; };
        options = {
          mode = "markdown";
          content = "# ${config.networking.hostName}\n\nLocal observability instance.";
        };
      }
      {
        type = "dashlist";
        title = "Dashboards";
        gridPos = { h = 14; w = 12; x = 0; y = 3; };
        options = {
          showSearch = true;
          showStarred = false;
          showRecentlyViewed = false;
          showHeadings = false;
          showFolderNames = true;
          includeVars = false;
          keepTime = false;
          maxItems = 30;
          query = "";
          tags = [ ];
        };
      }
      {
        type = "dashlist";
        title = "Recently viewed";
        gridPos = { h = 14; w = 12; x = 12; y = 3; };
        options = {
          showSearch = false;
          showStarred = true;
          showRecentlyViewed = true;
          showHeadings = true;
          includeVars = false;
          keepTime = false;
          maxItems = 10;
          query = "";
          tags = [ ];
        };
      }
    ];
  });
  extraScrapes = lib.concatStrings (lib.mapAttrsToList (name: scrape: ''
    prometheus.scrape "${name}" {
      targets = [
        {
          "__address__" = "${scrape.address}",
          "instance"    = constants.hostname,
          "host"        = constants.hostname,
        },
      ]
      job_name        = "integrations/${name}"
      metrics_path    = "${scrape.metricsPath}"
      scrape_interval = "${scrape.interval}"
      forward_to      = [otelcol.receiver.prometheus.local.receiver]
    }
  '') cfg.extraScrapes);
  probes = cfg.connectivityProbes;
  blackboxConfig = builtins.toJSON {
    modules = {
      tcp_connect = {
        prober = "tcp";
        timeout = "5s";
        tcp.preferred_ip_protocol = "ip4";
      };
      dns_lookup = {
        prober = "dns";
        timeout = "5s";
        dns = {
          query_name = probes.dnsQueryName;
          query_type = "A";
          preferred_ip_protocol = "ip4";
          transport_protocol = "udp";
        };
      };
    };
  };
  connectivityProbes = lib.optionalString probes.enable ''
    prometheus.exporter.blackbox "connectivity" {
      config = ${builtins.toJSON blackboxConfig}
      targets = [
        ${lib.concatStrings (lib.mapAttrsToList (name: address: ''
          {"name" = "${name}", "address" = "${address}", "module" = "tcp_connect"},
        '') probes.tcpTargets)}
        ${lib.optionalString (probes.dnsServer != null) ''
          {"name" = "dns", "address" = "${probes.dnsServer}", "module" = "dns_lookup"},
        ''}
      ]
    }

    discovery.relabel "connectivity" {
      targets = prometheus.exporter.blackbox.connectivity.targets

      // Keep which probe this is before job is overwritten.
      rule {
        source_labels = ["job"]
        regex         = "integrations/blackbox/(.+)"
        target_label  = "probe"
      }

      rule {
        source_labels = ["__param_target"]
        target_label  = "target"
      }

      rule {
        target_label = "job"
        replacement  = "integrations/blackbox"
      }

      rule {
        target_label = "instance"
        replacement  = constants.hostname
      }
    }

    prometheus.scrape "connectivity" {
      targets         = discovery.relabel.connectivity.output
      scrape_interval = "60s"
      forward_to      = [otelcol.receiver.prometheus.local.receiver]
    }
  '';
  # ── Alerting ─────────────────────────────────────────────────────────
  # Grafana file provisioning: rules (from cfg.alerting.rules) plus an ntfy
  # contact point. The contact point holds the topic, which is a secret, so it
  # is written at container start into alertingDir instead of the Nix store.
  alerting = cfg.alerting;
  alertingDir = "/run/observability-alerting";
  alertRule = uid: rule: {
    inherit uid;
    inherit (rule) title;
    condition = "C";
    data = [
      {
        refId = "A";
        datasourceUid = "prometheus";
        relativeTimeRange = { from = 600; to = 0; };
        model = {
          refId = "A";
          inherit (rule) expr;
          instant = true;
          range = false;
          datasource = { type = "prometheus"; uid = "prometheus"; };
        };
      }
      {
        refId = "C";
        datasourceUid = "__expr__";
        model = {
          refId = "C";
          type = "threshold";
          expression = "A";
          conditions = [ { evaluator = { type = rule.op; params = [ rule.threshold ]; }; } ];
          datasource = { type = "__expr__"; uid = "__expr__"; };
        };
      }
    ];
    "for" = rule."for";
    noDataState = rule.noDataState;
    execErrState = "Error";
    annotations.summary = rule.summary;
    labels.severity = rule.severity;
    isPaused = false;
  };
  alertRulesFile = pkgs.writeText "alert-rules.json" (builtins.toJSON {
    apiVersion = 1;
    groups = [
      {
        orgId = 1;
        name = config.networking.hostName;
        folder = "Alerts";
        interval = "1m";
        rules = lib.mapAttrsToList alertRule alerting.rules;
      }
    ];
  });
  # ntfy renders title and message from Grafana's webhook JSON (?tpl=1). The
  # braces are URL-encoded so Grafana doesn't treat them as its own template.
  ntfyQuery = "?tpl=1&t=%7B%7B.title%7D%7D&m=%7B%7B.message%7D%7D";
  contactPointsTemplate = pkgs.writeText "contact-points.json" (builtins.toJSON {
    apiVersion = 1;
    templates = [
      {
        orgId = 1;
        name = "ntfy";
        template = ''
          {{ define "ntfy.title" }}{{ if eq .Status "firing" }}ALERT{{ else }}RESOLVED{{ end }} ${config.networking.hostName}: {{ .CommonLabels.alertname }}{{ end }}
          {{ define "ntfy.message" }}{{ range .Alerts }}{{ if eq .Status "resolved" }}Resolved: {{ end }}{{ .Annotations.summary }}
          {{ end }}{{ end }}
        '';
      }
    ];
    contactPoints = [
      {
        orgId = 1;
        name = "ntfy";
        receivers = [
          {
            uid = "ntfy";
            type = "webhook";
            disableResolveMessage = false;
            settings = {
              url = "@NTFY_URL@";
              httpMethod = "POST";
              title = ''{{ template "ntfy.title" . }}'';
              message = ''{{ template "ntfy.message" . }}'';
            };
          }
        ];
      }
    ];
    policies = [
      {
        orgId = 1;
        receiver = "ntfy";
        group_by = [ "alertname" ];
        group_wait = "30s";
        group_interval = "5m";
        repeat_interval = alerting.repeatInterval;
      }
    ];
  });
  writeAlertingConfig = pkgs.writeShellScript "observability-alerting-config" ''
    set -euo pipefail
    install -d -m 0700 ${alertingDir}
    install -m 0600 ${alertRulesFile} ${alertingDir}/alert-rules.json
    topic=$(<${lib.escapeShellArg alerting.ntfyTopicFile})
    ${pkgs.jq}/bin/jq --arg url "${alerting.ntfyServer}/$topic${ntfyQuery}" \
      '.contactPoints[0].receivers[0].settings.url = $url' \
      ${contactPointsTemplate} > ${alertingDir}/contact-points.json.tmp
    chmod 0600 ${alertingDir}/contact-points.json.tmp
    mv ${alertingDir}/contact-points.json.tmp ${alertingDir}/contact-points.json
  '';

  homeAssistantScrape = lib.optionalString cfg.homeAssistant.enable ''
    prometheus.scrape "home_assistant" {
      targets = [
        {
          "__address__" = "${cfg.homeAssistant.target}",
        },
      ]
      metrics_path     = "${cfg.homeAssistant.metricsPath}"
      scrape_interval = "${cfg.homeAssistant.scrapeInterval}"
      forward_to      = [otelcol.receiver.prometheus.local.receiver]
    }
  '';
in
{
  options.services.observabilityStack = {
    enable = lib.mkEnableOption "local Alloy and otel-lgtm observability stack";

    dataVolumeName = lib.mkOption {
      type = lib.types.str;
      default = "otel-lgtm-data";
      description = "Docker volume used for otel-lgtm data.";
    };

    grafanaPort = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = "Host port for Grafana.";
    };

    otlpHttpPort = lib.mkOption {
      type = lib.types.port;
      default = 14318;
      description = "Loopback host port for otel-lgtm's OTLP HTTP endpoint.";
    };

    lokiPort = lib.mkOption {
      type = lib.types.port;
      default = 13100;
      description = "Loopback host port for otel-lgtm's Loki push endpoint.";
    };

    prometheusRetention = {
      time = lib.mkOption {
        type = lib.types.str;
        default = "365d";
        description = "How long Prometheus keeps metrics (upstream default is 15d).";
      };
      size = lib.mkOption {
        type = lib.types.str;
        default = "20GB";
        description = "Prometheus drops the oldest data once its storage passes this size.";
      };
    };

    textfileDirectory = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/alloy-textfile";
      description = ''
        Directory of *.prom files exported through the node exporter's textfile
        collector. Scripts write metrics here (write to a temp file, then rename).
      '';
    };

    extraScrapes = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          address = lib.mkOption {
            type = lib.types.str;
            description = "host:port to scrape.";
          };
          metricsPath = lib.mkOption {
            type = lib.types.str;
            default = "/metrics";
          };
          interval = lib.mkOption {
            type = lib.types.str;
            default = "60s";
          };
        };
      });
      default = { };
      description = "Extra Prometheus exporters to scrape. The job label is integrations/<name>.";
    };

    connectivityProbes = {
      enable = lib.mkEnableOption "blackbox probes of internet connectivity and DNS";
      tcpTargets = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {
          cloudflare = "1.1.1.1:443";
          quad9 = "9.9.9.9:443";
        };
        description = "TCP connect probes, name -> host:port.";
      };
      dnsServer = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "192.168.1.1:53";
        description = "Resolver to probe with a DNS lookup. null disables the DNS probe.";
      };
      dnsQueryName = lib.mkOption {
        type = lib.types.str;
        default = "cloudflare.com";
        description = "Name the DNS probe resolves.";
      };
    };

    alerting = {
      enable = lib.mkEnableOption "Grafana alert rules that notify through ntfy";
      ntfyTopicFile = lib.mkOption {
        type = lib.types.str;
        description = "Run-time path of a file holding the ntfy topic (a secret, kept out of the Nix store).";
      };
      ntfyServer = lib.mkOption {
        type = lib.types.str;
        default = "https://ntfy.sh";
      };
      repeatInterval = lib.mkOption {
        type = lib.types.str;
        default = "24h";
        description = "How often a still-firing alert is sent again.";
      };
      rules = lib.mkOption {
        description = ''
          Alert rules, keyed by uid. Each is a PromQL instant query compared
          against a threshold. Every series returned is its own alert, so its
          labels can be used in the summary ({{ $labels.x }}), as can the value
          ({{ $values.A.Value }}).
        '';
        default = { };
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            title = lib.mkOption { type = lib.types.str; };
            expr = lib.mkOption { type = lib.types.str; };
            op = lib.mkOption {
              type = lib.types.enum [ "gt" "lt" ];
              default = "gt";
            };
            threshold = lib.mkOption { type = lib.types.number; };
            "for" = lib.mkOption {
              type = lib.types.str;
              default = "5m";
              description = "How long the condition must hold before the alert fires.";
            };
            summary = lib.mkOption { type = lib.types.str; };
            noDataState = lib.mkOption {
              type = lib.types.enum [ "OK" "NoData" "Alerting" ];
              default = "OK";
            };
            severity = lib.mkOption {
              type = lib.types.str;
              default = "warning";
            };
          };
        });
      };
    };

    extraDashboardPaths = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "Additional JSON dashboard files to provision.";
    };

    homeAssistant = {
      enable = lib.mkEnableOption "scraping Home Assistant Prometheus metrics";

      target = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1:18123";
        description = "Home Assistant Prometheus scrape target.";
      };

      metricsPath = lib.mkOption {
        type = lib.types.str;
        default = "/api/prometheus";
        description = "Home Assistant Prometheus metrics path.";
      };

      scrapeInterval = lib.mkOption {
        type = lib.types.str;
        default = "60s";
        description = "Home Assistant scrape interval.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.docker.enable = lib.mkDefault true;
    virtualisation.oci-containers = {
      backend = "docker";
      containers.otel-lgtm = {
        image = lgtmImage;
        environment = {
          TZ = config.time.timeZone;
          GF_AUTH_DISABLE_LOGIN_FORM = "true";
          GF_AUTH_ANONYMOUS_ENABLED = "true";
          GF_AUTH_ANONYMOUS_ORG_ROLE = "Admin";
          GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH = "/otel-lgtm/observability-home/home.json";
          GF_SECURITY_ALLOW_EMBEDDING = "true";
          PROMETHEUS_EXTRA_ARGS = lib.concatStringsSep " " [
            "--storage.tsdb.retention.time=${cfg.prometheusRetention.time}"
            "--storage.tsdb.retention.size=${cfg.prometheusRetention.size}"
          ];
        };
        ports = [
          "${toString cfg.grafanaPort}:3000"
          "127.0.0.1:${toString cfg.otlpHttpPort}:4318"
          "127.0.0.1:${toString cfg.lokiPort}:3100"
        ];
        volumes = [
          "${cfg.dataVolumeName}:/data"
          "${dashboardsDir}:/otel-lgtm/observability-dashboards:ro"
          "${dashboardProvider}:/otel-lgtm/grafana/conf/provisioning/dashboards/observability.yaml:ro"
          "${homeDashboard}:/otel-lgtm/observability-home/home.json:ro"
        ] ++ lib.optional alerting.enable
          "${alertingDir}:/otel-lgtm/grafana/conf/provisioning/alerting:ro";
      };
    };

    systemd.services.docker-otel-lgtm.preStart = lib.mkIf alerting.enable
      (lib.mkBefore "${writeAlertingConfig}");

    services.alloy = {
      enable = true;
      configPath = "/etc/alloy";
    };

    environment.etc."alloy/otel.alloy".text = ''
      otelcol.receiver.prometheus "local" {
        output {
          metrics = [otelcol.processor.batch.local.input]
        }
      }

      otelcol.processor.batch "local" {
        output {
          metrics = [otelcol.exporter.otlphttp.local.input]
        }
      }

      otelcol.exporter.otlphttp "local" {
        client {
          endpoint = "http://127.0.0.1:${toString cfg.otlpHttpPort}"
        }
      }
    '';

    environment.etc."alloy/metrics.alloy".text = ''
      prometheus.exporter.unix "host" {
        // systemd: unit states, so failed units show up in metrics.
        // tcpstat: TCP connection states for Node Exporter Full's TCP panels.
        enable_collectors = ["systemd", "tcpstat"]

        textfile {
          directory = "${cfg.textfileDirectory}"
        }
      }

      discovery.relabel "host_metrics" {
        targets = prometheus.exporter.unix.host.targets

        rule {
          target_label = "job"
          replacement  = "integrations/node_exporter"
        }

        rule {
          target_label = "host"
          replacement  = constants.hostname
        }

        rule {
          target_label = "instance"
          replacement  = constants.hostname
        }
      }

      prometheus.scrape "host_metrics" {
        targets         = discovery.relabel.host_metrics.output
        scrape_interval = "60s"
        forward_to      = [otelcol.receiver.prometheus.local.receiver]
      }

      prometheus.exporter.cadvisor "docker" {
        docker_only                = true
        store_container_labels     = false
        allowlisted_container_labels = [
          "com.docker.compose.service",
          "com.docker.swarm.service.name",
        ]
      }

      discovery.relabel "docker_metrics" {
        targets = prometheus.exporter.cadvisor.docker.targets

        rule {
          target_label = "job"
          replacement  = "integrations/cadvisor"
        }

        rule {
          target_label = "host"
          replacement  = constants.hostname
        }

        rule {
          target_label = "instance"
          replacement  = constants.hostname
        }
      }

      prometheus.scrape "docker_metrics" {
        targets         = discovery.relabel.docker_metrics.output
        scrape_interval = "60s"
        forward_to      = [prometheus.relabel.docker_metrics.receiver]
      }

      prometheus.relabel "docker_metrics" {
        forward_to = [otelcol.receiver.prometheus.local.receiver]

        rule {
          source_labels = ["name"]
          regex         = "(.+)"
          target_label  = "container"
        }

        rule {
          source_labels = ["name"]
          regex         = "(.+)"
          target_label  = "service"
        }

        rule {
          source_labels = ["container_label_com_docker_compose_service"]
          regex         = "(.+)"
          target_label  = "service"
        }

        rule {
          source_labels = ["container_label_com_docker_swarm_service_name"]
          regex         = "(.+)"
          target_label  = "service"
        }
      }

      ${homeAssistantScrape}
      ${extraScrapes}
      ${connectivityProbes}
    '';

    systemd.tmpfiles.rules = [ "d ${cfg.textfileDirectory} 0755 root root -" ];

    environment.etc."alloy/logs.alloy".text = ''
      discovery.relabel "host_journal" {
        targets = []

        rule {
          source_labels = ["__journal__systemd_unit"]
          target_label  = "unit"
        }

        rule {
          source_labels = ["__journal_syslog_identifier"]
          target_label  = "syslog_identifier"
        }

        rule {
          source_labels = ["__journal_container_name"]
          regex         = ".+"
          action        = "drop"
        }

        rule {
          source_labels = ["__journal_priority"]
          regex         = "^[012]$"
          target_label  = "level"
          replacement   = "critical"
        }
        rule {
          source_labels = ["__journal_priority"]
          regex         = "^3$"
          target_label  = "level"
          replacement   = "error"
        }
        rule {
          source_labels = ["__journal_priority"]
          regex         = "^4$"
          target_label  = "level"
          replacement   = "warning"
        }
        rule {
          source_labels = ["__journal_priority"]
          regex         = "^[56]$"
          target_label  = "level"
          replacement   = "info"
        }
        rule {
          source_labels = ["__journal_priority"]
          regex         = "^7$"
          target_label  = "level"
          replacement   = "debug"
        }
      }

      loki.source.journal "host_journal" {
        forward_to    = [loki.write.local.receiver]
        relabel_rules = discovery.relabel.host_journal.rules

        labels = {
          job          = "systemd-journal",
          host         = constants.hostname,
          service_name = "systemd-journal",
        }
      }

      discovery.docker "docker_logs" {
        host             = "unix:///var/run/docker.sock"
        refresh_interval = "5s"
      }

      discovery.relabel "docker_logs" {
        targets = []

        rule {
          target_label = "job"
          replacement  = "integrations/docker"
        }

        rule {
          target_label = "host"
          replacement  = constants.hostname
        }

        rule {
          target_label = "instance"
          replacement  = constants.hostname
        }

        rule {
          source_labels = ["__meta_docker_container_name"]
          regex         = "/(.*)"
          target_label  = "container"
        }

        rule {
          source_labels = ["__meta_docker_container_log_stream"]
          target_label  = "stream"
        }

        rule {
          source_labels = ["__meta_docker_container_label_com_docker_compose_project"]
          target_label  = "compose_project"
        }

        rule {
          source_labels = ["__meta_docker_container_label_com_docker_compose_service"]
          target_label  = "compose_service"
        }

        rule {
          source_labels = ["__meta_docker_container_name"]
          regex         = "/(.*)"
          target_label  = "service_name"
          replacement   = "docker/$1"
        }

        rule {
          source_labels = ["__meta_docker_container_label_com_docker_compose_service"]
          regex         = "(.+)"
          target_label  = "service_name"
          replacement   = "docker/$1"
        }
      }

      loki.process "docker_logs" {
        forward_to = [loki.write.local.receiver]

        stage.match {
          selector = "{stream=\"stdout\"}"

          stage.static_labels {
            values = {
              level = "info",
            }
          }
        }

        stage.match {
          selector = "{stream=\"stderr\"}"

          stage.static_labels {
            values = {
              level = "error",
            }
          }
        }
      }

      loki.source.docker "docker_logs" {
        host             = "unix:///var/run/docker.sock"
        targets          = discovery.docker.docker_logs.targets
        forward_to       = [loki.process.docker_logs.receiver]
        relabel_rules    = discovery.relabel.docker_logs.rules
        refresh_interval = "5s"
      }

      loki.write "local" {
        endpoint {
          url = "http://127.0.0.1:${toString cfg.lokiPort}/loki/api/v1/push"
        }
      }
    '';

    systemd.services.alloy = {
      after = [
        "network-online.target"
        "docker.service"
        "docker-otel-lgtm.service"
      ];
      wants = [
        "network-online.target"
        "docker.service"
        "docker-otel-lgtm.service"
      ];
      serviceConfig = {
        DynamicUser = lib.mkForce false;
        SupplementaryGroups = lib.mkForce [
          "docker"
          "systemd-journal"
        ];
      };
    };
  };
}
