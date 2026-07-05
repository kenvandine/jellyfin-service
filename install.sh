#!/usr/bin/env bash
# Creates an LXD container with a LAN-reachable IP and deploys Jellyfin
# into it via Docker Compose, systemd units, and backup/update timers.
#
# Run this on the LXD host. Safe to re-run: it will reuse an existing
# container and re-sync the deployment files/services.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${1:-$SCRIPT_DIR/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "Config file not found: $CONFIG_FILE" >&2
  echo "Copy config.env.example to config.env and edit it first." >&2
  exit 1
fi

set -a
# shellcheck source=/dev/null
source "$CONFIG_FILE"
set +a

: "${CONTAINER_NAME:?config.env: CONTAINER_NAME is required}"
: "${LXD_IMAGE:?config.env: LXD_IMAGE is required}"
: "${NETWORK_MODE:?config.env: NETWORK_MODE is required}"

if ! command -v lxc >/dev/null 2>&1; then
  echo "lxc (LXD client) not found. Install LXD first, e.g.: sudo snap install lxd && sudo lxd init" >&2
  exit 1
fi

if ! lxc info >/dev/null 2>&1; then
  echo "Could not talk to the LXD daemon. Has 'lxd init' been run, and are you in the 'lxd' group?" >&2
  exit 1
fi

if [[ "$NETWORK_MODE" == "macvlan" ]]; then
  if [[ -z "${PARENT_IFACE:-}" ]]; then
    PARENT_IFACE="$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')"
  fi
  if [[ -z "$PARENT_IFACE" ]]; then
    echo "Could not auto-detect the host's LAN interface. Set PARENT_IFACE in config.env." >&2
    exit 1
  fi
  echo "Network mode: macvlan on host interface '$PARENT_IFACE'"
elif [[ "$NETWORK_MODE" == "bridged" ]]; then
  : "${BRIDGE_NAME:?config.env: BRIDGE_NAME is required when NETWORK_MODE=bridged}"
  echo "Network mode: bridged to '$BRIDGE_NAME'"
else
  echo "Unknown NETWORK_MODE '$NETWORK_MODE' (expected 'macvlan' or 'bridged')" >&2
  exit 1
fi

if [[ -n "${STATIC_IP:-}" ]]; then
  : "${GATEWAY:?config.env: GATEWAY is required when STATIC_IP is set}"
fi

# --- Create or reuse the container ---
if lxc info "$CONTAINER_NAME" >/dev/null 2>&1; then
  echo "Container '$CONTAINER_NAME' already exists, reusing it."
else
  echo "Launching container '$CONTAINER_NAME' from '$LXD_IMAGE' ..."
  lxc launch "$LXD_IMAGE" "$CONTAINER_NAME"
fi

echo "Enabling nesting so Docker can run inside the container ..."
lxc config set "$CONTAINER_NAME" security.nesting true
lxc config set "$CONTAINER_NAME" security.syscalls.intercept.mknod true
lxc config set "$CONTAINER_NAME" security.syscalls.intercept.setxattr true

# --- Wire up LAN networking ---
if [[ "$NETWORK_MODE" == "macvlan" ]]; then
  nic_args=(nictype=macvlan parent="$PARENT_IFACE")
else
  nic_args=(nictype=bridged parent="$BRIDGE_NAME")
fi

if lxc config device get "$CONTAINER_NAME" eth0 nictype >/dev/null 2>&1; then
  lxc config device override "$CONTAINER_NAME" eth0 "${nic_args[@]}" name=eth0
else
  lxc config device add "$CONTAINER_NAME" eth0 nic "${nic_args[@]}" name=eth0
fi

# --- Bind-mount the media library from the host, if configured ---
if [[ -n "${HOST_MEDIA_DIR:-}" ]]; then
  : "${JELLYFIN_MEDIA_DIR:?config.env: JELLYFIN_MEDIA_DIR is required when HOST_MEDIA_DIR is set}"
  echo "Mounting host media library '$HOST_MEDIA_DIR' -> '$JELLYFIN_MEDIA_DIR' ..."
  mkdir -p "$HOST_MEDIA_DIR"
  if lxc config device get "$CONTAINER_NAME" media source >/dev/null 2>&1; then
    lxc config device set "$CONTAINER_NAME" media source="$HOST_MEDIA_DIR" path="$JELLYFIN_MEDIA_DIR"
  else
    lxc config device add "$CONTAINER_NAME" media disk source="$HOST_MEDIA_DIR" path="$JELLYFIN_MEDIA_DIR"
  fi
