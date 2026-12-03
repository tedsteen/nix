{ inputs, config, lib, pkgs, ... }:
let
  ntfyAlertCommand = "/run/current-system/sw/bin/ntfy-alert";
  # upsmon runs this as the unprivileged nutmon user, with the event text as $1.
  upsNotify = pkgs.writeShellScript "ups-notify" ''
    export NTFY_TOPIC_FILE=${config.sops.secrets.ntfy_topic_nutmon.path}
    charge=$(${pkgs.nut}/bin/upsc eaton-3s@localhost battery.charge 2>/dev/null || echo "?")
    exec ${ntfyAlertCommand} "pinheiro-nuc: $1 (battery $charge%)"
  '';
  upsMonitorPasswordFile = "${pkgs.writeText "upsmon-password" "pinheiro-upsmon\n"}";
  dasDiskById = i: "/dev/disk/by-id/usb-ST18000N_T001-3NF101_2024051400025-0:${toString i}";
  systemSsdById = "/dev/disk/by-id/ata-NGFF_2280_512GB_SSD_20240904104281";

  # ─── HACS components (fetched declaratively) ─────────────────────────
  hacs = import ./docker/automation/home-assistant/custom-components.nix { inherit pkgs; lib = pkgs.lib; };

  haCustomComponents = hacs.buildComponents {
    daikin_onecta = hacs.fetchGitHub {
      owner = "jwillemsen";
      repo = "daikin_onecta";
      rev = "v5.0.4";
      hash = "sha256-etmL4VEXmTgntrqR3tT5PcyBs6aS5DrRgeASy4Nl7F0=";
    };
    ar_smart_ir = hacs.fetchGitHub {
      owner = "marsh4200";
      repo = "ar_smart_ir";
      rev = "v1.7.4";
      hash = "sha256-hNWvwfwazPqsNFSDHkfMIhnriZwvK1qEiH2LxPlsbHY=";
    };
    solax_modbus = hacs.fetchGitHub {
      owner = "wills106";
      repo = "homeassistant-solax-modbus";
      rev = "2026.11.04";
      hash = "sha256-sHT8h/vOTD/Y730An/3OpfWB8ZghZ/78F528IZodTUI=";
    };
    sugar_valley_neopool = hacs.fetchGitHub {
      owner = "alexdelprete";
      repo = "ha-sugar-valley-neopool";
      rev = "v2.2.0";
      hash = "sha256-f0sQBS7VRAtzD4v7bMWNPu0Ts7qnir4yk9carvePZo0=";
    };
    ha_mcp_tools = hacs.fetchGitHub {
      owner = "homeassistant-ai";
      repo = "ha-mcp";
      rev = "v9.2.0";
      hash = "sha256-evbBkkNoVHHjAH7l65XHHXTSOM68sqmwp6GV4FU3leo=";
    };
  };
