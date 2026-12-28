#!/usr/bin/env bash
# Sets up one Private IP VPN server. Run it from the command shown in the admin panel. Safe to run again.
set -euo pipefail
umask 077

HUB="${1:-}"; TOKEN="${2:-}"
[[ $EUID -eq 0 ]] || { echo "Run this with sudo."; exit 1; }
[[ "$HUB" == https://* && -n "$TOKEN" ]] || { echo "Copy the whole command from the admin panel."; exit 1; }
. /etc/os-release
case "$ID:$VERSION_ID" in ubuntu:22.04|ubuntu:24.04|debian:12) ;; *) echo "Needs Ubuntu 22.04, 24.04 or Debian 12. This is $PRETTY_NAME."; exit 1;; esac
[[ "$(uname -m)" == x86_64 ]] || { echo "Needs a 64-bit Intel or AMD server."; exit 1; }

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -yq wireguard-tools nftables unbound curl iproute2

install -d -m 700 /etc/privateip
[[ -s /etc/privateip/wg.key ]] || wg genkey > /etc/privateip/wg.key
WAN=$(ip -4 route show default | awk '{print $5; exit}')
[[ -n "$WAN" ]] || { echo "No internet connection found."; exit 1; }
printf 'HUB_URL=%s\nNODE_TOKEN=%s\nWAN=%s\n' "$HUB" "$TOKEN" "$WAN" > /etc/privateip/node.env

curl -fsSL "$HUB/download/node" -o /usr/local/bin/privateip-node.new
chmod 755 /usr/local/bin/privateip-node.new
mv /usr/local/bin/privateip-node.new /usr/local/bin/privateip-node

cat > /etc/sysctl.d/90-privateip.conf <<'C'
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.all.accept_ra=2
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.core.rmem_max=16777216
net.core.wmem_max=16777216
C
modprobe tcp_bbr 2>/dev/null || true
sysctl -q --system || true

# Own table, so your other firewall rules stay as they are.
cat > /etc/privateip/rules.nft <<C
table inet privateip
delete table inet privateip
table inet privateip {
	chain forward {
		type filter hook forward priority -5; policy accept;
		iifname != "wg0" oifname != "wg0" accept
		oifname "wg0" ct state established,related accept
		oifname "wg0" drop
		ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } drop
		ip6 daddr { fc00::/7, fe80::/10 } drop
		tcp dport 25 reject
		tcp flags syn tcp option maxseg size set rt mtu
	}
	chain input {
		type filter hook input priority -5; policy accept;
		iifname "wg0" udp dport 53 accept
		iifname "wg0" tcp dport { 53, 7000 } accept
		iifname "wg0" icmp type echo-request accept
		iifname "wg0" icmpv6 type { echo-request, nd-neighbor-solicit, nd-neighbor-advert } accept
		iifname "wg0" drop
	}
	chain postrouting {
		type nat hook postrouting priority srcnat; policy accept;
		iifname "wg0" oifname "$WAN" masquerade
	}
}
C

cat > /etc/privateip/up.sh <<'C'
#!/usr/bin/env bash
set -e
ip link show wg0 >/dev/null 2>&1 || ip link add wg0 type wireguard
wg set wg0 listen-port 51820 private-key /etc/privateip/wg.key
ip address replace 10.66.0.1/16 dev wg0
ip -6 address replace fd66::1/64 dev wg0 || echo "No IPv6 on this server. IPv4 only."
ip link set wg0 mtu 1420 up
nft -f /etc/privateip/rules.nft
C
chmod 700 /etc/privateip/up.sh

# Our own DNS, so nobody else sees what people look up. Nothing is written down.
cat > /etc/unbound/unbound.conf.d/privateip.conf <<'C'
server:
	interface: 10.66.0.1
	interface: fd66::1
	ip-freebind: yes
	access-control: 10.66.0.0/16 allow
	access-control: fd66::/64 allow
	verbosity: 0
	log-queries: no
	log-replies: no
	log-servfail: no
	use-syslog: no
	logfile: ""
	hide-identity: yes
	hide-version: yes
	prefetch: yes
C

[[ -e /proc/net/if_inet6 ]] || sed -i '/fd66::/d' /etc/unbound/unbound.conf.d/privateip.conf

cat > /etc/systemd/system/privateip-node.service <<'C'
[Unit]
Description=Private IP VPN server
After=network-online.target
Wants=network-online.target
[Service]
EnvironmentFile=/etc/privateip/node.env
ExecStartPre=/etc/privateip/up.sh
ExecStart=/usr/local/bin/privateip-node
Restart=always
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
CapabilityBoundingSet=CAP_NET_ADMIN
[Install]
WantedBy=multi-user.target
C

if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
	ufw allow 51820/udp; ufw allow 51821/tcp; ufw allow in on wg0; ufw route allow in on wg0 out on "$WAN"
fi

systemctl daemon-reload
systemctl enable -q unbound privateip-node
systemctl restart privateip-node unbound
sleep 3
systemctl is-active -q privateip-node && echo "Done. Open the Servers page in the admin panel to see it online." \
	|| { journalctl -u privateip-node -n 20 --no-pager; exit 1; }
