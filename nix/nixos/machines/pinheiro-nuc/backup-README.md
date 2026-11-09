# Backup

A systemd service `backup-pinheiro` runs nightly at 02:30 and backs up all Docker
services to Backblaze B2 (bucket `pinheiro-backup`) using restic.

If the run fails, `notify-failure@` sends an ntfy alert with the last log lines.
Full output is in the journal:

```sh
journalctl -u backup-pinheiro -n 100
```

## Setup

Secrets live in sops:

```sh
sops nix/nixos/machines/pinheiro-nuc/secrets.yaml
```

| Key | Value |
|-----|-------|
| `restic_password` | A strong password for the restic repository |
| `home_assistant_token` | A long-lived access token from HA: Settings → System → Long-Lived Access Tokens |
| `b2_key_id` | Backblaze B2 application key ID |
| `b2_application_key` | Backblaze B2 application key |

The script initialises the restic repository on first run if it doesn't exist.

## What's backed up

See `scripts/backup.sh` for the full list.

## Restore

```sh
sudo bash -c '
  export RESTIC_PASSWORD_FILE=/run/secrets/restic_password
  export B2_ACCOUNT_ID=$(cat /run/secrets/b2_key_id)
  export B2_ACCOUNT_KEY=$(cat /run/secrets/b2_application_key)
  restic -r b2:pinheiro-backup: snapshots
  restic -r b2:pinheiro-backup: restore latest --target /tmp/restore
'
```
