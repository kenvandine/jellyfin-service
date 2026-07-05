#!/usr/bin/env bash
set -euo pipefail
systemctl --no-pager status jellyfin.service
echo
docker compose -f /opt/jellyfin/docker-compose.yml ps
