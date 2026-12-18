#!/bin/bash
# Exercise the monitor against a real kernel WireGuard tunnel in a disposable
# network namespace. This test never changes host interfaces or firewall rules.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if ! command -v unshare >/dev/null 2>&1 || ! unshare -Urnmpf --mount-proc true 2>/dev/null; then
  echo 'WireGuard monitor outage test: SKIP (user/network namespaces unavailable)'
  exit 0
fi

unshare -Urnmpf --mount-proc --kill-child bash -s -- "$REPO_DIR" <<'NAMESPACE'
set -euo pipefail
repo="$1"
umask 077
export NO_PROXY="*" no_proxy="*"
tmp="$(mktemp -d)"
mkdir -p "$tmp/run" "$tmp/etc/wireguard"

unshare -n bash -c 'touch "$1"; exec sleep 300' bash "$tmp/ready" &
peer_pid=$!
trap 'kill "${monitor_pid:-}" "${http_pid:-}" "$peer_pid" 2>/dev/null || true; rm -rf "$tmp"' EXIT

for _ in {1..100}; do [ ! -f "$tmp/ready" ] || break; sleep .02; done
test -f "$tmp/ready"
ip link add wlan0 type veth peer name remote
ip addr add 192.0.2.1/24 dev wlan0
ip link set wlan0 up
ip link set remote netns "$peer_pid"
nsenter -t "$peer_pid" -n ip addr add 192.0.2.2/24 dev remote
nsenter -t "$peer_pid" -n ip link set remote up
ip route add default via 192.0.2.2 dev wlan0

client_key="$tmp/client.key"
server_key="$tmp/server.key"
client_pub="$tmp/client.pub"
server_pub="$tmp/server.pub"
wg genkey >"$client_key"
wg genkey >"$server_key"
wg pubkey <"$client_key" >"$client_pub"
wg pubkey <"$server_key" >"$server_pub"
ip link add wg0 type wireguard
ip addr add 10.77.0.2/24 dev wg0
wg set wg0 private-key "$client_key" listen-port 51820 peer "$(cat "$server_pub")" endpoint 192.0.2.2:51821 allowed-ips 10.77.0.1/32 persistent-keepalive 1
ip link set wg0 up
nsenter -t "$peer_pid" -n ip link add wgserver type wireguard
nsenter -t "$peer_pid" -n ip addr add 10.77.0.1/24 dev wgserver
nsenter -t "$peer_pid" -n wg set wgserver private-key "$server_key" listen-port 51821 peer "$(cat "$client_pub")" endpoint 192.0.2.1:51820 allowed-ips 10.77.0.2/32
nsenter -t "$peer_pid" -n ip link set wgserver up

cat >"$tmp/etc/wireguard/wg0.conf" <<EOF
[Interface]
PrivateKey = $(cat "$client_key")
Address = 10.77.0.2/24
ListenPort = 51820
Table = 51820
FwMark = 0xca6c

[Peer]
PublicKey = $(cat "$server_pub")
Endpoint = 192.0.2.2:51821
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 1
EOF

# Model Tailscale's policy routing and a fail-closed output policy. Only the
# WireGuard interface and encrypted packets to the fixed peer can leave.
ip link add tailscale0 type dummy
ip addr add 100.64.0.2/32 dev tailscale0
ip link set tailscale0 up
ip route add default dev wg0 table 51820
ip rule add pref 100 to 100.64.0.0/10 lookup 52
ip route add 100.64.0.0/10 dev tailscale0 table 52
ip rule add pref 500 not fwmark 0xca6c lookup 51820
ip rule add pref 400 to 192.0.2.0/24 lookup main
wg set wg0 fwmark 0xca6c
# Redirect the installed helpers and state into this test directory.
mkdir -p "$tmp/usr/local/bin" "$tmp/etc/wireguard-reconnect" "$tmp/www"
echo 1 >"$tmp/etc/wireguard-reconnect/tailscale-via-wireguard"
for helper in wg-killswitch wireguard-reconnect; do
  sed -e "s|/etc/|$tmp/etc/|g" -e "s|/run/|$tmp/run/|g" \
      -e "s|/usr/local/|$tmp/usr/local/|g" -e "s|/var/lib/|$tmp/var/lib/|g" \
      -e 's|wg-quick down "$IFACE"|wg-quick down "$WG_CONF"|g' \
      "$repo/$helper" >"$tmp/usr/local/bin/$helper"
  chmod +x "$tmp/usr/local/bin/$helper"
