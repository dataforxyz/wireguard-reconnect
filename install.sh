#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run this installer as root: sudo ./install.sh" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_VERSION="$(head -n 1 "$SCRIPT_DIR/VERSION")"
[[ "$PROJECT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]] || {
    echo "Invalid semantic version in $SCRIPT_DIR/VERSION: $PROJECT_VERSION" >&2
    exit 1
}

TARGET_USER="${INSTALL_USER:-${SUDO_USER:-}}"
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
    TARGET_USER="$(logname 2>/dev/null || true)"
fi
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
    echo "Could not determine the desktop user. Re-run with INSTALL_USER=<user>." >&2
    exit 1
fi
[[ "$TARGET_USER" =~ ^[A-Za-z_][A-Za-z0-9_.-]*\$?$ ]] || {
    echo "Unsafe desktop user name: $TARGET_USER" >&2
    exit 1
}
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
if [ -z "$TARGET_HOME" ] || [ ! -d "$TARGET_HOME" ]; then
    echo "Could not determine home directory for $TARGET_USER" >&2
    exit 1
fi
[ ! -L "$TARGET_HOME" ] || { echo "Refusing symlinked target home: $TARGET_HOME" >&2; exit 1; }
[ "$(stat -c '%u' "$TARGET_HOME")" = "$(id -u "$TARGET_USER")" ] || {
    echo "Target home is not owned by $TARGET_USER: $TARGET_HOME" >&2
    exit 1
}
for user_dir in "$TARGET_HOME/.local" "$TARGET_HOME/.local/bin"; do
    [ ! -e "$user_dir" ] || {
        [ -d "$user_dir" ] && [ ! -L "$user_dir" ] && \
            [ "$(stat -c '%u' "$user_dir")" = "$(id -u "$TARGET_USER")" ]
    } || { echo "Unsafe target user directory: $user_dir" >&2; exit 1; }
done

INTERFACE="${INSTALL_INTERFACE:-${WIREGUARD_INTERFACE:-wg0}}"
[[ "$INTERFACE" =~ ^wg[0-9]+$ ]] || { echo "Invalid WireGuard interface: $INTERFACE" >&2; exit 1; }
[ -f "/etc/wireguard/${INTERFACE}.conf" ] || {
    echo "Missing WireGuard config: /etc/wireguard/${INTERFACE}.conf" >&2
    exit 1
}
persisted_option_default() {
    local file="$1" fallback="$2" value=""
    if [ ! -e "$file" ]; then
        printf '%s\n' "$fallback"
        return 0
    fi
    if ! { [ -f "$file" ] && [ ! -L "$file" ] && \
        [ "$(stat -c '%u' "$file")" = "0" ] && \
        [ $((8#$(stat -c '%a' "$file") & 0022)) -eq 0 ]; }; then
        echo "Unsafe persisted installer option: $file" >&2
        return 1
    fi
    value="$(head -n1 "$file" 2>/dev/null || true)"
    [ "$value" = "0" ] || [ "$value" = "1" ] || {
        echo "Invalid persisted installer option: $file" >&2
        return 1
    }
    printf '%s\n' "$value"
}
TAILSCALE_ENABLED="${ENABLE_TAILSCALE_INTEGRATION:-$(persisted_option_default /etc/wireguard-reconnect/tailscale-enabled 0)}"
KILLSWITCH_ENABLED="${ENABLE_KILLSWITCH:-$(persisted_option_default /etc/wireguard-reconnect/killswitch-enabled 1)}"
AUTOMATIC_RECONNECT_ENABLED="${ENABLE_AUTOMATIC_RECONNECT:-$(persisted_option_default /etc/wireguard-reconnect/automatic-reconnect-enabled 1)}"
AUTOSTART_ENABLED="${ENABLE_AUTOSTART:-$(persisted_option_default /etc/wireguard-reconnect/autostart-enabled 1)}"
CLOCK_SYNC="${WAIT_FOR_CLOCK_SYNC:-$(persisted_option_default /etc/wireguard-reconnect/wait-for-clock-sync 0)}"
CAPTIVE_PORTAL_ENABLED="${ENABLE_CAPTIVE_PORTAL:-$(persisted_option_default /etc/wireguard-reconnect/captive-portal-enabled 1)}"
AUTO_PORTAL_ENABLED="${ENABLE_AUTO_PORTAL:-$(persisted_option_default /etc/wireguard-reconnect/auto-portal-enabled 1)}"
CONNECT_ON_INSTALL_ENABLED="${CONNECT_ON_INSTALL:-$(persisted_option_default /etc/wireguard-reconnect/connect-on-install 1)}"
validate_boolean_option() {
    local name="$1" value="$2"
    [ "$value" = "0" ] || [ "$value" = "1" ] || {
        echo "$name must be 0 or 1" >&2
        exit 1
    }
}
validate_boolean_option ENABLE_TAILSCALE_INTEGRATION "$TAILSCALE_ENABLED"
validate_boolean_option ENABLE_KILLSWITCH "$KILLSWITCH_ENABLED"
validate_boolean_option ENABLE_AUTOMATIC_RECONNECT "$AUTOMATIC_RECONNECT_ENABLED"
validate_boolean_option ENABLE_AUTOSTART "$AUTOSTART_ENABLED"
validate_boolean_option WAIT_FOR_CLOCK_SYNC "$CLOCK_SYNC"
if [ "$CLOCK_SYNC" = 1 ]; then
    if [ "$KILLSWITCH_ENABLED" = 1 ]; then
        echo "WAIT_FOR_CLOCK_SYNC requires ENABLE_KILLSWITCH=0 because the boot guard blocks NTP." >&2
        exit 1
    fi
    if [ "$CONNECT_ON_INSTALL_ENABLED" = 1 ] && [ ! -e /run/systemd/timesync/synchronized ]; then
        echo "Wait for clock synchronization or set CONNECT_ON_INSTALL=0." >&2
        exit 1
    fi
    if ! systemctl is-enabled --quiet systemd-timesyncd.service; then
        echo "WAIT_FOR_CLOCK_SYNC requires enabled systemd-timesyncd." >&2
        exit 1
    fi
fi
validate_boolean_option ENABLE_CAPTIVE_PORTAL "$CAPTIVE_PORTAL_ENABLED"
validate_boolean_option ENABLE_AUTO_PORTAL "$AUTO_PORTAL_ENABLED"
validate_boolean_option CONNECT_ON_INSTALL "$CONNECT_ON_INSTALL_ENABLED"
if [ "$CAPTIVE_PORTAL_ENABLED" = "1" ] && [ "$KILLSWITCH_ENABLED" != "1" ]; then
    echo "Captive-portal support disabled because its isolated workflow requires the kill switch." >&2
    CAPTIVE_PORTAL_ENABLED=0
fi
if [ "$AUTO_PORTAL_ENABLED" = "1" ] && \
   { [ "$CAPTIVE_PORTAL_ENABLED" != "1" ] || [ "$AUTOMATIC_RECONNECT_ENABLED" != "1" ]; }; then
    echo "Automatic portal detection disabled because it requires the captive portal, kill switch, and automatic reconnect." >&2
    AUTO_PORTAL_ENABLED=0
fi
AUTOSTART_RETRY=0
if [ "$AUTOSTART_ENABLED" = "1" ] && [ "$AUTOMATIC_RECONNECT_ENABLED" = "0" ]; then
    AUTOSTART_RETRY=1
fi

if [ -n "${SSH_CONNECTION:-}${SSH_CLIENT:-}" ] && [ "${ALLOW_REMOTE_INSTALL:-0}" != "1" ]; then
    echo "Refusing remote installation: firewall changes can interrupt SSH." >&2
    echo "Use a local console, or explicitly set ALLOW_REMOTE_INSTALL=1 with an independent recovery path." >&2
    exit 1
fi

required_paths=(
    /usr/bin/install /usr/bin/systemctl /usr/bin/ip
    /usr/bin/wg /usr/bin/wg-quick /usr/bin/curl /usr/bin/flock /usr/bin/nft
    /usr/bin/pkexec /usr/bin/getent /usr/bin/timeout /usr/bin/logger
    /usr/bin/find /usr/bin/awk /usr/bin/sed /usr/bin/tail /usr/bin/stat
    /usr/bin/pkill /usr/bin/grep /usr/bin/seq /usr/bin/cp /usr/bin/mkdir
    /usr/bin/rm /usr/bin/dirname /usr/bin/cut /usr/bin/head /usr/bin/sort
    /usr/bin/date /usr/bin/sleep /usr/bin/id /usr/bin/logname /usr/bin/chmod
    /usr/bin/realpath /usr/bin/env
)
if [ "$CAPTIVE_PORTAL_ENABLED" = "1" ]; then
    required_paths+=(
        /usr/bin/loginctl /usr/bin/iw /usr/bin/runuser /usr/bin/resolvectl
        /usr/bin/sysctl /usr/bin/setsid
    )
fi
for path in "${required_paths[@]}"; do
    [ -x "$path" ] || { echo "Missing required executable: $path" >&2; exit 1; }
done
if [ "$CAPTIVE_PORTAL_ENABLED" = "1" ]; then
    browser_found=0
    for browser in /usr/bin/chromium /usr/bin/brave /usr/bin/google-chrome-stable; do
        [ -x "$browser" ] && browser_found=1
    done
    [ "$browser_found" = "1" ] || {
        echo "Missing a supported browser under /usr/bin (chromium, brave, or google-chrome-stable)" >&2
        exit 1
    }
fi

INSTALL_LOCK_FILE="/run/wireguard-reconnect.install.lock"
exec 7>"$INSTALL_LOCK_FILE"
if ! flock -x -w 30 7; then
    echo "Another WireGuard action or install/uninstall transaction is active; refusing installation." >&2
    exit 1
fi
install_lock_held=1
exec 5>/run/wireguard-reconnect.lock
if ! flock -x -w 30 5; then
    echo "A reconnect action is active; refusing installation." >&2
    exit 1
fi
exec 8>/run/wireguard-portal.lock
if ! flock -x -w 30 8; then
    echo "A captive-portal transaction is active; refusing installation." >&2
    exit 1
fi
action_locks_held=1
if [ -e /run/wireguard-portal.active ]; then
    echo "Captive-portal cleanup is incomplete; refusing installation." >&2
    exit 1
fi

BACKUP_DIR="/var/backups/wireguard-reconnect-$(date +%Y%m%d-%H%M%S)"
install -d -m 0700 "$BACKUP_DIR"
backup_if_present() {
    local path="$1" relative
    [ -e "$path" ] || return 0
    relative="${path#/}"
    mkdir -p "$BACKUP_DIR/$(dirname "$relative")"
    cp -a "$path" "$BACKUP_DIR/$relative"
}

cancel_guard_rollback() {
    exec 6>/run/wg-killswitch.rollback.lock
    flock -x 6
    rm -f /run/wg-killswitch.rollback-token
}

manage_tailscale_transport_rules() {
    local operation="$1" state=/run/wireguard-reconnect.tailscale-transport table family prefix
    table="$(cat "$state" 2>/dev/null)" || return 0
    [[ "$table" =~ ^[0-9]+$ ]] || return 1
    for family in -4 -6; do
        prefix=100.64.0.0/10
        [ "$family" = -4 ] || prefix=fd7a:115c:a1e0::/48
        /usr/bin/ip "$family" rule "$operation" pref 3 fwmark 0x80000/0xff0000 prohibit protocol 242 2>/dev/null || true
        /usr/bin/ip "$family" rule "$operation" pref 2 fwmark 0x80000/0xff0000 lookup "$table" protocol 242 2>/dev/null || true
        /usr/bin/ip "$family" rule "$operation" pref 1 to "$prefix" lookup 52 protocol 242 2>/dev/null || true
    done
    if [ "$operation" = del ]; then
        rm -f "$state"
    fi
}

cleanup_managed_tailscale_rules() {
    local state=/run/wireguard-reconnect.tailscale-rules pref
    [ -r "$state" ] || return 0
    pref="$(/usr/bin/awk -F= '$1 == "V4_MARK_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -4 rule del pref "$pref" fwmark 0x80000/0xff0000 lookup main 2>/dev/null || true
    fi
    pref="$(/usr/bin/awk -F= '$1 == "V6_MARK_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -6 rule del pref "$pref" fwmark 0x80000/0xff0000 lookup main 2>/dev/null || true
    fi
    pref="$(/usr/bin/awk -F= '$1 == "V4_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -4 rule del pref "$pref" to 100.64.0.0/10 lookup 52 2>/dev/null || true
    fi
    pref="$(/usr/bin/awk -F= '$1 == "V6_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -6 rule del pref "$pref" to fd7a:115c:a1e0::/48 lookup 52 2>/dev/null || true
    fi
    rm -f "$state"
}

restore_managed_tailscale_rules() {
    local state=/run/wireguard-reconnect.tailscale-rules pref
    [ -r "$state" ] || return 0
    pref="$(/usr/bin/awk -F= '$1 == "V4_MARK_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -4 rule add pref "$pref" fwmark 0x80000/0xff0000 lookup main 2>/dev/null || true
    fi
    pref="$(/usr/bin/awk -F= '$1 == "V6_MARK_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -6 rule add pref "$pref" fwmark 0x80000/0xff0000 lookup main 2>/dev/null || true
    fi
    pref="$(/usr/bin/awk -F= '$1 == "V4_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -4 rule add pref "$pref" to 100.64.0.0/10 lookup 52 2>/dev/null || true
    fi
    pref="$(/usr/bin/awk -F= '$1 == "V6_PREF" {print $2; exit}' "$state" 2>/dev/null || true)"
    if [[ "$pref" =~ ^[0-9]+$ ]]; then
        /usr/bin/ip -6 rule add pref "$pref" to fd7a:115c:a1e0::/48 lookup 52 2>/dev/null || true
    fi
}

install_project_files() {
    echo "Installing wireguard-reconnect v${PROJECT_VERSION} for ${INTERFACE}..."
    install -Dm644 "$SCRIPT_DIR/VERSION" /usr/local/share/wireguard-reconnect/VERSION
    printf '%s\n' "$INTERFACE" >/usr/local/share/wireguard-reconnect/interface
    printf '%s\n' "$AUTOMATIC_RECONNECT_ENABLED" >/usr/local/share/wireguard-reconnect/automatic-reconnect-enabled
    printf '%s\n' "$CAPTIVE_PORTAL_ENABLED" >/usr/local/share/wireguard-reconnect/captive-portal-enabled
    printf '%s\n' "$KILLSWITCH_ENABLED" >/usr/local/share/wireguard-reconnect/killswitch-enabled
    chmod 0644 /usr/local/share/wireguard-reconnect/interface \
        /usr/local/share/wireguard-reconnect/automatic-reconnect-enabled \
        /usr/local/share/wireguard-reconnect/captive-portal-enabled \
        /usr/local/share/wireguard-reconnect/killswitch-enabled
    install -Dm755 "$SCRIPT_DIR/wireguard-reconnect" /usr/local/bin/wireguard-reconnect
    install -Dm755 "$SCRIPT_DIR/wireguard-portal" /usr/local/bin/wireguard-portal
    install -Dm755 "$SCRIPT_DIR/wireguard-monitor" /usr/local/bin/wireguard-monitor
    install -Dm755 "$SCRIPT_DIR/wireguard-autostart" /usr/local/bin/wireguard-autostart
    install -Dm755 "$SCRIPT_DIR/wg-killswitch" /usr/local/bin/wg-killswitch
    install -Dm755 "$SCRIPT_DIR/wireguard-reconnect-sleep" /usr/lib/systemd/system-sleep/wireguard-reconnect
    install -Dm644 "$SCRIPT_DIR/wireguard-monitor.service" /etc/systemd/system/wireguard-monitor.service
    install -Dm644 "$SCRIPT_DIR/wireguard-autostart.service" /etc/systemd/system/wireguard-autostart.service
    install -Dm644 "$SCRIPT_DIR/wireguard-killswitch.service" /etc/systemd/system/wireguard-killswitch.service
}

write_root_configuration() {
    install -d -m 0700 /etc/wireguard-reconnect
    install -m 0600 /dev/null /etc/wireguard-reconnect/portal-user
    printf '%s\n' "$(id -u "$TARGET_USER")" >/etc/wireguard-reconnect/portal-user
    install -m 0600 /dev/null /etc/wireguard-reconnect/interface
    printf '%s\n' "$INTERFACE" >/etc/wireguard-reconnect/interface
    local option_file
    for option_file in killswitch-enabled automatic-reconnect-enabled autostart-enabled \
        wait-for-clock-sync captive-portal-enabled auto-portal-enabled connect-on-install tailscale-enabled; do
        install -m 0600 /dev/null "/etc/wireguard-reconnect/$option_file"
    done
    printf '%s\n' "$KILLSWITCH_ENABLED" >/etc/wireguard-reconnect/killswitch-enabled
    printf '%s\n' "$AUTOMATIC_RECONNECT_ENABLED" >/etc/wireguard-reconnect/automatic-reconnect-enabled
    printf '%s\n' "$AUTOSTART_ENABLED" >/etc/wireguard-reconnect/autostart-enabled
    printf '%s\n' "$CAPTIVE_PORTAL_ENABLED" >/etc/wireguard-reconnect/captive-portal-enabled
    printf '%s\n' "$AUTO_PORTAL_ENABLED" >/etc/wireguard-reconnect/auto-portal-enabled
    printf '%s\n' "$CONNECT_ON_INSTALL_ENABLED" >/etc/wireguard-reconnect/connect-on-install
    printf '%s\n' "$TAILSCALE_ENABLED" >/etc/wireguard-reconnect/tailscale-enabled
    install -m 0600 /dev/null /etc/wireguard-reconnect/environment
    printf 'WIREGUARD_INTERFACE=%s\nWIREGUARD_TAILSCALE_ENABLED=%s\nWIREGUARD_KILLSWITCH=%s\nWIREGUARD_AUTO_PORTAL=%s\nWIREGUARD_AUTOSTART_RETRY=%s\n' \
        "$INTERFACE" "$TAILSCALE_ENABLED" "$KILLSWITCH_ENABLED" "$AUTO_PORTAL_ENABLED" \
        "$AUTOSTART_RETRY" >/etc/wireguard-reconnect/environment
    printf '%s\n' "$CLOCK_SYNC" >/etc/wireguard-reconnect/wait-for-clock-sync
    printf 'WIREGUARD_WAIT_FOR_CLOCK_SYNC=%s\n' "$CLOCK_SYNC" >>/etc/wireguard-reconnect/environment
    rm -f /etc/wireguard-reconnect/tailscale-operator
    if [ "$AUTO_PORTAL_ENABLED" != "1" ]; then
        rm -f /run/wireguard-portal.autodetect
    fi
    if [ "$CAPTIVE_PORTAL_ENABLED" != "1" ]; then
        rm -f /run/wg-killswitch.portal-candidate
    fi
    if [ "$TAILSCALE_ENABLED" != "1" ]; then
        cleanup_managed_tailscale_rules
    fi
}

install_desktop_status() {
    if [ ! -d "$TARGET_HOME/.local/bin" ]; then
        install -d -m 0755 -o "$TARGET_USER" -g "$(id -gn "$TARGET_USER")" "$TARGET_HOME/.local/bin"
    fi
    install -m 0755 -o "$TARGET_USER" -g "$(id -gn "$TARGET_USER")" \
        "$SCRIPT_DIR/wireguard-status" "$TARGET_HOME/.local/bin/wireguard-status"
}

install_polkit_rule() {
    cat >/etc/polkit-1/rules.d/49-wireguard-reconnect.rules <<EOF
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.policykit.exec" &&
        action.lookup("program") == "/usr/local/bin/wireguard-reconnect" &&
        subject.active && subject.local && subject.user == "$TARGET_USER") {
        return polkit.Result.YES;
    }
});
EOF
    chmod 0644 /etc/polkit-1/rules.d/49-wireguard-reconnect.rules
}

harden_runtime_state() {
    local runtime_log runtime_state
    for runtime_log in /run/wg-killswitch.log /run/wireguard-reconnect.log /run/wireguard-portal.log; do
        : >"$runtime_log"
        chmod 0600 "$runtime_log"
    done
    for runtime_state in /run/wg-killswitch.endpoint /run/wg-killswitch.portal-candidate \
        /run/wireguard-portal.active /run/wireguard-portal.autodetect; do
        [ ! -e "$runtime_state" ] || chmod 0600 "$runtime_state"
    done
}

prearm_guard() {
    [ "$KILLSWITCH_ENABLED" = "1" ] || return 0
    echo "Pre-arming the fail-closed kill switch with a 90-second rollback..."
    if [ "$guard_was_active" = "1" ]; then
        WG_KILLSWITCH_ROLLBACK_ACTION=rearm \
            WG_KILLSWITCH_ROLLBACK_INTERFACE="$prior_guard_interface" \
            /usr/local/bin/wg-killswitch enable-rollback "$INTERFACE"
    else
        /usr/local/bin/wg-killswitch enable-rollback "$INTERFACE"
    fi
    /usr/local/bin/wg-killswitch status >/dev/null
}

disable_selected_unit() {
    local unit="$1"
    systemctl disable --now "$unit"
    ! systemctl is-enabled --quiet "$unit" 2>/dev/null || {
        echo "Could not disable selected opt-out unit: $unit" >&2
        return 1
    }
    ! systemctl is-active --quiet "$unit" 2>/dev/null || {
        echo "Could not stop selected opt-out unit: $unit" >&2
        return 1
    }
}

defer_selected_unit() {
    local unit="$1"
    systemctl stop "$unit"
    ! systemctl is-active --quiet "$unit" 2>/dev/null || {
        echo "Could not defer selected unit until next boot: $unit" >&2
        return 1
    }
}

disable_guard_for_opt_out() {
    [ "$KILLSWITCH_ENABLED" = "0" ] || return 0
    disable_selected_unit wireguard-killswitch.service
    if /usr/bin/nft list tables 2>/dev/null | /usr/bin/grep -Fxq 'table inet wg_killswitch'; then
        /usr/local/bin/wg-killswitch disable
    fi
}

transition_managed_interface() {
    if [ "$prior_iface_was_present" = "1" ] && [ -n "$prior_installed_interface" ] && \
        [ "$prior_installed_interface" != "$INTERFACE" ]; then
        /usr/bin/wg-quick down "$prior_installed_interface"
        manage_tailscale_transport_rules del
        if [ "$KILLSWITCH_ENABLED" = "1" ]; then
            /usr/local/bin/wg-killswitch enable "$INTERFACE"
            /usr/local/bin/wg-killswitch status >/dev/null
        fi
    fi
}

protected_traffic_ok() {
    local code
    /usr/bin/ip -4 route get 9.9.9.9 2>/dev/null | /usr/bin/grep -q " dev ${INTERFACE}\\b" || return 1
    code="$(/usr/bin/curl --interface "$INTERFACE" --silent --show-error --max-time 4 \
        --output /dev/null --write-out '%{http_code}' \
        http://connectivitycheck.gstatic.com/generate_204 2>/dev/null || true)"
    [ "$code" = "204" ] || [ "$code" = "200" ]
}

wait_for_protected_traffic() {
    local _
    for _ in $(seq 1 10); do
        protected_traffic_ok && return 0
        sleep 2
    done
    return 1
}

require_service_active() {
    local unit="$1" context="$2"
    systemctl is-active --quiet "$unit" || {
        echo "$context: $unit" >&2
        return 1
    }
}

release_transaction_locks() {
    flock -u 8
    flock -u 5
    flock -u 7
    action_locks_held=0
    install_lock_held=0
}

start_selected_services() {
    if [ "$AUTOMATIC_RECONNECT_ENABLED" = "1" ]; then
        systemctl enable wireguard-monitor.service
        if [ "$CONNECT_ON_INSTALL_ENABLED" = "1" ]; then
            systemctl restart wireguard-monitor.service
            require_service_active wireguard-monitor.service "Required service stopped before commit"
        else
            defer_selected_unit wireguard-monitor.service
        fi
    else
        disable_selected_unit wireguard-monitor.service
    fi

    if [ "$AUTOSTART_ENABLED" = "1" ]; then
        systemctl enable wireguard-autostart.service
        if [ "$CONNECT_ON_INSTALL_ENABLED" = "1" ]; then
            systemctl restart wireguard-autostart.service
            require_service_active wireguard-autostart.service "Required service stopped before commit"
        else
            defer_selected_unit wireguard-autostart.service
        fi
    else
        disable_selected_unit wireguard-autostart.service
    fi
}

print_install_summary() {
    echo
    echo "Installed wireguard-reconnect v${PROJECT_VERSION} successfully."
    echo "Interface: $INTERFACE"
    echo "Kill switch: $([ "$KILLSWITCH_ENABLED" = "1" ] && echo enabled || echo disabled)"
    echo "Automatic reconnect: $([ "$AUTOMATIC_RECONNECT_ENABLED" = "1" ] && echo enabled || echo disabled)"
    echo "Connect at boot: $([ "$AUTOSTART_ENABLED" = "1" ] && echo enabled || echo disabled)"
    echo "Captive portal: $([ "$CAPTIVE_PORTAL_ENABLED" = "1" ] && echo enabled || echo disabled)"
    echo "Automatic portal detection: $([ "$AUTO_PORTAL_ENABLED" = "1" ] && echo enabled || echo disabled)"
    echo "Connected during install: $([ "$CONNECT_ON_INSTALL_ENABLED" = "1" ] && echo yes || echo no)"
    echo "Tailscale route integration: $([ "$TAILSCALE_ENABLED" = "1" ] && echo enabled || echo disabled)"
    echo "Backup of replaced files: $BACKUP_DIR"
    echo
    systemctl status wireguard-killswitch.service wireguard-monitor.service wireguard-autostart.service --no-pager || true

    echo
    echo "Checking PersistentKeepalive in $INTERFACE config..."
    if grep -q "^[[:space:]]*PersistentKeepalive[[:space:]]*=" "/etc/wireguard/${INTERFACE}.conf"; then
        echo "OK: /etc/wireguard/${INTERFACE}.conf has PersistentKeepalive"
    else
        echo "WARNING: /etc/wireguard/${INTERFACE}.conf is missing PersistentKeepalive (recommended: 25)"
    fi
}

managed_paths=(
    /usr/local/bin/wireguard-reconnect
    /usr/local/bin/wireguard-portal
    /usr/local/bin/wireguard-monitor
    /usr/local/bin/wireguard-autostart
    /usr/local/bin/wg-killswitch
    /usr/local/share/wireguard-reconnect/VERSION
    /usr/local/share/wireguard-reconnect/interface
    /usr/local/share/wireguard-reconnect/automatic-reconnect-enabled
    /usr/local/share/wireguard-reconnect/captive-portal-enabled
    /usr/local/share/wireguard-reconnect/killswitch-enabled
    /usr/lib/systemd/system-sleep/wireguard-reconnect
    /etc/systemd/system/wireguard-monitor.service
    /etc/systemd/system/wireguard-autostart.service
    /etc/systemd/system/wireguard-killswitch.service
    /etc/polkit-1/rules.d/49-wireguard-reconnect.rules
    /etc/wireguard-reconnect/portal-user
    /etc/wireguard-reconnect/interface
    /etc/wireguard-reconnect/environment
    /etc/wireguard-reconnect/killswitch-enabled
    /etc/wireguard-reconnect/automatic-reconnect-enabled
    /etc/wireguard-reconnect/autostart-enabled
    /etc/wireguard-reconnect/wait-for-clock-sync
    /etc/wireguard-reconnect/captive-portal-enabled
    /etc/wireguard-reconnect/auto-portal-enabled
    /etc/wireguard-reconnect/connect-on-install
    /etc/wireguard-reconnect/tailscale-enabled
    /etc/wireguard-reconnect/tailscale-operator
    /run/wireguard-reconnect.enabled
    /run/wireguard-reconnect.autostart-suppressed
    /run/wireguard-reconnect.tailscale-rules
    /run/wireguard-reconnect.tailscale-transport
    /run/wireguard-portal.autodetect
    /run/wg-killswitch.portal-candidate
    "$TARGET_HOME/.local/bin/wireguard-status"
)
for path in "${managed_paths[@]}"; do backup_if_present "$path"; done

prior_installed_interface=""
if [ -r /etc/wireguard-reconnect/interface ]; then
    prior_installed_interface="$(head -n1 /etc/wireguard-reconnect/interface 2>/dev/null || true)"
    [[ "$prior_installed_interface" =~ ^wg[0-9]+$ ]] || {
        echo "Existing installed interface state is invalid; refusing installation." >&2
        exit 1
    }
fi
requested_iface_was_present=0
prior_iface_was_present=0
/usr/bin/ip link show "$INTERFACE" >/dev/null 2>&1 && requested_iface_was_present=1
if [ -n "$prior_installed_interface" ]; then
    /usr/bin/ip link show "$prior_installed_interface" >/dev/null 2>&1 && prior_iface_was_present=1
fi

guard_was_active=0
prior_guard_interface=""
nft_tables="$(/usr/bin/nft list tables 2>/dev/null)" || {
    echo "Cannot query nftables state; refusing firewall installation." >&2
    exit 1
}
if /usr/bin/grep -Fxq 'table inet wg_killswitch' <<<"$nft_tables"; then
    guard_was_active=1
    [ -x /usr/local/bin/wg-killswitch ] || {
        echo "An existing WireGuard policy-drop table has no recovery helper; refusing installation." >&2
        exit 1
    }
    if [ -r /run/wg-killswitch.enabled ]; then
        prior_guard_interface="$(head -n1 /run/wg-killswitch.enabled 2>/dev/null || true)"
    fi
    if ! [[ "$prior_guard_interface" =~ ^wg[0-9]+$ ]] || \
        [ ! -f "/etc/wireguard/${prior_guard_interface}.conf" ]; then
        echo "An existing fail-closed guard has no safely restorable interface state; refusing installation." >&2
        exit 1
    fi
    [ -n "$prior_installed_interface" ] || prior_installed_interface="$prior_guard_interface"
fi
if [ -n "$prior_installed_interface" ] && /usr/bin/ip link show "$prior_installed_interface" >/dev/null 2>&1; then
    prior_iface_was_present=1
fi
monitor_was_enabled=0
monitor_was_active=0
autostart_was_enabled=0
killswitch_was_enabled=0
systemctl is-enabled --quiet wireguard-monitor.service 2>/dev/null && monitor_was_enabled=1
systemctl is-active --quiet wireguard-monitor.service 2>/dev/null && monitor_was_active=1
systemctl is-enabled --quiet wireguard-autostart.service 2>/dev/null && autostart_was_enabled=1
systemctl is-enabled --quiet wireguard-killswitch.service 2>/dev/null && killswitch_was_enabled=1
if [ "$CONNECT_ON_INSTALL_ENABLED" = "0" ] && [ "$prior_iface_was_present" = "1" ] && \
   [ -n "$prior_installed_interface" ] && [ "$prior_installed_interface" != "$INTERFACE" ]; then
    echo "CONNECT_ON_INSTALL=0 cannot migrate an active managed interface; disconnect it first or allow the protected transition." >&2
    exit 1
fi
install_committed=0
rollback_install() {
    local rc=$?
    trap - EXIT
    [ "$install_committed" = "1" ] && exit "$rc"
    echo "Installation failed; rolling back installed files and firewall state." >&2
    # Cancel the timer before any bounded wait for action locks. This is
    # independent of the installed helper and atomic with the timer's decision.
    cancel_guard_rollback
    if [ "$install_lock_held" != "1" ]; then
        if ! flock -x -w 30 7; then
            echo "Could not serialize rollback; installed helpers are retained for manual recovery." >&2
            exit "$rc"
        fi
        install_lock_held=1
    fi
    if [ "$action_locks_held" != "1" ]; then
        if ! flock -x -w 30 5 || ! flock -x -w 30 8; then
            echo "Could not serialize rollback against active actions; helpers are retained." >&2
            exit "$rc"
        fi
        action_locks_held=1
    fi
    systemctl disable --now wireguard-monitor.service wireguard-autostart.service wireguard-killswitch.service 2>/dev/null || true
    cleanup_managed_tailscale_rules
    manage_tailscale_transport_rules del
    # Remove only an interface created by this install attempt, while the guard
    # is still present. A teardown failure retains the new recovery helpers.
    if [ "$requested_iface_was_present" != "1" ] && \
        /usr/bin/ip link show "$INTERFACE" >/dev/null 2>&1; then
        if ! /usr/bin/wg-quick down "$INTERFACE" >/dev/null 2>&1; then
            echo "Rollback could not remove the newly created $INTERFACE; helpers are retained for recovery." >&2
            exit "$rc"
        fi
    fi
    # If a guard existed before the upgrade, never tear down its nftables table:
    # the restored helper atomically replaces it below. Fresh installs must
    # verify removal of any newly created table before helpers are removed.
    if [ "$guard_was_active" != "1" ] && [ -x /usr/local/bin/wg-killswitch ]; then
        if ! /usr/local/bin/wg-killswitch disable >/dev/null 2>&1; then
            echo "Rollback could not remove the new nftables guard; helpers are retained for recovery." >&2
            exit "$rc"
        fi
    fi

    local path backup
    for path in "${managed_paths[@]}"; do
        backup="$BACKUP_DIR/${path#/}"
        if [ -e "$backup" ]; then
            mkdir -p "$(dirname "$path")"
            rm -rf "$path"
            cp -a "$backup" "$path"
        else
            rm -rf "$path"
        fi
    done
    restore_managed_tailscale_rules
    manage_tailscale_transport_rules add
    systemctl daemon-reload 2>/dev/null || true
    if [ "$killswitch_was_enabled" = "1" ]; then systemctl enable wireguard-killswitch.service 2>/dev/null || true; fi
    if [ "$monitor_was_enabled" = "1" ]; then systemctl enable wireguard-monitor.service 2>/dev/null || true; fi
    if [ "$autostart_was_enabled" = "1" ]; then systemctl enable wireguard-autostart.service 2>/dev/null || true; fi
    if [ "$guard_was_active" = "1" ] && [ -x /usr/local/bin/wg-killswitch ]; then
        if ! /usr/local/bin/wg-killswitch enable "$prior_guard_interface" >/dev/null 2>&1; then
            echo "WARNING: prior guard could not be fully restored; the existing policy-drop table was left in place." >&2
        fi
    fi
    if [ "$prior_iface_was_present" = "1" ] && [ -n "$prior_installed_interface" ] && \
        ! /usr/bin/ip link show "$prior_installed_interface" >/dev/null 2>&1; then
        if ! /usr/bin/wg-quick up "$prior_installed_interface" >/dev/null 2>&1; then
            echo "WARNING: prior interface $prior_installed_interface could not be restored; protection remains fail-closed." >&2
        elif [ "$guard_was_active" = "1" ] && [ -x /usr/local/bin/wg-killswitch ]; then
            /usr/local/bin/wg-killswitch enable "$prior_guard_interface" >/dev/null 2>&1 || true
        fi
    fi
    flock -u 8 || true
    flock -u 5 || true
    flock -u 7 || true
    action_locks_held=0
    install_lock_held=0
    if [ "$monitor_was_active" = "1" ]; then systemctl restart wireguard-monitor.service 2>/dev/null || true; fi
    echo "Rollback complete. Backup retained at: $BACKUP_DIR" >&2
    exit "$rc"
}
trap rollback_install EXIT

# Quiesce the event-driven caller before replacing helpers and units. The
# already-armed nftables guard remains active throughout this window.
if [ "$monitor_was_active" = "1" ]; then
    systemctl stop wireguard-monitor.service
fi

install_project_files
write_root_configuration
install_desktop_status
install_polkit_rule
# Older releases logged resolved endpoint values to world-readable runtime files.
# Start a new private log epoch before invoking the upgraded helpers.
harden_runtime_state

systemctl daemon-reload
prearm_guard
disable_guard_for_opt_out
# A configured interface migration is protected by the new guard when enabled
# and is reversed by rollback when the prior interface was active.
transition_managed_interface

if [ "$KILLSWITCH_ENABLED" = "1" ]; then
    systemctl reenable wireguard-killswitch.service
    systemctl start wireguard-killswitch.service
    require_service_active wireguard-killswitch.service "Required service is not active"
fi

if [ "$CONNECT_ON_INSTALL_ENABLED" = "1" ]; then
    # Bring up/idempotently validate the selected interface while install,
    # reconnect, and portal locks are still held.
    WIREGUARD_INSTALL_LOCK_HELD=1 WIREGUARD_RECONNECT_LOCK_HELD=1 \
        WIREGUARD_ACTION_LOCKS_HELD=1 \
        /usr/local/bin/wireguard-reconnect up "$INTERFACE"
    wait_for_protected_traffic || {
        echo "WireGuard traffic was not verified after installation." >&2
        exit 1
    }
else
    # A previous installation or failed link may have left runtime intent. Do
    # not let Waybar or a manually restarted monitor bypass this transaction's
    # explicit defer-until-boot choice.
    rm -f /run/wireguard-reconnect.enabled
    printf '%s\n' "$INTERFACE" >/run/wireguard-reconnect.autostart-suppressed
    chmod 0644 /run/wireguard-reconnect.autostart-suppressed
fi

if [ "$KILLSWITCH_ENABLED" = "1" ]; then
    /usr/local/bin/wg-killswitch status >/dev/null
    # Confirmation is serialized with the timer. Re-verify the selected commit
    # invariants afterward so a timer that won the lock cannot produce a
    # fail-open commit.
    /usr/local/bin/wg-killswitch confirm
    /usr/local/bin/wg-killswitch status >/dev/null
    if [ "$CONNECT_ON_INSTALL_ENABLED" = "1" ]; then
        protected_traffic_ok || {
            echo "Protected traffic failed after rollback confirmation." >&2
            exit 1
        }
    fi
    require_service_active wireguard-killswitch.service "Kill-switch service stopped before commit"
fi

# The timer is gone (when used) and selected invariants are verified. Release
# transaction locks, then start only the explicitly selected automatic callers.
release_transaction_locks
start_selected_services

/usr/bin/pkill -RTMIN+10 -u "$TARGET_USER" waybar 2>/dev/null || true
install_committed=1
trap - EXIT

print_install_summary