in
{
  imports = [
    inputs.sops-nix.nixosModules.sops
    ../../modules/base.nix
    ../../modules/docker-stacks.nix
    ../../modules/observability-stack.nix
    ./hardware-configuration.nix
  ];

  nixosBaseConfig.users.ted = {
    fullName = "Ted Steen";
    email = "ted.steen@gmail.com";
    homeStateVersion = "24.11";
    authorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKeAaaHvF/6KmN2neKxeHyL0WEuVC5XIp0CHp1i3u6Ff ted@mbp-2025-05-04"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOp8j7ztDOXAovDvPh6OaIoWWnHmr8n63/wdh11AvtZo ted@imac-2025-05-07"
    ];
    extraGroups = [ "docker" ];
    sudoNoPassword = true;
  };
  # Match the official WordPress image's www-data group so Apache can read its mounted secret.
  users.groups.container-www-data.gid = 33;

  disko.devices.disk.main.device = "/dev/sda";

  networking.hostName = "pinheiro-nuc";

  services.tailscale = {
    enable = true;
    useRoutingFeatures = "server";
    authKeyFile = config.sops.secrets.tailscale_auth_key.path;
    extraUpFlags = [
      "--ssh"
      "--advertise-exit-node"
    ];
    extraSetFlags = [
      "--ssh"
      "--advertise-exit-node"
    ];
  };
  networking.firewall = {
    trustedInterfaces = [ "tailscale0" ];
    allowedUDPPorts = [ config.services.tailscale.port ];
  };
  # Improve UDP forwarding throughput for the Tailscale exit node.
  systemd.services.tailscale-udp-gro = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "tailscale-udp-gro" ''
        set -eu

        iface="$(${pkgs.iproute2}/bin/ip route show default | ${pkgs.gawk}/bin/awk '/default/ { print $5; exit }')"
        [ -n "$iface" ] || exit 0

        ${pkgs.ethtool}/bin/ethtool -K "$iface" rx-udp-gro-forwarding on rx-gro-list off || {
          echo "tailscale-udp-gro: skipping optional GRO tuning for interface $iface" >&2
          exit 0
        }
      '';
    };
  };
  time.timeZone = "Europe/Lisbon";

  system.stateVersion = "24.11";

  virtualisation.docker.enable = true;

  systemd.services.docker = {
    after = [ "mnt-mediapool.mount" ];
    wants = [ "mnt-mediapool.mount" ];
  };

  power.ups = {
    enable = true;
    mode = "standalone";
    ups."eaton-3s" = {
      description = "Eaton 3S 550";
      driver = "usbhid-ups";
      port = "auto";
      directives = [
        "vendorid = 0463"
        "productid = ffff"
        "lowbatt = 25"
        "ignorelb"
        "offdelay = 120"
        "ondelay = 180"
      ];
    };
    upsd.listen = [
      { address = "127.0.0.1"; }
    ];
    users.upsmon = {
      passwordFile = upsMonitorPasswordFile;
      upsmon = "primary";
    };
    upsmon = {
      monitor."eaton-3s" = {
        system = "eaton-3s@localhost";
        user = "upsmon";
        type = "primary";
      };
      settings = {
        FINALDELAY = 5;
        # Repeat "UPS is unavailable" hourly, not every 5 minutes.
        NOCOMMWARNTIME = 3600;
        NOTIFYCMD = "${upsNotify}";
        NOTIFYFLAG = map (event: [ event "SYSLOG+WALL+EXEC" ]) [
          "ONBATT"
          "ONLINE"
          "LOWBATT"
          "FSD"
          "SHUTDOWN"
          "REPLBATT"
          "NOCOMM"
        ];
      };
    };
  };

  # Exporters for the observability stack. All listen on loopback only.
  services.prometheus.exporters = {
    # SMART data (temperatures, error counters, power-on hours). The DAS disks
    # sit behind a USB bridge, so they need the SAT type, and the bridge can't
    # report standby, so skip the power-mode check (these disks never spin down).
    smartctl = {
      enable = true;
      listenAddress = "127.0.0.1";
      devices =
        map (i: "${dasDiskById i};sat") (builtins.genList (x: x) 5)
        ++ [ systemSsdById ];
      extraFlags = [ "--smartctl.powermode-check=never" ];
    };
    # UPS battery, load, runtime and status from upsd.
    nut = {
      enable = true;
      listenAddress = "127.0.0.1";
      # The exporter's default list misses runtime and power. This UPS does not
      # report input voltage.
      nutVariables = [
        "battery.charge"
        "battery.charge.low"
        "battery.runtime"
        "ups.load"
        "ups.realpower"
        "ups.power.nominal"
        "output.voltage"
        "ups.status"
      ];
    };
    # ZFS pool health, capacity, fragmentation and dataset usage.
    zfs = {
      enable = true;
      listenAddress = "127.0.0.1";
    };
  };

  services.observabilityStack = {
    enable = true;
    homeAssistant.enable = true;
    extraScrapes = {
      smartctl.address = "127.0.0.1:${toString config.services.prometheus.exporters.smartctl.port}";
      nut = {
        address = "127.0.0.1:${toString config.services.prometheus.exporters.nut.port}";
        metricsPath = "/ups_metrics";
        interval = "30s";
      };
      zfs.address = "127.0.0.1:${toString config.services.prometheus.exporters.zfs.port}";
    };
    # Only what nothing else reports already: upsmon covers UPS events, smartd
    # SMART failures and pending sectors, ZED pool faults, notify-failure@ the
    # backup/tedflix/scrub units, and docker-health-monitor the containers.
    alerting = {
      enable = true;
      ntfyTopicFile = config.sops.secrets.ntfy_topic.path;
      rules = {
        cpu-hot = {
          title = "CPU running hot";
          # Averaged, so short bursts don't count. It throttles at about 95 °C.
          expr = ''avg_over_time(node_hwmon_temp_celsius{chip="platform_coretemp_0", sensor="temp1"}[30m])'';
          threshold = 88;
          "for" = "30m";
          summary = ''CPU averaged {{ printf "%.0f" $values.A.Value }} °C over the last 30 minutes. It throttles at about 95 °C: check the fan and dust.'';
        };
        disk-hot = {
          title = "Disk running hot";
          expr = ''max by (device) (smartctl_device_temperature{temperature_type="current"})'';
          threshold = 50;
          "for" = "15m";
          summary = ''{{ $labels.device }} is at {{ printf "%.0f" $values.A.Value }} °C. Check the DAS fan and airflow.'';
        };
        disk-errors-growing = {
          title = "Disk error counter went up";
          # smartd only alerts once these cross the vendor threshold; this
          # catches the first new reallocated or uncorrectable sector.
          expr = ''max by (device, attribute_name) (delta(smartctl_device_attribute{attribute_name=~"Reallocated_Sector_Ct|Reallocated_Event_Count|Offline_Uncorrectable|Reported_Uncorrect|Command_Timeout|UDMA_CRC_Error_Count", attribute_value_type="raw"}[1d]))'';
          threshold = 0;
          "for" = "0s";
          summary = ''{{ $labels.attribute_name }} on {{ $labels.device }} went up by {{ printf "%.0f" $values.A.Value }} in the last day.'';
        };
        zfs-pool-full = {
          title = "ZFS pool filling up";
          expr = "max by (pool) (zfs_pool_allocated_bytes / zfs_pool_size_bytes)";
          threshold = 0.85;
          "for" = "1h";
          summary = ''{{ $labels.pool }} is {{ humanizePercentage $values.A.Value }} full.'';
        };
        root-disk-full = {
          title = "System disk filling up";
          expr = ''1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"}'';
          threshold = 0.85;
          "for" = "1h";
          summary = ''The system SSD (/) is {{ humanizePercentage $values.A.Value }} full. Docker images and logs are the usual cause.'';
        };
        backup-stale = {
          title = "No recent backup";
          expr = "(time() - backup_last_snapshot_timestamp_seconds) / 3600";
          threshold = 36;
          "for" = "0s";
          summary = ''The last restic snapshot to B2 was {{ printf "%.0f" $values.A.Value }} hours ago. The nightly run is at 02:30.'';
        };
        failed-units = {
          title = "systemd unit failed";
          # Units with their own onFailure ntfy hook are left out.
          expr = ''node_systemd_unit_state{state="failed", name!~"backup-pinheiro.service|docker-stack-tedflix.service|zfs-scrub.service|notify-failure@.*"} == 1'';
          threshold = 0;
          "for" = "5m";
          summary = "{{ $labels.name }} is in the failed state.";
        };
        internet-down = {
          title = "Internet down";
          expr = ''max(probe_success{probe!="dns"})'';
          op = "lt";
          threshold = 1;
          "for" = "3m";
          summary = "No TCP connection to 1.1.1.1 or 9.9.9.9. (This only gets through once the connection is back.)";
        };
        dns-failing = {
          title = "DNS lookups failing";
          expr = ''max(probe_success{probe="dns"})'';
          op = "lt";
          threshold = 1;
          "for" = "5m";
          summary = "The system resolver (Tailscale MagicDNS) can't resolve ntfy.sh, so other alerts can't be sent either.";
        };
        exporter-down = {
          title = "Metrics exporter down";
          expr = ''up{job=~"integrations/(node_exporter|cadvisor|smartctl|nut|zfs)"}'';
          op = "lt";
          threshold = 1;
          "for" = "15m";
          summary = "Prometheus can't scrape {{ $labels.job }}, so its dashboards and alerts are blind.";
        };
      };
    };
    connectivityProbes = {
      enable = true;
      # The system resolver (Tailscale MagicDNS), and the name ntfy alerts need.
      dnsServer = "100.100.100.100:53";
      dnsQueryName = "ntfy.sh";
    };
    extraDashboardPaths = [
      (import ./dashboards/server-health.nix { inherit pkgs; })
      ./docker/infra/grafana/dashboards/home-assistant-prometheus.json
      ./docker/infra/grafana/dashboards/pool-neopool.json
      ./docker/infra/grafana/dashboards/solax-inverter.json
    ];
  };

  # After a power cut the UPS can take a while to show up on USB, so keep
  # retrying instead of failing once at boot.
  systemd.services.upsdrv = {
    startLimitIntervalSec = 0;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "60s";
    };
  };

  # Says the machine is back, why it went down, and whether the UPS is monitored.
  # upsmon does not send ONLINE when it starts, so nothing else reports this.
  systemd.services.boot-notify = {
    description = "Send ntfy alert when pinheiro-nuc boots";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" "upsd.service" "upsdrv.service" ];
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      reason="unknown reason"
      if journalctl -b -1 -t upsmon -q --no-pager -o cat | grep -q "automatic power-fail shutdown"; then
        reason="UPS power-fail shutdown"
      elif journalctl -b -1 -q --no-pager -o cat -n 200 | grep -q "Reached target System Shutdown\|Reached target System Reboot"; then
        reason="clean shutdown/reboot"
      else
        reason="crash or hard power loss"
      fi

      ups="not reachable (check USB)"
      for _ in $(seq 12); do
        if status=$(${pkgs.nut}/bin/upsc eaton-3s@localhost ups.status 2>/dev/null); then
          charge=$(${pkgs.nut}/bin/upsc eaton-3s@localhost battery.charge 2>/dev/null || echo "?")
          ups="$status, battery $charge%"
          break
        fi
        sleep 5
      done

      ${ntfyAlertCommand} "pinheiro-nuc booted after $reason\nUPS: $ups"
    '';
  };

  # ntfy alert for any unit that lists it in onFailure. %i is the failed unit.
  systemd.services."notify-failure@" = {
    description = "Send ntfy alert for failed unit %i";
    serviceConfig.Type = "oneshot";
    scriptArgs = "%i";
    script = ''
      unit="$1"
      logs=$(journalctl -u "$unit" -n 15 --no-pager -o cat || true)
      ${ntfyAlertCommand} "$unit failed on pinheiro-nuc\n\n$logs"
    '';
  };

  systemd.services.docker-stack-tedflix.onFailure = [ "notify-failure@%n.service" ];
  systemd.services.zfs-scrub.onFailure = [ "notify-failure@%n.service" ];

  # Backup: native app backups + restic to Backblaze B2

  systemd.services.backup-pinheiro = {
    description = "Nightly backup of all Docker services";
    after = [ "docker.service" ];
    wants = [ "docker.service" ];
    onFailure = [ "notify-failure@%n.service" ];
    # A deploy during the nightly run must not kill the upload halfway.
    restartIfChanged = false;
    # The unit has no $HOME, so without this restic runs with no cache and
    # re-downloads the repository index from B2 every night.
    environment = {
      RESTIC_CACHE_DIR = "/var/cache/restic";
      # Run results for Grafana (see write_metrics in backup.sh).
      BACKUP_METRICS_FILE = "${config.services.observabilityStack.textfileDirectory}/backup.prom";
    };
    path = [ config.virtualisation.docker.package pkgs.bash pkgs.curl pkgs.sqlite pkgs.restic pkgs.gzip pkgs.jq ];
    script = ''
      export RESTIC_PASSWORD_FILE=${config.sops.secrets.restic_password.path}
      export B2_ACCOUNT_ID=$(cat ${config.sops.secrets.b2_key_id.path})
      export B2_ACCOUNT_KEY=$(cat ${config.sops.secrets.b2_application_key.path})
      export HA_TOKEN=${config.sops.secrets.home_assistant_token.path}
      ${builtins.readFile ./scripts/backup.sh}
    '';
    serviceConfig = {
      Type = "oneshot";
      CacheDirectory = "restic";
    };
  };

  systemd.timers.backup-pinheiro = {
    description = "Run backup-pinheiro nightly at 02:30";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "02:30";
      Persistent = true;
    };
  };

  services.dockerStack = {
    stacks = {
      infra = {
        path = ./docker/infra;
      };

      automation = {
        path = ./docker/automation;
      };

      lab = {
        path = ./docker/lab;
      };

      tedflix = {
        path = ./docker/tedflix;
        requiredMounts = [ "/mnt/mediapool" ];
        env = {
          TEDFLIX_PATH = "/mnt/mediapool/tedflix";
          WIREGUARD_CONFIG = "/run/secrets/infra_wireguard_config";
        };
      };
    };
  };

  environment.etc."docker-stacks/ha-custom-components".source = haCustomComponents;

  systemd.services.docker-health-monitor = {
    description = "Alert when a Docker container becomes unhealthy";
    path = [ config.virtualisation.docker.package ];
    after = [ "docker.service" ];
    wants = [ "docker.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      Restart = "always";
    };
    script = ''
      docker events --filter 'event=health_status' --format '{{.Actor.Attributes.name}}|{{.Action}}' | \
        while IFS='|' read -r name action; do
          case "$action" in
            *unhealthy*) message="Docker container unhealthy on pinheiro-nuc: $name" ;;
            *healthy*)   message="Docker container healthy again on pinheiro-nuc: $name" ;;
            *)           continue ;;
          esac
          # A lost alert must not take the monitor down with it.
          ${ntfyAlertCommand} "$message" || echo "could not send alert: $message" >&2
        done
    '';
  };

  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      cloudflare_s3n_io_ddns_api_token = {
        mode = "0440";
        owner = "ted";
        group = "docker";
      };
      ntfy_topic = {
        mode = "0440";
        owner = "ted";
        group = "docker";
      };
      # Same topic, readable by upsmon's unprivileged user (see upsNotify).
      ntfy_topic_nutmon = {
        key = "ntfy_topic";
        mode = "0400";
        owner = "nutmon";
      };
      moobeldaja_db_password = {
        mode = "0440";
        owner = "ted";
        group = "container-www-data";
      };
      infra_wireguard_config = {
        mode = "0440";
        owner = "ted";
        group = "docker";
      };
      tailscale_auth_key = {
        mode = "0400";
        owner = "root";
        group = "root";
      };
      restic_password = {
        mode = "0400";
        owner = "root";
        group = "root";
      };
      home_assistant_token = {
        mode = "0440";
        owner = "ted";
        group = "docker";
      };
      b2_key_id = {
        mode = "0400";
        owner = "root";
        group = "root";
      };
      b2_application_key = {
        mode = "0400";
        owner = "root";
        group = "root";
      };
    };
  };

  # ZED is mail-oriented, so point the system sendmail wrapper at ntfy.
  services.mail.sendmailSetuidWrapper = {
    program = "sendmail";
    source = pkgs.writeShellScript "sendmail-via-ntfy" ''
      exec ${ntfyAlertCommand} "$(cat -)"
    '';
    owner = "root";
    group = "root";
  };

  environment.systemPackages = [
    pkgs.restic
    pkgs.sqlite
    (pkgs.writeShellScriptBin "ntfy-alert" ''
      #!/bin/sh
      set -euo pipefail
      topic=$(<"''${NTFY_TOPIC_FILE:-${config.sops.secrets.ntfy_topic.path}}")
      # Keeps retrying for about four minutes (exponential backoff).
      ${pkgs.curl}/bin/curl -sS --fail --max-time 15 --retry 8 --retry-all-errors -d "$(printf '%b' "$1")" "https://ntfy.sh/$topic" > /dev/null
    '')
    # smartd-specific wrapper that picks up $SMARTD_MESSAGE.
    (pkgs.writeShellScriptBin "ntfy-smartd" ''
      #!/bin/sh
      set -euo pipefail
      ${ntfyAlertCommand} "SMARTD:\n''${SMARTD_MESSAGE:-unknown}"
    '')
  ];

  services.smartd = {
    enable = true;
    autodetect = false;
    devices = builtins.map (i: {
      device = dasDiskById i;
      options =
        "-a " +                                 # Monitor everything.
        "-d sat " +                             # SAT layer.
        # Short: Sun @ 02:00. Long: first Monday of the month @ 01:00. The fields are regexes.
        "-s (S/../../7/02|L/../0[1-7]/1/01) " +
        "-m <nomail> " +                        # Dummy mail target, still required by smartd.
        "-M exec /run/current-system/sw/bin/ntfy-smartd";
    }) (builtins.genList (x: x) 5)
    ++ [
      {
        # System SSD.
        device = systemSsdById;
        options =
          "-a " +
          "-s (S/../../7/02|L/../0[1-7]/1/01) " +
          "-m <nomail> " +
          "-M exec /run/current-system/sw/bin/ntfy-smartd";
      }
    ];
  };

  # Shares the whole filesystem to guests as root, e.g.
  # smb://guest:guest@nuc.pinheiro.s3n.io/everything (unknown users become guest).
  services.samba = {
    enable = true;
    openFirewall = true;
    winbindd.enable = false;
    settings = {
      global = {
        "server role" = "standalone server";
        "map to guest" = "Bad User";
        # The module bans root by default, which would break "force user" below.
        "invalid users" = lib.mkForce [ ];
        "server min protocol" = "SMB2_10";
        "load printers" = "no";
        "disable spoolss" = "yes";
        "vfs objects" = "catia fruit streams_xattr";
        "fruit:time machine" = "yes";
        "fruit:delete_empty_adfiles" = "yes";
        "fruit:veto_appledouble" = "no";
        "fruit:wipe_intentionally_left_blank_rfork" = "yes";
      };
      Everything = {
        path = "/";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "yes";
        "force user" = "root";
        "force group" = "root";
        "create mask" = "0664";
        "force create mode" = "0664";
        "directory mask" = "0775";
        "force directory mode" = "0775";
        "veto files" = "/.apdisk/.DS_Store/.TemporaryItems/.Trashes/desktop.ini/ehthumbs.db/Network Trash Folder/Temporary Items/Thumbs.db/";
        "delete veto files" = "yes";
      };
    };
  };

  # ZFS support for the media pool.
  boot = {
    kernelModules = [ "zfs" ];
    supportedFilesystems = [ "zfs" ];
    zfs.forceImportRoot = false;
    # Cap the ARC at 6 GiB. The default is all RAM minus 1 GiB, which pushes the
    # containers into swap.
    kernelParams = [ "zfs.zfs_arc_max=${toString (6 * 1024 * 1024 * 1024)}" ];
  };

  networking.hostId = "1f666b7f";

  services.zfs = {
    zed.enableMail = true;
    zed.settings = {
      ZED_DEBUG_LOG = "/var/log/zed.log";
      ZED_EMAIL_ADDR = [ "root" ];
      ZED_NOTIFY_INTERVAL_SECS = "3600";
      ZED_LOG_EXECS = "YES";
      ZED_SYSLOG_PRIORITY = "daemon.info";
    };

    autoScrub = {
      enable = true;
      interval = "Mon *-*-08..14 01:00";
      pools = [ "mediapool" ];
    };
  };

  fileSystems."/mnt/mediapool" = {
    device = "mediapool";
    fsType = "zfs";
    # Boot should still succeed even if the pool is temporarily unavailable.
    options = [ "nofail" ];
  };
}
