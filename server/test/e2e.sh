#!/usr/bin/env bash
# Sends real traffic through a real WireGuard tunnel: phone -> VPN server -> website. Needs root.
# Uses the firewall rules and start script from install.sh, so those are tested too.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); chmod 700 "$T"
cleanup() {
	for n in pip-srv pip-cli pip-web; do
		ip netns pids $n 2>/dev/null | xargs -r kill 2>/dev/null || true
		ip netns del $n 2>/dev/null || true
	done
	rm -rf "$T"
}
trap cleanup EXIT
trap "exit 1" TERM INT
fail() { echo "FAIL: $*"; tail -n 20 "$T"/*.log; exit 1; }
pass() { echo "ok   $*"; }
srv() { ip netns exec pip-srv "$@"; }; cli() { ip netns exec pip-cli "$@"; }; web() { ip netns exec pip-web "$@"; }

go build -o "$T/testhub" ./cmd/testhub; go build -o "$T/node" ./cmd/node
for n in srv cli web; do ip netns add pip-$n; ip -n pip-$n link set lo up; done
ip -n pip-srv link add to-cli type veth peer name eth0 netns pip-cli
ip -n pip-srv link add to-web type veth peer name eth0 netns pip-web
ip -n pip-srv addr add 192.0.2.1/24 dev to-cli; ip -n pip-cli addr add 192.0.2.2/24 dev eth0
ip -n pip-srv addr add 198.51.100.1/24 dev to-web; ip -n pip-web addr add 198.51.100.2/24 dev eth0
ip -n pip-web addr add 10.9.9.9/32 dev eth0          # a private machine next to the server
for l in to-cli to-web; do ip -n pip-srv link set $l up; done
ip -n pip-cli link set eth0 up; ip -n pip-web link set eth0 up
ip -n pip-srv route add 10.9.9.9/32 dev to-web
srv sysctl -qw net.ipv4.ip_forward=1

mkdir "$T/www"; echo hello > "$T/www/index.html"
web python3 -c "
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(s.client_address[0].encode())
    def log_message(*a): pass
http.server.HTTPServer(('',80),H).serve_forever()" > "$T/web.log" 2>&1 &

srv "$T/testhub" "$T" > "$T/hub.log" 2>&1 &
for _ in $(seq 50); do [[ -s "$T/ended.jws" ]] && srv curl -fsS localhost:8099/healthz >/dev/null 2>&1 && break; sleep .1; done

# The real start script and rules, taken out of install.sh. Only the paths differ.
WAN=to-web
extract() { awk -v f="$1" '$0 ~ "^cat > "f" <<"{on=1;next} on&&/^C$/{exit} on' internal/hub/web/install.sh; }
extract /etc/privateip/rules.nft | sed "s/\$WAN/$WAN/" > "$T/rules.nft"
extract /etc/privateip/up.sh | sed "s#/etc/privateip#$T#g" > "$T/up.sh"
[[ -s "$T/rules.nft" && -s "$T/up.sh" ]] || fail "could not read install.sh"
(umask 077; wg genkey > "$T/wg.key"; wg genkey > "$T/cli.key")
start_wg() { # kernel WireGuard, or the Go version where the kernel has none
	ip -n "$1" link add wg0 type wireguard 2>/dev/null || { ip netns exec "$1" "${WIREGUARD_GO:?no WireGuard in this kernel, set WIREGUARD_GO}" -f wg0 > "$T/$1-wg.log" 2>&1 & sleep 1; }
}
start_wg pip-srv
srv bash "$T/up.sh" || fail "up.sh"
srv env HUB_URL=http://localhost:8099 NODE_TOKEN="$(cat "$T/node.token")" WAN=$WAN WG_KEY="$T/wg.key" "$T/node" > "$T/node.log" 2>&1 &
for _ in $(seq 50); do srv curl -fsS localhost:8099/v1/servers | grep -q Paris && break; sleep .1; done
srv curl -fsS localhost:8099/v1/servers | grep -q Paris && pass "server comes online" || fail "server never came online"

PUB=$(wg pubkey < "$T/cli.key")
register() { srv curl -sS localhost:8099/v1/devices -d "{\"transaction\":\"$(cat "$T/$1.jws")\",\"publicKey\":\"$PUB\"}"; }
[[ "$(register ended)" == *no_plan* ]] && pass "ended plan is refused" || fail "ended plan"
OUT=$(register active); IP=$(sed 's/.*"ipv4":"\([^"]*\)".*/\1/' <<<"$OUT"); TOKEN=$(sed 's/.*"token":"\([^"]*\)".*/\1/' <<<"$OUT")

ip -n pip-cli link add wg1 type wireguard 2>/dev/null || { cli "$WIREGUARD_GO" -f wg1 > "$T/cli-wg.log" 2>&1 & sleep 1; }
cli wg set wg1 private-key "$T/cli.key" peer "$(srv wg show wg0 public-key)" endpoint 192.0.2.1:51820 allowed-ips 0.0.0.0/0
ip -n pip-cli addr add "$IP/16" dev wg1; ip -n pip-cli link set wg1 mtu 1420 up
ip -n pip-cli route add default dev wg1
get() { cli curl -sS -m "${2:-5}" "$1" 2>/dev/null; }

SEEN=$(get http://198.51.100.2/) || fail "no traffic through the tunnel"
[[ "$SEEN" == 198.51.100.1 ]] && pass "website sees the server's address, not the phone's" || fail "website saw $SEEN"
BYTES=$(cli timeout 8 bash -c 'cat < /dev/tcp/10.66.0.1/7000 | wc -c')
[[ "$BYTES" -gt 1000000 ]] && pass "speed test sends data ($((BYTES/1048576)) MB)" || fail "speed test: $BYTES"
cli bash -c 'exec 3<>/dev/tcp/192.0.2.1/51821' && pass "delay check answers" || fail "delay check"
get http://10.9.9.9/ 2 && fail "customer reached a private machine" || pass "private networks are blocked"
cli timeout 2 bash -c 'exec 3<>/dev/tcp/10.66.0.1/51821' 2>/dev/null && fail "open port on the server's inside address" || pass "server's own ports are closed from inside"
srv timeout 2 bash -c 'exec 3<>/dev/tcp/198.51.100.1/7000' 2>/dev/null && fail "speed test is public" || pass "speed test is not public"
srv curl -fsS -X DELETE -H "Authorization: Bearer $TOKEN" localhost:8099/v1/account; sleep 1
get http://198.51.100.2/ 3 && fail "deleted customer still has VPN" || pass "deleting the account cuts the VPN"
grep -hE '192\.0\.2\.2|198\.51\.100\.2' "$T"/hub.log "$T"/node.log && fail "an address was logged" || pass "no customer address or site in any log"
echo "ALL PASSED"
