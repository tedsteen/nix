# "Server health" Grafana dashboard: cooling, disks, ZFS, UPS, backups,
# connectivity and systemd for pinheiro-nuc. Generated here instead of kept as
# exported JSON so the queries stay readable and reviewable.
{ pkgs }:
let
  ds = { type = "prometheus"; uid = "prometheus"; };

  # DAS disks show up as usb-...-0:N and the system SSD as ata-...; give them
  # short names for legends and tables.
  diskName = expr:
    ''label_replace(label_replace(${expr}, "disk", "System SSD", "device", "ata-.*"), "disk", "DAS disk $1", "device", "usb-.*-0:([0-9]+)")'';
  smartRaw = attr: diskName ''smartctl_device_attribute{attribute_name="${attr}", attribute_value_type="raw"}'';

  target = { expr, legend ? "", ref ? "A", instant ? false, format ? "time_series" }: {
    datasource = ds;
    inherit expr instant format;
    range = !instant;
    legendFormat = legend;
    refId = ref;
  };

  thresholds = steps: {
    mode = "absolute";
    steps = map (s: { color = s.color; value = s.value or null; }) steps;
  };
  greenOnly = thresholds [ { color = "green"; } ];

  stat = { title, expr, x, y, w ? 4, h ? 4, unit ? "none", decimals ? null, steps ? null, mappings ? [ ], noValue ? null, description ? "", colorMode ? "background" }: {
    type = "stat";
    inherit title description;
    datasource = ds;
    gridPos = { inherit x y w h; };
    targets = [ (target { inherit expr; instant = true; }) ];
    fieldConfig = {
      defaults = {
        inherit unit mappings decimals;
        thresholds = if steps == null then greenOnly else thresholds steps;
        color.mode = "thresholds";
      } // (if noValue == null then { } else { inherit noValue; });
      overrides = [ ];
    };
    options = {
      reduceOptions = { calcs = [ "lastNotNull" ]; fields = ""; values = false; };
      inherit colorMode;
      graphMode = "none";
      textMode = "value";
      justifyMode = "center";
      orientation = "auto";
    };
  };

  timeseries = { title, targets, x, y, w ? 12, h ? 8, unit ? "none", min ? null, max ? null, overrides ? [ ], description ? "", stack ? false, steps ? null, interpolation ? "linear", noValue ? null, fill ? 10 }: {
    type = "timeseries";
    inherit title description;
    datasource = ds;
    gridPos = { inherit x y w h; };
    targets = map target targets;
    fieldConfig = {
      defaults = {
        inherit unit min max;
        color.mode = "palette-classic";
      } // (if noValue == null then { } else { inherit noValue; }) // {
        thresholds = if steps == null then greenOnly else thresholds steps;
        custom = {
          drawStyle = "line";
          lineWidth = 1;
          fillOpacity = if stack then 60 else fill;
          showPoints = "never";
          lineInterpolation = interpolation;
          spanNulls = false;
          stacking = { mode = if stack then "normal" else "none"; group = "A"; };
          thresholdsStyle.mode = if steps == null then "off" else "line";
        };
      };
      inherit overrides;
    };
    options = {
      legend = { displayMode = "list"; placement = "bottom"; showLegend = true; calcs = [ ]; };
      tooltip = { mode = "multi"; sort = "desc"; };
    };
  };

  row = { title, y }: {
    type = "row";
    inherit title;
    collapsed = false;
    gridPos = { x = 0; inherit y; w = 24; h = 1; };
    panels = [ ];
  };

  rightAxis = name: unit: {
    matcher = { id = "byName"; options = name; };
    properties = [
      { id = "custom.axisPlacement"; value = "right"; }
      { id = "unit"; value = unit; }
    ];
  };

  okMapping = okText: badText: [
    { type = "value"; options = {
        "1" = { text = okText; color = "green"; index = 0; };
        "0" = { text = badText; color = "red"; index = 1; };
      }; }
  ];

  # zfs_exporter's health enum.
  poolHealthMapping = [
    { type = "value"; options = {
        "0" = { text = "ONLINE"; color = "green"; index = 0; };
        "1" = { text = "DEGRADED"; color = "orange"; index = 1; };
        "2" = { text = "FAULTED"; color = "red"; index = 2; };
        "3" = { text = "OFFLINE"; color = "red"; index = 3; };
        "4" = { text = "UNAVAIL"; color = "red"; index = 4; };
        "5" = { text = "REMOVED"; color = "red"; index = 5; };
        "6" = { text = "SUSPENDED"; color = "red"; index = 6; };
      }; }
  ];

  smartErrorAttrs = "Reallocated_Sector_Ct|Reallocated_Event_Count|Current_Pending_Sector|Offline_Uncorrectable|Reported_Uncorrect|UDMA_CRC_Error_Count|Command_Timeout";
  smartErrors = ''smartctl_device_attribute{attribute_name=~"${smartErrorAttrs}", attribute_value_type="raw"}'';

  cpuTemp = ''node_hwmon_temp_celsius{chip="platform_coretemp_0", sensor="temp1"}'';
  allDiskTemps = diskName ''smartctl_device_temperature{temperature_type="current"}'';
  dasDiskTemps = diskName ''smartctl_device_temperature{temperature_type="current", device=~"usb-.*"}'';

  smartTable = {
    type = "table";
    title = "SMART: every disk";
    description = "Any non-zero error counter is worth a look. Raw read/seek error rates are left out: on Seagate disks they are packed counters, not errors.";
    datasource = ds;
    gridPos = { x = 0; y = 27; w = 24; h = 8; };
    targets = [
      (target { ref = "A"; instant = true; format = "table"; expr = diskName "smartctl_device_smart_status"; })
      (target { ref = "B"; instant = true; format = "table"; expr = diskName ''smartctl_device_temperature{temperature_type="current"}''; })
      (target { ref = "C"; instant = true; format = "table"; expr = diskName "smartctl_device_power_on_seconds / 3600"; })
      (target { ref = "D"; instant = true; format = "table"; expr = smartRaw "Reallocated_Sector_Ct"; })
      (target { ref = "E"; instant = true; format = "table"; expr = smartRaw "Current_Pending_Sector"; })
      (target { ref = "F"; instant = true; format = "table"; expr = smartRaw "Offline_Uncorrectable"; })
      (target { ref = "G"; instant = true; format = "table"; expr = smartRaw "Reported_Uncorrect"; })
      (target { ref = "H"; instant = true; format = "table"; expr = smartRaw "UDMA_CRC_Error_Count"; })
      (target { ref = "I"; instant = true; format = "table"; expr = smartRaw "Command_Timeout"; })
      (target { ref = "J"; instant = true; format = "table"; expr = diskName ''smartctl_device_error_log_count{error_log_type="summary"}''; })
    ];
    transformations = [
      { id = "joinByField"; options = { byField = "disk"; mode = "outer"; }; }
      { id = "organize"; options = {
          excludeByName = { };
          includeByName = {
            disk = true;
            "Value #A" = true; "Value #B" = true; "Value #C" = true; "Value #D" = true; "Value #E" = true;
            "Value #F" = true; "Value #G" = true; "Value #H" = true; "Value #I" = true; "Value #J" = true;
          };
          indexByName = {
            disk = 0; "Value #A" = 1; "Value #B" = 2; "Value #C" = 3; "Value #D" = 4; "Value #E" = 5;
            "Value #F" = 6; "Value #G" = 7; "Value #H" = 8; "Value #I" = 9; "Value #J" = 10;
          };
          renameByName = {
            disk = "Disk";
            "Value #A" = "SMART";
            "Value #B" = "Temp";
            "Value #C" = "Power-on hours";
            "Value #D" = "Reallocated";
            "Value #E" = "Pending";
            "Value #F" = "Offline uncorrectable";
            "Value #G" = "Reported uncorrect";
            "Value #H" = "CRC errors";
            "Value #I" = "Command timeouts";
            "Value #J" = "Error log entries";
          };
        }; }
      { id = "sortBy"; options = { sort = [ { field = "Disk"; } ]; }; }
    ];
    fieldConfig = {
      defaults = {
        thresholds = thresholds [ { color = "green"; } { color = "red"; value = 1; } ];
        custom = { align = "center"; cellOptions.type = "color-text"; };
      };
      overrides = [
        { matcher = { id = "byName"; options = "Disk"; }; properties = [ { id = "custom.cellOptions"; value.type = "auto"; } { id = "custom.align"; value = "left"; } ]; }
        { matcher = { id = "byName"; options = "SMART"; }; properties = [ { id = "mappings"; value = okMapping "PASSED" "FAILED"; } { id = "custom.cellOptions"; value.type = "color-background"; } ]; }
        { matcher = { id = "byName"; options = "Temp"; }; properties = [ { id = "unit"; value = "celsius"; } { id = "thresholds"; value = thresholds [ { color = "green"; } { color = "orange"; value = 45; } { color = "red"; value = 50; } ]; } ]; }
        { matcher = { id = "byName"; options = "Power-on hours"; }; properties = [ { id = "decimals"; value = 0; } { id = "custom.cellOptions"; value.type = "auto"; } ]; }
      ];
    };
    options = { showHeader = true; cellHeight = "sm"; footer.show = false; };
  };

  failedUnitsTable = {
    type = "table";
    title = "Failed systemd units";
    datasource = ds;
    gridPos = { x = 12; y = 73; w = 12; h = 7; };
    targets = [ (target { instant = true; format = "table"; expr = ''node_systemd_unit_state{state="failed"} == 1''; }) ];
    transformations = [
      { id = "organize"; options = { includeByName = { name = true; }; renameByName = { name = "Unit"; }; }; }
    ];
    fieldConfig = { defaults = { custom.align = "left"; noValue = "No failed units"; }; overrides = [ ]; };
    options = { showHeader = true; cellHeight = "sm"; footer.show = false; };
  };

  panels = [
    # ── Overview ────────────────────────────────────────────────────────
    (row { title = "Overview"; y = 0; })
    (stat { title = "CPU temperature"; expr = cpuTemp; x = 0; y = 1; unit = "celsius";
            steps = [ { color = "green"; } { color = "orange"; value = 75; } { color = "red"; value = 90; } ]; })
    (stat { title = "CPU throttling, last 24h"; expr = "sum(increase(node_cpu_package_throttles_total[24h]))"; x = 4; y = 1;
            unit = "short"; decimals = 0;
            description = "Times the CPU slowed itself down because it was too hot or hit its power limit.";
            steps = [ { color = "green"; } { color = "orange"; value = 1; } { color = "red"; value = 10000; } ]; })
    (stat { title = "Hottest DAS disk"; expr = "max(${dasDiskTemps})"; x = 8; y = 1; unit = "celsius";
            steps = [ { color = "green"; } { color = "orange"; value = 45; } { color = "red"; value = 50; } ]; })
    (stat { title = "SMART health"; expr = "min(smartctl_device_smart_status)"; x = 12; y = 1;
            mappings = okMapping "All PASSED" "A disk FAILED"; noValue = "No data"; })
    (stat { title = "ZFS pool"; expr = "max(zfs_pool_health)"; x = 16; y = 1; mappings = poolHealthMapping; })
    (stat { title = "ZFS pool used"; expr = "sum(zfs_pool_allocated_bytes) / sum(zfs_pool_size_bytes)"; x = 20; y = 1;
            unit = "percentunit"; decimals = 1;
            steps = [ { color = "green"; } { color = "orange"; value = 0.8; } { color = "red"; value = 0.9; } ]; })
    (stat { title = "Power source"; expr = ''max(network_ups_tools_ups_status{flag="OB"})''; x = 0; y = 5;
            mappings = [ { type = "value"; options = {
              "0" = { text = "Mains"; color = "green"; index = 0; };
              "1" = { text = "ON BATTERY"; color = "red"; index = 1; };
            }; } ];
            noValue = "UPS not reachable";
            steps = [ { color = "red"; } ]; })
    (stat { title = "UPS battery"; expr = "network_ups_tools_battery_charge"; x = 4; y = 5; unit = "percent";
            steps = [ { color = "red"; } { color = "orange"; value = 40; } { color = "green"; value = 80; } ]; })
    (stat { title = "Since last backup snapshot"; expr = "time() - backup_last_snapshot_timestamp_seconds"; x = 8; y = 5; unit = "s";
            noValue = "No run recorded yet";
            description = "The nightly restic snapshot to B2 (02:30). Steps that fail still let the snapshot save; see the Backups row.";
            steps = [ { color = "transparent"; } { color = "green"; value = 0; } { color = "orange"; value = 108000; } { color = "red"; value = 194400; } ]; })
    (stat { title = "Failed systemd units"; expr = ''count(node_systemd_unit_state{state="failed"} == 1) or vector(0)''; x = 12; y = 5;
            steps = [ { color = "green"; } { color = "red"; value = 1; } ]; })
    (stat { title = "Internet"; expr = ''max(probe_success{probe!="dns"})''; x = 16; y = 5;
            mappings = okMapping "Up" "DOWN"; noValue = "No data"; })
    (stat { title = "Uptime"; expr = "time() - node_boot_time_seconds"; x = 20; y = 5; unit = "s"; decimals = 1; })

    # ── CPU & cooling ───────────────────────────────────────────────────
    (row { title = "CPU and cooling"; y = 9; })
    (timeseries { title = "CPU temperature and load"; x = 0; y = 10; w = 12; unit = "celsius";
      description = "The CPU sits at about 95 °C when it can't shed heat fast enough, and throttles there.";
      targets = [
        { expr = cpuTemp; legend = "Package temperature"; ref = "A"; }
        { expr = ''100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}[$__rate_interval])))''; legend = "CPU busy"; ref = "B"; }
      ];
      overrides = [ (rightAxis "CPU busy" "percent") ];
      steps = [ { color = "transparent"; } { color = "red"; value = 95; } ]; })
    (timeseries { title = "Throttle events per minute"; x = 12; y = 10; w = 6; unit = "short";
      targets = [
        { expr = "sum(rate(node_cpu_package_throttles_total[$__rate_interval])) * 60"; legend = "Package"; ref = "A"; }
        { expr = "sum(rate(node_cpu_core_throttles_total[$__rate_interval])) * 60"; legend = "Cores (sum)"; ref = "B"; }
      ]; })
    (timeseries { title = "CPU power and clock"; x = 18; y = 10; w = 6; unit = "watt";
      targets = [
        { expr = "rate(node_rapl_package_joules_total[$__rate_interval])"; legend = "Package power"; ref = "A"; }
        { expr = "avg(node_cpu_scaling_frequency_hertz)"; legend = "Avg clock"; ref = "B"; }
      ];
      overrides = [ (rightAxis "Avg clock" "hertz") ]; })

    # ── Disks ───────────────────────────────────────────────────────────
    (row { title = "Disks"; y = 18; })
    (timeseries { title = "Disk temperatures"; x = 0; y = 19; w = 16; h = 8; unit = "celsius";
      targets = [ { expr = allDiskTemps; legend = "{{disk}}"; } ];
      steps = [ { color = "transparent"; } { color = "orange"; value = 45; } { color = "red"; value = 50; } ]; })
    (stat { title = "Disk temperature spread"; expr = "max(${dasDiskTemps}) - min(${dasDiskTemps})"; x = 16; y = 19; w = 8; h = 8; unit = "celsius";
            description = "Spread between the hottest and coolest disk. A growing spread points at a blocked slot or a failing fan.";
            steps = [ { color = "green"; } { color = "orange"; value = 8; } { color = "red"; value = 12; } ]; })
    smartTable
    (timeseries { title = "SMART error counters over time"; x = 0; y = 35; w = 12; min = 0; interpolation = "stepAfter";
      description = "Reallocated, pending and uncorrectable sectors, CRC errors and command timeouts. Only counters that are above zero somewhere in the time range are drawn, so an empty panel is good news.";
      noValue = "No error counters above zero";
      targets = [ { expr = diskName "${smartErrors} and on (device, attribute_name) (max_over_time(${smartErrors}[$__range] @ end()) > 0)"; legend = "{{disk}}: {{attribute_name}}"; } ]; })
    (timeseries { title = "SMART attribute per disk: $smart_attribute"; x = 12; y = 35; w = 12; fill = 0;
      description = "Pick any SMART attribute (raw value) in the dropdown at the top. Seagate packs extra data into some raw values (Raw_Read_Error_Rate, Seek_Error_Rate, Head_Flying_Hours), so those look huge and aren't error counts.";
      targets = [ { expr = diskName ''smartctl_device_attribute{attribute_name="$smart_attribute", attribute_value_type="raw"}''; legend = "{{disk}}"; } ]; })

    # ── ZFS ─────────────────────────────────────────────────────────────
    (row { title = "ZFS"; y = 43; })
    (timeseries { title = "Pool usage"; x = 0; y = 44; w = 12; unit = "bytes"; min = 0;
      targets = [
        { expr = "zfs_pool_allocated_bytes"; legend = "{{pool}} used"; ref = "A"; }
        { expr = "zfs_pool_size_bytes"; legend = "{{pool}} size"; ref = "B"; }
      ]; })
    (timeseries { title = "ARC size and hit rate"; x = 12; y = 44; w = 12; unit = "bytes"; min = 0;
      targets = [
        { expr = "node_zfs_arc_size"; legend = "ARC size"; ref = "A"; }
        { expr = "rate(node_zfs_arc_hits[$__rate_interval]) / (rate(node_zfs_arc_hits[$__rate_interval]) + rate(node_zfs_arc_misses[$__rate_interval]))"; legend = "Hit rate"; ref = "B"; }
      ];
      overrides = [ (rightAxis "Hit rate" "percentunit") ]; })

    # ── UPS ─────────────────────────────────────────────────────────────
    (row { title = "UPS and power"; y = 52; })
    (timeseries { title = "Battery"; x = 0; y = 53; w = 8; unit = "percent"; min = 0;
      targets = [
        { expr = "network_ups_tools_battery_charge"; legend = "Charge"; ref = "A"; }
        { expr = "network_ups_tools_battery_runtime"; legend = "Runtime"; ref = "B"; }
      ];
      overrides = [
        (rightAxis "Runtime" "s")
        { matcher = { id = "byName"; options = "Charge"; }; properties = [ { id = "max"; value = 100; } ]; }
      ]; })
    (timeseries { title = "Power drawn through the UPS"; x = 8; y = 53; w = 8; unit = "watt"; min = 0;
      description = "Everything plugged into the UPS (NUC, DAS, and anything else on it).";
      targets = [
        { expr = "network_ups_tools_ups_realpower"; legend = "UPS output"; ref = "A"; }
        { expr = "rate(node_rapl_package_joules_total[$__rate_interval])"; legend = "of which CPU package"; ref = "B"; }
      ]; })
    {
      type = "state-timeline";
      title = "UPS status";
      datasource = ds;
      gridPos = { x = 16; y = 53; w = 8; h = 8; };
      targets = [ (target { expr = ''network_ups_tools_ups_status{flag=~"OL|OB|LB|CHRG|DISCHRG|FSD"}''; legend = "{{flag}}"; }) ];
      fieldConfig = {
        defaults = {
          color.mode = "thresholds";
          thresholds = thresholds [ { color = "transparent"; } { color = "blue"; value = 1; } ];
          mappings = [ { type = "value"; options = { "0" = { text = " "; index = 0; }; "1" = { text = "yes"; index = 1; }; }; } ];
        };
        overrides = map (flag: {
          matcher = { id = "byName"; options = flag; };
          properties = [ { id = "thresholds"; value = thresholds [ { color = "transparent"; } { color = "red"; value = 1; } ]; } ];
        }) [ "OB" "LB" "FSD" ];
      };
      options = { showValue = "never"; mergeValues = true; rowHeight = 0.8; legend.showLegend = false; };
    }

    # ── Backups ─────────────────────────────────────────────────────────
    (row { title = "Backups"; y = 61; })
    (stat { title = "Last run"; expr = "backup_last_exit_code"; x = 0; y = 62; w = 6;
            mappings = [
              { type = "value"; options."0" = { text = "Succeeded"; color = "green"; index = 0; }; }
              { type = "range"; options = { from = 1; to = 255; result = { text = "Failed"; color = "red"; index = 1; }; }; }
            ];
            steps = [ { color = "transparent"; } ];
            noValue = "No run recorded yet"; })
    (stat { title = "Failed steps in last run"; expr = "backup_last_failed_steps"; x = 6; y = 62; w = 6;
            steps = [ { color = "transparent"; } { color = "green"; value = 0; } { color = "red"; value = 1; } ]; noValue = "No run recorded yet"; })
    (stat { title = "Last run took"; expr = "backup_last_duration_seconds"; x = 12; y = 62; w = 6; unit = "s"; noValue = "No run recorded yet"; colorMode = "none"; })
    (stat { title = "Added to B2 last run"; expr = "backup_last_data_added_bytes"; x = 18; y = 62; w = 6; unit = "bytes"; noValue = "No run recorded yet"; colorMode = "none";
            description = "New data in the snapshot before restic's compression."; })
    (timeseries { title = "Backup size per night"; x = 0; y = 66; w = 24; h = 6; unit = "bytes"; min = 0;
      targets = [
        { expr = "backup_last_processed_bytes"; legend = "Backed up (read)"; ref = "A"; }
        { expr = "backup_last_data_added_bytes"; legend = "New data added"; ref = "B"; }
      ]; })

    # ── Network & services ──────────────────────────────────────────────
    (row { title = "Connectivity and services"; y = 72; })
    (timeseries { title = "Probe latency"; x = 0; y = 73; w = 12; h = 7; unit = "s"; min = 0;
      description = "TCP connects to public resolvers, and a DNS lookup through the system resolver. A gap means the probe failed.";
      targets = [ { expr = "probe_duration_seconds and probe_success == 1"; legend = "{{probe}} ({{target}})"; } ]; })
    failedUnitsTable
  ];
in
pkgs.writeText "server-health.json" (builtins.toJSON {
  uid = "pinheiro-server-health";
  title = "Server health";
  description = "Cooling, disks, ZFS, UPS, backups and connectivity for pinheiro-nuc.";
  tags = [ "pinheiro" "hardware" ];
  editable = false;
  schemaVersion = 39;
  version = 1;
  refresh = "1m";
  time = { from = "now-7d"; to = "now"; };
  timezone = "browser";
  graphTooltip = 1;
  templating.list = [
    {
      type = "query";
      name = "smart_attribute";
      label = "SMART attribute";
      datasource = ds;
      definition = ''label_values(smartctl_device_attribute{attribute_value_type="raw"}, attribute_name)'';
      query = {
        query = ''label_values(smartctl_device_attribute{attribute_value_type="raw"}, attribute_name)'';
        refId = "PrometheusVariableQueryEditor-VariableQuery";
      };
      refresh = 1;
      sort = 1;
      multi = false;
      includeAll = false;
      current = { text = "Reallocated_Sector_Ct"; value = "Reallocated_Sector_Ct"; };
    }
  ];
  annotations.list = [ ];
  inherit panels;
})
