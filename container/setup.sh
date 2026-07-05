#!/usr/bin/env bash
# Runs inside the LXD container. Installs Docker, deploys Jellyfin via
# Docker Compose, and installs the systemd service + backup/update timers.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
set -a
# shellcheck source=/dev/null
source ./config.env
set +a

PUID="${PUID:-1000}"
PGID="${PGID:-1000}"

export DEBIAN_FRONTEND=noninteractive

echo "==> Installing prerequisites"
apt-get update
apt-get install -y ca-certificates curl gnupg tar

if ! command -v docker >/dev/null 2>&1; then
  echo "==> Installing Docker Engine"
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
else
  echo "==> Docker already installed, skipping"
fi

systemctl enable --now docker

if [[ -n "${MDNS_HOSTNAME:-}" ]]; then
  echo "==> Configuring mDNS advertising as ${MDNS_HOSTNAME}.local"
  apt-get install -y avahi-daemon avahi-utils libnss-mdns
  hostnamectl set-hostname "${MDNS_HOSTNAME}"
  if grep -q '^host-name=' /etc/avahi/avahi-daemon.conf; then
    sed -i "s/^host-name=.*/host-name=${MDNS_HOSTNAME}/" /etc/avahi/avahi-daemon.conf
  elif grep -q '^#host-name=' /etc/avahi/avahi-daemon.conf; then
    sed -i "s/^#host-name=.*/host-name=${MDNS_HOSTNAME}/" /etc/avahi/avahi-daemon.conf
  else
    sed -i "/\[server\]/a host-name=${MDNS_HOSTNAME}" /etc/avahi/avahi-daemon.conf
  fi
  sed "s/__WEB_PORT__/${WEB_PORT:-80}/" avahi-jellyfin.service > /etc/avahi/services/jellyfin.service
  chmod 0644 /etc/avahi/services/jellyfin.service
  systemctl enable avahi-daemon
  systemctl restart avahi-daemon
else
  echo "==> MDNS_HOSTNAME not set, skipping mDNS setup"
fi

echo "==> Creating Jellyfin directories"
mkdir -p "$JELLYFIN_CONFIG_DIR" "$JELLYFIN_CACHE_DIR" "$JELLYFIN_MEDIA_DIR" "$BACKUP_DIR"
chown -R "${PUID}:${PGID}" "$JELLYFIN_CONFIG_DIR" "$JELLYFIN_CACHE_DIR" "$BACKUP_DIR"

echo "==> Deploying Docker Compose stack to /opt/jellyfin"
mkdir -p /opt/jellyfin
cp docker-compose.yml /opt/jellyfin/docker-compose.yml
cp nginx-default.conf.template /opt/jellyfin/nginx-default.conf.template
grep -v '^#' config.env | grep '=' > /opt/jellyfin/.env

echo "==> Installing management scripts to /usr/local/bin"
install -m 0755 jellyfin-start.sh /usr/local/bin/jellyfin-start
install -m 0755 jellyfin-stop.sh /usr/local/bin/jellyfin-stop
install -m 0755 jellyfin-status.sh /usr/local/bin/jellyfin-status
install -m 0755 jellyfin-logs.sh /usr/local/bin/jellyfin-logs
install -m 0755 jellyfin-backup.sh /usr/local/bin/jellyfin-backup
install -m 0755 jellyfin-update.sh /usr/local/bin/jellyfin-update

echo "==> Installing systemd units"
install -m 0644 jellyfin.service /etc/systemd/system/jellyfin.service
install -m 0644 jellyfin-backup.service /etc/systemd/system/jellyfin-backup.service
install -m 0644 jellyfin-backup.timer /etc/systemd/system/jellyfin-backup.timer
install -m 0644 jellyfin-update.service /etc/systemd/system/jellyfin-update.service
install -m 0644 jellyfin-update.timer /etc/systemd/system/jellyfin-update.timer

systemctl daemon-reload
systemctl enable --now jellyfin.service
systemctl enable --now jellyfin-backup.timer
systemctl enable --now jellyfin-update.timer

echo "==> Setup complete"
systemctl --no-pager status jellyfin.service || true
