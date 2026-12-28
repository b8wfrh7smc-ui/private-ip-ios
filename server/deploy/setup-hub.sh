#!/usr/bin/env bash
# Sets up the central server and admin panel on Ubuntu 24.04.
#   sudo ./server/deploy/setup-hub.sh vpn.example.com com.yourcompany.privateip
# The domain must already point to this machine. Run it again to update.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run this with sudo."; exit 1; }
DOMAIN="${1:-}"; BUNDLE="${2:-}"
[[ "$DOMAIN" =~ ^[a-z0-9.-]+\.[a-z]+$ && "$BUNDLE" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Usage: sudo $0 vpn.example.com com.yourcompany.privateip"; exit 1; }
. /etc/os-release
[[ "$ID:$VERSION_ID" == ubuntu:24.04 ]] || { echo "Needs Ubuntu 24.04."; exit 1; }

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -yq golang-go caddy sqlite3

cd "$(dirname "$0")/.."
export GOTOOLCHAIN=auto GOFLAGS=-trimpath CGO_ENABLED=0
OUT=$(mktemp -d)
go build -ldflags=-s -o "$OUT/hub" ./cmd/hub
GOOS=linux GOARCH=amd64 go build -ldflags=-s -o "$OUT/node" ./cmd/node

id privateip >/dev/null 2>&1 || useradd --system --home /var/lib/privateip --shell /usr/sbin/nologin privateip
install -d -o privateip -g privateip -m 700 /var/lib/privateip
install -d /usr/local/lib/privateip
install -m 755 "$OUT/hub" /usr/local/bin/privateip-hub.bin
install -m 644 "$OUT/node" /usr/local/lib/privateip/node
rm -rf "$OUT"

cat > /etc/privateip-hub.env <<C
HUB_DB=/var/lib/privateip/hub.db
HUB_URL=https://$DOMAIN
HUB_BUNDLE_ID=$BUNDLE
HUB_NODE_BINARY=/usr/local/lib/privateip/node
HUB_LISTEN=127.0.0.1:8080
HUB_TRUST_PROXY=1
C

# "privateip-hub set-admin" runs with the same settings and user as the service.
cat > /usr/local/bin/privateip-hub <<'C'
#!/usr/bin/env bash
set -a; . /etc/privateip-hub.env; set +a
[[ $EUID -eq 0 ]] || { echo "Run this with sudo."; exit 1; }
runuser -u privateip -- /usr/local/bin/privateip-hub.bin "$@" && systemctl restart privateip-hub
C
chmod 755 /usr/local/bin/privateip-hub

cat > /etc/systemd/system/privateip-hub.service <<'C'
[Unit]
Description=Private IP hub
After=network-online.target
Wants=network-online.target
[Service]
User=privateip
EnvironmentFile=/etc/privateip-hub.env
ExecStart=/usr/local/bin/privateip-hub.bin
Restart=always
RestartSec=2
NoNewPrivileges=yes
ProtectSystem=strict
ReadWritePaths=/var/lib/privateip
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
CapabilityBoundingSet=
[Install]
WantedBy=multi-user.target
C

# Daily copy of the database, kept for 7 days.
cat > /etc/cron.daily/privateip-backup <<'C'
#!/bin/sh
umask 077
mkdir -p /var/backups/privateip
sqlite3 /var/lib/privateip/hub.db ".backup /var/backups/privateip/hub-$(date +%u).db"
C
chmod 755 /etc/cron.daily/privateip-backup

# No access log, on purpose: it would hold customers' IP addresses.
if [[ -s /etc/caddy/Caddyfile ]] && ! grep -q "Private IP hub" /etc/caddy/Caddyfile; then cp /etc/caddy/Caddyfile "/etc/caddy/Caddyfile.before-privateip"; fi
cat > /etc/caddy/Caddyfile <<C
# Private IP hub
$DOMAIN {
	encode gzip
	reverse_proxy 127.0.0.1:8080
}
C

systemctl daemon-reload
systemctl enable -q privateip-hub caddy
systemctl restart privateip-hub caddy
sleep 2
curl -fsS http://127.0.0.1:8080/healthz >/dev/null || { journalctl -u privateip-hub -n 20 --no-pager; exit 1; }
echo
echo "Hub is running."
echo "1. Make your admin login:  sudo privateip-hub set-admin"
echo "2. Open:                   https://$DOMAIN/admin"
