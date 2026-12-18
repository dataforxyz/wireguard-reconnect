#!/bin/bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/run"

cat >"$TMP/bin/ip" <<'EOF'
#!/bin/bash
if [ -n "${STATUS_HTTP_CODE:-}" ]; then
  case "$*" in
    "link show wg0") exit 0 ;;
    "-4 route get "*) echo '9.9.9.9 dev wg0'; exit 0 ;;
  esac
fi
# Model the recovery case: wg0 is missing.
if [ "${1:-}" = "link" ] && [ "${2:-}" = "show" ]; then
  exit 1
fi
exit 1
EOF

cat >"$TMP/bin/curl" <<'EOF'
#!/bin/bash
printf '%s' "${STATUS_HTTP_CODE:-000}"
EOF

cat >"$TMP/bin/wg" <<'EOF'
#!/bin/bash
exit 0
EOF

cat >"$TMP/bin/pkexec" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STATUS_CALL_LOG"
if [ "${2:-}" = reconnect ] && [ -n "${STATUS_GATE:-}" ]; then
    read -r _ <"$STATUS_GATE"
fi
if [ "${2:-}" = tailscale-status ]; then
    if [ -n "${STATUS_SLOW_LOOKUP:-}" ]; then sleep 10; fi
    printf 'Tailscale via WireGuard: %s\n' "${STATUS_TAILSCALE_ROUTE:-off}"
fi
EOF

cat >"$TMP/bin/pkill" <<'EOF'
#!/bin/bash
exit 0
EOF

cat >"$TMP/bin/notify-send" <<'EOF'
#!/bin/bash
exit 0
EOF

cat >"$TMP/bin/omarchy-menu-select" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >"$STATUS_MENU_LOG"
printf '%s\n' "${STATUS_MENU_SELECTION:-}"
exit "${STATUS_MENU_EXIT:-0}"
EOF

chmod +x "$TMP/bin/"*

export PATH="$TMP/bin:/usr/bin:/bin"
export STATUS_CALL_LOG="$TMP/run/calls"
export STATUS_MENU_LOG="$TMP/run/menu"
export WIREGUARD_RECONNECT_HELPER="$TMP/bin/helper"
export WIREGUARD_PORTAL_STATE="$TMP/run/portal.active"
export WIREGUARD_KILLSWITCH_STATE="$TMP/run/guard"
export WIREGUARD_INTENT_STATE="$TMP/run/intent"
export XDG_RUNTIME_DIR="$TMP/run"

"$REPO_DIR/wireguard-status" disconnect

grep -Fxq "$TMP/bin/helper down wg0" "$STATUS_CALL_LOG"

printf 'wg1\n' >"$TMP/run/interface"
: >"$STATUS_CALL_LOG"
WIREGUARD_PUBLIC_INTERFACE_FILE="$TMP/run/interface" "$REPO_DIR/wireguard-status" disconnect
grep -Fxq "$TMP/bin/helper down wg1" "$STATUS_CALL_LOG"

# Yellow/missing-but-intended state opens a recovery menu instead of blindly
# reconnecting. Every advertised choice maps to a direct installed command.
touch "$WIREGUARD_INTENT_STATE"
: >"$STATUS_CALL_LOG"
STATUS_MENU_SELECTION='Restart WireGuard' "$REPO_DIR/wireguard-status" toggle
grep -Fxq "$TMP/bin/helper reconnect wg0" "$STATUS_CALL_LOG"
grep -Fxq 'Restart WireGuard' "$STATUS_MENU_LOG"
grep -Fxq 'Check captive portal' "$STATUS_MENU_LOG"
grep -Fxq 'Disconnect and disable leak protection' "$STATUS_MENU_LOG"

: >"$STATUS_CALL_LOG"
STATUS_MENU_SELECTION='Check captive portal' "$REPO_DIR/wireguard-status" toggle
grep -Fxq "$TMP/bin/helper portal wg0" "$STATUS_CALL_LOG"

: >"$STATUS_CALL_LOG"
STATUS_MENU_SELECTION='Disconnect and disable leak protection' "$REPO_DIR/wireguard-status" toggle
grep -Fxq "$TMP/bin/helper down wg0" "$STATUS_CALL_LOG"
# Closing the picker must never issue a privileged recovery command.
: >"$STATUS_CALL_LOG"
STATUS_MENU_EXIT=1 "$REPO_DIR/wireguard-status" toggle
test ! -s "$STATUS_CALL_LOG"

rm -f "$WIREGUARD_INTENT_STATE"

