#!/usr/bin/env bash
set -euo pipefail
exec docker compose -f /opt/jellyfin/docker-compose.yml logs -f "$@"
