set -euo pipefail

STAGING="/var/backups/staging"
RESTIC_REPO="b2:pinheiro-backup:"
VOLUMES="/var/lib/docker/volumes"
export RESTIC_PASSWORD_FILE="${RESTIC_PASSWORD_FILE:-/run/secrets/restic_password}"
export B2_ACCOUNT_ID="${B2_ACCOUNT_ID:-}"
export B2_ACCOUNT_KEY="${B2_ACCOUNT_KEY:-}"
HA_TOKEN="${HA_TOKEN:-/run/secrets/home_assistant_token}"

mkdir -p "$STAGING"
# Start from an empty staging dir. A failed run never reaches the cleanup at
# the end, and copying into leftovers keeps files the apps have since deleted.
rm -rf "${STAGING:?}"/*
NOW=$(date +%Y%m%d-%H%M%S)

# A failed step is recorded and the rest still runs. The unit fails at the end
# (after the snapshot is saved) so the ntfy alert names what's missing.
failures=()
fail() { echo "  FAILED: $1"; failures+=("$1"); }

# Consistent copy of a live SQLite DB (handles WAL; safe while the app runs).
sqlite_backup() {
  local src="$1" dest="$2" name="$3"
  if [ ! -f "$src" ]; then fail "$name: $src not found"; return; fi
  mkdir -p "$(dirname "$dest")"
  sqlite3 "$src" ".backup '$dest'" || fail "$name: sqlite backup of $src"
}

container_running() { docker ps --format '{{.Names}}' | grep -qx "$1"; }

echo "[$NOW] === Starting backup ==="

# ─── Home Assistant ──────────────────────────────────
# backup.create returns once the backup is written. Copy only the newest one
# off-site, and keep a week of them locally (HA never prunes these itself).
ha_backups="$VOLUMES/automation_hass_config/_data/backups"
echo "Creating HA backup..."
if [ ! -f "$HA_TOKEN" ]; then
  fail "home-assistant: token $HA_TOKEN missing"
elif curl -sSf --max-time 1800 -X POST http://localhost:18123/api/services/backup/create \
       -H "Authorization: Bearer $(cat "$HA_TOKEN")" \
       -H "Content-Type: application/json" \
       -d '{}' > /dev/null; then
  latest=$(ls -t "$ha_backups"/*.tar 2>/dev/null | head -1 || true)
  if [ -n "$latest" ]; then
    mkdir -p "$STAGING/home-assistant"
    cp "$latest" "$STAGING/home-assistant/"
    echo "  HA: $(basename "$latest") ($(du -sh "$latest" | cut -f1))"
  else
    fail "home-assistant: backup created but no .tar in $ha_backups"
  fi
  find "$ha_backups" -maxdepth 1 -name '*.tar' -mtime +7 -print -delete \
    | sed 's/^/  pruned local HA backup: /'
else
  fail "home-assistant: backup.create API call"
fi

# ─── MariaDB (lab) ───────────────────────────────────
echo "Dumping lab MariaDB..."
if container_running lab-moobeldaja-db-1; then
  mkdir -p "$STAGING/mariadb"
  docker exec -e MYSQL_PWD="$(cat /run/secrets/moobeldaja_db_password)" lab-moobeldaja-db-1 \
    mariadb-dump --single-transaction --quick --user=wordpress wordpress \
    | gzip > "$STAGING/mariadb/lab-moobeldaja-db-1-$NOW.sql.gz" \
    || fail "mariadb: dump"
else
  fail "mariadb: lab-moobeldaja-db-1 not running"
fi

# ─── *Arr: live DB + config, plus the apps' own backup zips ──
# The zips are what the apps' "restore backup" UI takes, but they're only
# written every 7 days by default, so also take tonight's DB.
for arr in radarr sonarr prowlarr; do
  echo "Backing up $arr..."
  vol="$VOLUMES/tedflix_${arr}_config/_data"
  sqlite_backup "$vol/$arr.db" "$STAGING/$arr/live/$arr.db" "$arr"
  cp "$vol/config.xml" "$STAGING/$arr/live/" || fail "$arr: config.xml"
  if [ -d "$vol/Backups" ]; then
    cp -a "$vol/Backups/." "$STAGING/$arr/" || fail "$arr: Backups dir"
  fi
done

# ─── Bazarr (writes its own backup zip daily) ───────
echo "Backing up Bazarr..."
bazarr_backup="$VOLUMES/tedflix_bazarr_config/_data/backup"
if [ -d "$bazarr_backup" ] && [ -n "$(ls -A "$bazarr_backup")" ]; then
  mkdir -p "$STAGING/bazarr"
  cp -a "$bazarr_backup/." "$STAGING/bazarr/" || fail "bazarr: backup dir"
else
  fail "bazarr: no backups in $bazarr_backup"
fi

# ─── Seerr ──────────────────────────────────────────
echo "Backing up Seerr..."
seerr_vol="$VOLUMES/tedflix_seerr_config/_data"
sqlite_backup "$seerr_vol/db/db.sqlite3" "$STAGING/seerr/db.sqlite3" seerr
cp "$seerr_vol/settings.json" "$STAGING/seerr/" || fail "seerr: settings.json"

# ─── Plex (library DB + preferences only) ───────────
echo "Backing up Plex library DB and preferences..."
plex_vol="$VOLUMES/tedflix_plex_config/_data/Library/Application Support/Plex Media Server"
sqlite_backup "$plex_vol/Plug-in Support/Databases/com.plexapp.plugins.library.db" \
  "$STAGING/plex/com.plexapp.plugins.library.db" plex
cp "$plex_vol/Preferences.xml" "$STAGING/plex/" || fail "plex: Preferences.xml"

# ─── Screen time (lab) ──────────────────────────────
echo "Backing up screentime..."
sqlite_backup "$VOLUMES/lab_screentime_data/_data/screentime.sqlite" \
  "$STAGING/screentime/screentime.sqlite" screentime

# ─── Minecraft world ────────────────────────────────
# The server is disabled, but the world is kept. Skip server jars/libraries,
# which are re-downloaded on start.
mc_vol="$VOLUMES/lab_minecraft_data/_data"
if [ -d "$mc_vol/world" ]; then
  echo "Backing up Minecraft world..."
  if container_running lab-minecraft-1; then
    docker exec lab-minecraft-1 rcon-cli save-all flush > /dev/null || true
    sleep 2
  fi
  mkdir -p "$STAGING/minecraft"
  ( cd "$mc_vol" && cp -a world *.json *.properties "$STAGING/minecraft/" ) \
    || fail "minecraft: world copy"
fi

# ─── Docker volume data dirs (configs) ──────────────
echo "Backing up config volumes..."
for vol in infra_traefik_letsencrypt \
            automation_mosquitto_data automation_nodered_data \
            tedflix_transmission_config lab_moobeldaja_wordpress; do
  volpath="$VOLUMES/$vol/_data"
  if [ -d "$volpath" ]; then
    mkdir -p "$STAGING/volumes/$vol"
    cp -a "$volpath/." "$STAGING/volumes/$vol/" || fail "volume $vol"
    echo "  $vol: $(du -sh "$volpath" | cut -f1)"
  else
    fail "volume $vol: not found"
  fi
done

# ─── Grafana (UI-made dashboards/settings only) ─────
# The rest of otel-lgtm-data is telemetry (Prometheus, Loki, Pyroscope) and
# Grafana plugins, which aren't worth restoring.
echo "Backing up Grafana database..."
sqlite_backup "$VOLUMES/otel-lgtm-data/_data/grafana/data/grafana.db" \
  "$STAGING/grafana/grafana.db" grafana

echo "Staged:"
du -sh "$STAGING"/* 2>/dev/null | sed "s|$STAGING/|  |" || true

# ─── Init restic if first run ───────────────────────
# Exit code 10 means the repository does not exist. Any other failure
# (auth, network, storage cap) must abort with restic's own error visible,
# not be mistaken for "needs init".
echo "Checking restic repository..."
rc=0
restic -r "$RESTIC_REPO" --no-lock cat config > /dev/null || rc=$?
if [ "$rc" -eq 10 ]; then
  echo "Initialising restic repository..."
  restic -r "$RESTIC_REPO" init
elif [ "$rc" -ne 0 ]; then
  echo "restic repository check failed (exit $rc), aborting"
  exit "$rc"
fi

# ─── Run restic ─────────────────────────────────────
echo "Running restic backup..."
restic -r "$RESTIC_REPO" backup "$STAGING" \
  --tag "pinheiro" --tag "nightly" --verbose \
  --limit-upload 12000 --stuck-request-timeout 5m  # KiB/s, ~100 Mbit/s

echo "[$(date +%Y%m%d-%H%M%S)] === Backup complete ==="
echo "Staging size: $(du -sh $STAGING | cut -f1)"
rm -rf "${STAGING:?}"/*

# ─── Prune old snapshots ────────────────────────────
echo "Pruning old snapshots..."
restic -r "$RESTIC_REPO" forget \
  --keep-daily 7 --keep-weekly 2 --keep-monthly 1 \
  --prune

if [ "${#failures[@]}" -gt 0 ]; then
  echo "Snapshot saved, but ${#failures[@]} step(s) failed:"
  printf '  - %s\n' "${failures[@]}"
  exit 1
fi