touch "$WIREGUARD_PORTAL_STATE"
portal_status="$("$REPO_DIR/wireguard-status")"
grep -Fq '"class": "portal"' <<<"$portal_status"
grep -Fq 'Normal host traffic remains blocked' <<<"$portal_status"
: >"$STATUS_CALL_LOG"
"$REPO_DIR/wireguard-status" toggle
test ! -s "$STATUS_CALL_LOG"

# An armed guard is protection state, not boot connection intent. With no
# autostart-owned intent marker, Waybar must remain manual and not reconnect.
rm -f "$WIREGUARD_PORTAL_STATE"
touch "$WIREGUARD_KILLSWITCH_STATE"
: >"$STATUS_CALL_LOG"
guarded_status="$(WIREGUARD_AUTORECONNECT=0 "$REPO_DIR/wireguard-status")"
grep -Fq '"class": "disconnected"' <<<"$guarded_status"
grep -Fq 'kill switch is armed' <<<"$guarded_status"
test ! -s "$STATUS_CALL_LOG"

# A portal page served with HTTP 200 must not turn the indicator green.
check_status() {
  STATUS_HTTP_CODE="$1" WIREGUARD_CHECK_URL="$2" WIREGUARD_AUTORECONNECT=0 \
    "$REPO_DIR/wireguard-status" | grep -Fq "\"class\": \"$3\""
}
check_status 200 "" stale
check_status 204 "" connected
check_status 200 http://example.test/check connected

# A pending reconnect must release the widget so the next click can open
# another menu. Keep the first helper blocked until that second click.
mkfifo "$TMP/gate"
exec 8<>"$TMP/gate"
STATUS_HTTP_CODE=000 STATUS_GATE="$TMP/gate" STATUS_MENU_SELECTION='Reconnect WireGuard' \
  timeout 3 "$REPO_DIR/wireguard-status" menu
for ((i=0; i<100; i++)); do
  grep -Fxq "$TMP/bin/helper reconnect wg0" "$STATUS_CALL_LOG" && break
  sleep 0.02
done
grep -Fxq "$TMP/bin/helper reconnect wg0" "$STATUS_CALL_LOG"
rm -f "$STATUS_MENU_LOG"
STATUS_SLOW_LOOKUP=1 STATUS_MENU_EXIT=1 timeout 4 "$REPO_DIR/wireguard-status" menu
grep -Fxq 'Tailscale via WireGuard unavailable' "$STATUS_MENU_LOG"
grep -Fxq 'Connect WireGuard' "$STATUS_MENU_LOG"
echo 'done' >&8
exec 8>&-

# Wait for background actions when checking their effects.
run_menu() (
  source "$REPO_DIR/wireguard-status" menu
  wait
)

# The full menu routes the chosen action through the installed root helper.
: >"$STATUS_CALL_LOG"
STATUS_MENU_SELECTION='Turn on Tailscale via WireGuard' run_menu
grep -Fxq "$TMP/bin/helper tailscale-on wg0" "$STATUS_CALL_LOG"
grep -Fxq 'Connect WireGuard' "$STATUS_MENU_LOG"

: >"$STATUS_CALL_LOG"
STATUS_TAILSCALE_ROUTE=on STATUS_MENU_SELECTION='Turn off Tailscale via WireGuard' run_menu
grep -Fxq "$TMP/bin/helper tailscale-off wg0" "$STATUS_CALL_LOG"

: >"$STATUS_CALL_LOG"
STATUS_MENU_SELECTION='Automatically manage Tailscale routing' run_menu
grep -Fxq "$TMP/bin/helper tailscale-auto wg0" "$STATUS_CALL_LOG"
grep -Fxq 'Automatically manage Tailscale routing' "$STATUS_MENU_LOG"

: >"$STATUS_CALL_LOG"
STATUS_TAILSCALE_ROUTE="auto (active: on)" STATUS_MENU_SELECTION='Turn on Tailscale via WireGuard' run_menu
grep -Fxq "$TMP/bin/helper tailscale-on wg0" "$STATUS_CALL_LOG"
grep -Fxq 'Automatic mode is active: using WireGuard' "$STATUS_MENU_LOG"

: >"$STATUS_CALL_LOG"
STATUS_MENU_EXIT=1 run_menu
test "$(cat "$STATUS_CALL_LOG")" = "$TMP/bin/helper tailscale-status wg0"

if grep -Eq 'Left-click|Right-click|left-click|right-click' "$REPO_DIR/wireguard-status"; then
  echo "unsafe click instruction remains in wireguard-status" >&2
  exit 1
fi
grep -q 'Middle-click' "$REPO_DIR/wireguard-status"
printf 'status recovery menu, disconnect, portal isolation, and safe-click tests: OK\n'