done
guard="$tmp/usr/local/bin/wg-killswitch"
"$guard" enable wg0

nsenter -t "$peer_pid" -n python3 -m http.server 8080 --bind 10.77.0.1 --directory "$tmp/www" >"$tmp/http.log" 2>&1 &
http_pid=$!
for _ in {1..40}; do
  if curl --interface wg0 --silent --max-time 1 http://10.77.0.1:8080/ >/dev/null; then break; fi
  sleep 0.1
done
curl --interface wg0 --silent --fail --max-time 2 http://10.77.0.1:8080/ >/dev/null

cat >"$tmp/reconnect-helper" <<'HELPER'
#!/bin/bash
printf '%s\n' "$*" >>"$TEST_RUN/actions"
exec "$TEST_RUN/usr/local/bin/wireguard-reconnect" "$@"
HELPER
chmod +x "$tmp/reconnect-helper"
touch "$tmp/run/intent"
export TEST_RUN="$tmp"
export WIREGUARD_INTENT_STATE="$tmp/run/intent"
export WIREGUARD_MONITOR_LOCK="$tmp/run/action.lock"
export WIREGUARD_RECONNECT_LOCK="$tmp/run/reconnect.lock"
export WIREGUARD_PORTAL_STATE="$tmp/run/portal"
export WIREGUARD_FAILURE_STATE="$tmp/run/failure"
export WIREGUARD_RECONNECT_HELPER="$tmp/reconnect-helper"
export WIREGUARD_KILLSWITCH=1 WIREGUARD_GUARD_CHECK_INTERVAL=300 WIREGUARD_AUTO_PORTAL=0
export WIREGUARD_MONITOR_DEBOUNCE=0 WIREGUARD_MONITOR_STABILIZE_DELAY=0
export WIREGUARD_CHECK_ROUTE_IP=10.77.0.1
export WIREGUARD_CHECK_URL=http://10.77.0.1:8080/
export WIREGUARD_CHECK_TIMEOUT=1

"$tmp/usr/local/bin/wireguard-reconnect" tailscale-on wg0
wait_for_log() {
  for _ in {1..180}; do
    grep -Fq "$1" "$tmp/monitor.log" && return 0
    sleep .1
  done
  cat "$tmp/monitor.log" "$tmp/run/wireguard-reconnect.log" >&2
  return 1
}
# A brief loss of the peer must leave the original interface intact.
index="$(ip -o link show wg0 | cut -d: -f1)"
wg set wg0 peer "$(cat "$server_pub")" remove
"$repo/wireguard-monitor" >"$tmp/monitor.log" 2>&1 &
monitor_pid=$!
wait_for_log "HTTP check failed"
wg set wg0 peer "$(cat "$server_pub")" endpoint 192.0.2.2:51821 allowed-ips 0.0.0.0/0
wait_for_log "already online"
test ! -s "$tmp/actions"
test "$index" = "$(ip -o link show wg0 | cut -d: -f1)"

# Repeat the outage across a physical route change. Only the automatic
# reconnect can restore the deleted peer from the original configuration.
wg set wg0 peer "$(cat "$server_pub")" remove
ip route add default via 192.0.2.2 dev wlan0 metric 10
# Sample the interval between wg-quick down and up.
for _ in {1..180}; do
  ip link show wg0 >/dev/null 2>&1 || break
  sleep .1
done
if ip link show wg0 >/dev/null 2>&1; then exit 1; fi
"$guard" status >/dev/null
if ip route get 9.9.9.9 mark 0x80000 2>/dev/null; then exit 1; fi
wait_for_log "reconnect completed and traffic is verified"
test "$(cat "$tmp/actions")" = "auto-reconnect wg0"
test "$index" != "$(ip -o link show wg0 | cut -d: -f1)"
"$guard" status >/dev/null
ip route get 9.9.9.9 mark 0x80000 | grep -q "dev wg0"
ip route get 100.64.0.3 | grep -q "dev tailscale0"
curl --interface wg0 --silent --fail --max-time 2 "$WIREGUARD_CHECK_URL" >/dev/null
# Send real marked traffic through the recovered tunnel.
python3 - <<'PYTHON'
import socket

with socket.socket() as sock:
    sock.settimeout(3)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, 0x80000)
    sock.connect(("10.77.0.1", 8080))
    sock.sendall(b"GET / HTTP/1.0\r\n\r\n")
    assert b"200" in sock.makefile("rb").readline()
PYTHON
echo "WireGuard monitor outage and recovery test: OK"
NAMESPACE
