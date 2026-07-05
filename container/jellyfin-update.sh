#!/usr/bin/env bash
# Pulls the latest Jellyfin image and recreates the container if it
# changed. Takes a backup first so an update can always be rolled back.
set -euo pipefail

log() { echo "[$(date -Iseconds)] $*"; }

cd /opt/jellyfin

log "Taking pre-update backup"
/usr/local/bin/jellyfin-backup

log "Pulling latest Jellyfin image"
docker compose pull

before="$(docker inspect --format '{{.Image}}' jellyfin 2>/dev/null || true)"
docker compose up -d
after="$(docker inspect --format '{{.Image}}' jellyfin 2>/dev/null || true)"

if [[ "$before" != "$after" ]]; then
  log "Jellyfin updated (image ${before:-none} -> ${after})"
else
  log "Jellyfin already up to date"
fi

log "Pruning dangling images"
docker image prune -f >/dev/null
