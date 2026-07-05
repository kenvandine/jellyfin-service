# jellyfin-service

Spins up an LXD container with a LAN-reachable IP and deploys a fully
functional [Jellyfin](https://jellyfin.org/) media server into it via
Docker Compose, systemd, scheduled backups, and update tooling.

## What you get

- An LXD container attached directly to your LAN (macvlan, or bridged to
  an existing host bridge) so Jellyfin gets its own IP address, reachable
  from any device on your network.
- Docker + Docker Compose installed inside the container, running the
  official `jellyfin/jellyfin` image with host networking (needed for
  DLNA / network discovery), fronted by an nginx reverse proxy so the
  web UI is reachable on a plain port (default `80`).
- A `jellyfin.service` systemd unit that starts/stops the stack, plus
  `jellyfin-start` / `jellyfin-stop` / `jellyfin-status` / `jellyfin-logs`
  convenience commands.
- `jellyfin-backup`: tars up the Jellyfin config directory (library
  metadata, users, plugins, settings) with retention-based pruning, run
  automatically **daily** via `jellyfin-backup.timer`.
- `jellyfin-update`: takes a backup, then pulls and redeploys the latest
  Jellyfin image, run automatically **weekly** via `jellyfin-update.timer`.
- A host media directory (`HOST_MEDIA_DIR`, default `/home/ubuntu/media`)
  bind-mounted straight into the container as the Jellyfin library.

## Prerequisites

- LXD installed and initialized on the host (`sudo snap install lxd &&
  sudo lxd init`), and your user in the `lxd` group.
- A LAN interface on the host to hang the container's networking off of
  (auto-detected, or set explicitly).

## Quick start

```bash
cp config.env.example config.env
$EDITOR config.env      # at minimum, review NETWORK_MODE, STATIC_IP, HOST_MEDIA_DIR
./install.sh
```

The script is idempotent: re-running it after editing `container/*`
files or `config.env` will re-sync the container.

## Configuration (`config.env`)

| Variable | Purpose |
|---|---|
| `CONTAINER_NAME` | LXD container name (default `jellyfin`) |
| `LXD_IMAGE` | Image alias to launch (default `ubuntu:22.04`) |
| `NETWORK_MODE` | `macvlan` (default, no host changes needed) or `bridged` (attaches to an existing bridge) |
| `PARENT_IFACE` | Host NIC for macvlan; auto-detected from the default route if blank |
| `BRIDGE_NAME` | Existing host bridge name, used when `NETWORK_MODE=bridged` |
| `STATIC_IP` / `GATEWAY` / `CIDR_PREFIX` / `DNS_SERVERS` | Leave `STATIC_IP` blank for DHCP; set all four for a static address. Defaults to `192.168.1.24` with gateway `192.168.1.1` - adjust if your LAN differs |
| `MDNS_HOSTNAME` | Advertises the container via mDNS as `<MDNS_HOSTNAME>.local` (default `jellyfin`, i.e. `jellyfin.local`). Blank disables mDNS |
| `WEB_PORT` | Port the nginx reverse proxy listens on in front of Jellyfin (default `80`) |
| `JELLYFIN_CONFIG_DIR` / `JELLYFIN_CACHE_DIR` / `JELLYFIN_MEDIA_DIR` | Paths *inside the container* for Jellyfin's data |
| `BACKUP_DIR` / `BACKUP_RETENTION_DAYS` | Where backups land and how long they're kept |
| `PUID` / `PGID` / `TZ` | Passed through to the Jellyfin container |

### mDNS (`jellyfin.local`)

When `MDNS_HOSTNAME` is set, `install.sh` installs and configures Avahi
inside the container so it's reachable on the LAN as
`http://jellyfin.local` (no need to remember the IP), and publishes the
web UI as a discoverable `_http._tcp` service on `WEB_PORT` (visible to
tools like `avahi-browse` or your OS's network browser). This relies on
multicast reaching the container's LAN segment, which works out of the
box with `NETWORK_MODE=macvlan` or `bridged` since the container sits
directly on the LAN. If another device on your network already claims
the same `.local` name, change `MDNS_HOSTNAME` to something unique.

### Web UI port (`80` by default)

Jellyfin's own server can't safely bind to low ports like `80` (it
needs root or a privileged-port capability, and has known crashes even
when forced to try - see [jellyfin/jellyfin#14224](https://github.com/jellyfin/jellyfin/issues/14224)).
So Jellyfin keeps listening on its normal port `8096` internally
(still reachable directly, e.g. `http://jellyfin.local:8096`), and a
small `nginx` container (`jellyfin-proxy` in `docker-compose.yml`,
`nginx:stable`, host networking) listens on `WEB_PORT` and forwards to
it, including WebSocket support. This gives you `http://jellyfin.local`
or `http://192.168.1.24` with no port number.

To change the port, edit `WEB_PORT` in `config.env` and re-run
`./install.sh` (it must differ from `8096`). To drop the proxy
entirely and only expose `8096`, remove the `jellyfin-proxy` service
from `container/docker-compose.yml` and re-run `./install.sh`.

### About macvlan vs bridged

`macvlan` (the default) gives the container its own MAC/IP on the LAN
without touching the host's network config, but the **LXD host itself
cannot talk to the container** over that interface — other devices on
the LAN can, which is normally all that matters for a media server. If
you need the host to reach Jellyfin directly too, set up a bridge on the
host that includes your physical NIC (e.g. `br0`) and set
`NETWORK_MODE=bridged` with `BRIDGE_NAME=br0`.

### Media library

Set `HOST_MEDIA_DIR` in `config.env` (default `/home/ubuntu/media`) and
`install.sh` bind-mounts that host path into the container at
`JELLYFIN_MEDIA_DIR` automatically - creating the host directory if it
doesn't exist yet. Just drop your media into `HOST_MEDIA_DIR` on the
host; it shows up inside the container/Jellyfin with no extra steps,
and re-running `install.sh` after changing `HOST_MEDIA_DIR` updates the
mount.

Leave `HOST_MEDIA_DIR` blank to keep `JELLYFIN_MEDIA_DIR` purely inside
the container instead (e.g. if you'd rather mount an existing NAS share
yourself with a specific `disk` device, mount options, etc.):

```bash
lxc config device add jellyfin media disk source=/path/on/host path=/srv/jellyfin/media
```

## Managing Jellyfin

Run these inside the container (`lxc exec jellyfin -- bash`, then):

```bash
jellyfin-start     # systemctl start jellyfin.service
jellyfin-stop       # systemctl stop jellyfin.service
jellyfin-status      # unit + container status
jellyfin-logs        # follow container logs
jellyfin-backup      # run a backup on demand
jellyfin-update      # check for/apply an update on demand
```

Check the timers:

```bash
systemctl list-timers jellyfin-backup.timer jellyfin-update.timer
```

Disable auto-update (keep only manual updates) if you'd rather control
timing yourself:

```bash
systemctl disable --now jellyfin-update.timer
```

## Backups

Backups are gzip tarballs of `JELLYFIN_CONFIG_DIR`, written to
`BACKUP_DIR` as `jellyfin-config-<timestamp>.tar.gz`, pruned after
`BACKUP_RETENTION_DAYS`. To restore, stop Jellyfin, extract over the
config directory, and start it again:

```bash
jellyfin-stop
rm -rf /srv/jellyfin/config
tar -xzf /srv/jellyfin/backups/jellyfin-config-<timestamp>.tar.gz -C /srv/jellyfin
jellyfin-start
```

## Troubleshooting

- **Docker won't start in the container**: this setup enables
  `security.nesting` and syscall interception needed for Docker inside
  LXD, which works on modern kernels/LXD versions. If `dockerd` still
  fails, check `journalctl -u docker` inside the container.
- **Can't reach the web UI from the LXD host**: expected under
  `NETWORK_MODE=macvlan` (see above) — try from another LAN device, or
  switch to `bridged`.
- **No IP assigned**: check `lxc list` on the host; for `macvlan`/DHCP,
  make sure your router's DHCP is reachable on `PARENT_IFACE`'s segment.
