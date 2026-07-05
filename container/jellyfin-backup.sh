#!/usr/bin/env bash
# Backs up the Jellyfin config directory (library metadata, users,
# plugins, settings) to a timestamped tarball, then prunes old backups.
set -euo pipefail

ENV_FILE="/opt/jellyfin/.env"
if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  set +a
fi

JELLYFIN_CONFIG_DIR="${JELLYFIN_CONFIG_DIR:-/srv/jellyfin/config}"
BACKUP_DIR="${BACKUP_DIR:-/srv/jellyfin/backups}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"

log() { echo "[$(date -Iseconds)] $*"; }

mkdir -p "$BACKUP_DIR"
timestamp="$(date +%Y%m%d-%H%M%S)"
dest="$BACKUP_DIR/jellyfin-config-${timestamp}.tar.gz"

log "Starting backup of $JELLYFIN_CONFIG_DIR -> $dest"
tar -czf "$dest" -C "$(dirname "$JELLYFIN_CONFIG_DIR")" "$(basename "$JELLYFIN_CONFIG_DIR")"
log "Backup complete: $(du -h "$dest" | cut -f1)"

log "Pruning backups older than ${BACKUP_RETENTION_DAYS} days in $BACKUP_DIR"
find "$BACKUP_DIR" -maxdepth 1 -name 'jellyfin-config-*.tar.gz' -mtime "+${BACKUP_RETENTION_DAYS}" -print -delete
