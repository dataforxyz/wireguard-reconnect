#!/bin/bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/run" "$TMP/sys/class/net/wlan0/wireless"

cat >"$TMP/bin/ip" <<'MOCK'
#!/bin/bash
if [ "${1:-}" = "-4" ] && [ "${2:-}" = "route" ] && [ "${3:-}" = "show" ]; then
  printf 'default via 192.0.2.1 dev wlan0\n'
  exit 0
fi
if [ "${1:-}" = "link" ] && [ "${2:-}" = "show" ]; then exit 0; fi
if [ "${1:-}" = "-4" ] && [ "${2:-}" = "route" ] && [ "${3:-}" = "get" ]; then
  printf '9.9.9.9 dev wg0\n'
  exit 0
fi
exit 1
MOCK
cat >"$TMP/bin/iw" <<'MOCK'
#!/bin/bash
printf 'Connected to %s (on wlan0)\n' "${MOCK_BSSID:-02:00:00:00:00:01}"
MOCK
cat >"$TMP/bin/curl" <<'MOCK'
#!/bin/bash
printf '204'
MOCK
cat >"$TMP/bin/helper" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"$AUTO_TAILSCALE_CALL_LOG"
exit "${MOCK_HELPER_STATUS:-0}"
MOCK
cat >"$TMP/bin/logger" <<'MOCK'
#!/bin/bash
exit 0
MOCK
chmod +x "$TMP/bin/"*

run_monitor() {
  env PATH="$TMP/bin:/usr/bin:/bin" \
    MOCK_BSSID="${MOCK_BSSID:-02:00:00:00:00:01}" \
    MOCK_HELPER_STATUS="${MOCK_HELPER_STATUS:-0}" \
    AUTO_TAILSCALE_CALL_LOG="$TMP/run/calls" \
    WIREGUARD_TAILSCALE_TRANSPORT_FILE="$TMP/run/setting" \
    WIREGUARD_AUTO_TAILSCALE_STAMP="$TMP/run/stamp" \
    WIREGUARD_RECONNECT_HELPER="$TMP/bin/helper" \
    WIREGUARD_IW_BIN="$TMP/bin/iw" \
    WIREGUARD_SYS_CLASS_NET="$TMP/sys/class/net" \
    WIREGUARD_MONITOR_STABILIZE_DELAY=0 \
    WIREGUARD_CHECK_TIMEOUT=1 \
    "$REPO_DIR/wireguard-monitor" --auto-tailscale-once
}

run_monitor
test ! -e "$TMP/run/calls"
printf 'auto\n' >"$TMP/run/setting"
run_monitor
grep -Fxq 'auto-tailscale wg0' "$TMP/run/calls"
test "$(stat -c '%a' "$TMP/run/stamp")" = 600

# The same stabilized uplink is processed once, while a new Wi-Fi AP is a
# distinct uplink identity.
run_monitor
test "$(wc -l <"$TMP/run/calls")" -eq 1
MOCK_BSSID=02:00:00:00:00:02 run_monitor
test "$(wc -l <"$TMP/run/calls")" -eq 2

# A failed helper call is retried on the next event because it was not stamped.
rm -f "$TMP/run/stamp"
MOCK_HELPER_STATUS=1 run_monitor || true
test "$(wc -l <"$TMP/run/calls")" -eq 3
run_monitor
test "$(wc -l <"$TMP/run/calls")" -eq 4

printf 'automatic Tailscale routing tests: OK\n'