fi

echo "Restarting container to apply networking ..."
lxc restart "$CONTAINER_NAME"

echo "Waiting for the container to come up ..."
for _ in $(seq 1 30); do
  if lxc exec "$CONTAINER_NAME" -- true >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

if [[ -n "${STATIC_IP:-}" ]]; then
  echo "Applying static IP $STATIC_IP/$CIDR_PREFIX ..."
  dns_yaml="$(echo "${DNS_SERVERS:-1.1.1.1}" | sed 's/,/, /g')"
  netplan_tmp="$(mktemp)"
  cat > "$netplan_tmp" <<EOF
network:
  version: 2
  ethernets:
    eth0:
      addresses: [${STATIC_IP}/${CIDR_PREFIX}]
      gateway4: ${GATEWAY}
      nameservers:
        addresses: [${dns_yaml}]
EOF
  lxc file push "$netplan_tmp" "$CONTAINER_NAME/etc/netplan/10-jellyfin-static.yaml"
  rm -f "$netplan_tmp"
  lxc exec "$CONTAINER_NAME" -- chmod 600 /etc/netplan/10-jellyfin-static.yaml
  lxc exec "$CONTAINER_NAME" -- netplan apply
fi

echo "Waiting for an IP address ..."
container_ip=""
for _ in $(seq 1 30); do
  container_ip="$(lxc list "$CONTAINER_NAME" -c 4 --format csv | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1 || true)"
  [[ -n "$container_ip" ]] && break
  sleep 2
done

if [[ -z "$container_ip" ]]; then
  echo "Warning: could not determine the container's IP yet. Check with 'lxc list'." >&2
else
  echo "Container IP: $container_ip"
fi

# --- Push deployment files into the container ---
echo "Copying deployment files into the container ..."
lxc exec "$CONTAINER_NAME" -- mkdir -p /root/jellyfin-setup

container_files=(
  setup.sh
  docker-compose.yml
  nginx-default.conf.template
  avahi-jellyfin.service
  jellyfin.service
  jellyfin-start.sh
  jellyfin-stop.sh
  jellyfin-status.sh
  jellyfin-logs.sh
  jellyfin-backup.sh
  jellyfin-backup.service
  jellyfin-backup.timer
  jellyfin-update.sh
  jellyfin-update.service
  jellyfin-update.timer
)
for f in "${container_files[@]}"; do
  lxc file push "$SCRIPT_DIR/container/$f" "$CONTAINER_NAME/root/jellyfin-setup/$f"
done
lxc file push "$CONFIG_FILE" "$CONTAINER_NAME/root/jellyfin-setup/config.env"

echo "Running in-container setup (installs Docker, deploys Jellyfin) ..."
lxc exec "$CONTAINER_NAME" -- bash /root/jellyfin-setup/setup.sh

echo
echo "=================================================================="
echo "Jellyfin deployment complete."
if [[ -n "$container_ip" ]]; then
  echo "Web UI: http://${container_ip}:${WEB_PORT:-80}"
fi
if [[ -n "${MDNS_HOSTNAME:-}" ]]; then
  port_suffix=""
  [[ "${WEB_PORT:-80}" != "80" ]] && port_suffix=":${WEB_PORT}"
  echo "         http://${MDNS_HOSTNAME}.local${port_suffix}"
fi
echo "Manage it with (inside the container, e.g. via 'lxc exec $CONTAINER_NAME -- bash'):"
echo "  jellyfin-start / jellyfin-stop / jellyfin-status / jellyfin-logs"
echo "  jellyfin-backup   (also runs automatically, see jellyfin-backup.timer)"
echo "  jellyfin-update   (also runs automatically, see jellyfin-update.timer)"
echo "=================================================================="
