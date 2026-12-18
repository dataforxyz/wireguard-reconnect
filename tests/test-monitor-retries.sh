#!/bin/bash
# Exercise the real monitor event loop with scripted route and curl outcomes.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
export work
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
export PATH="$work:/usr/bin:/bin" WIREGUARD_KILLSWITCH=0 WIREGUARD_AUTO_PORTAL=0
export WIREGUARD_MONITOR_LOCK="$work/lock" WIREGUARD_INTENT_STATE="$work/intent"
export WIREGUARD_PORTAL_STATE="$work/portal" WIREGUARD_RECONNECT_HELPER="$work/helper"
export WIREGUARD_MONITOR_STABILIZE_DELAY=0 WIREGUARD_MONITOR_DEBOUNCE=0
cat >ip <<'EOF'
#!/bin/bash
case "$*" in
    "monitor route link address")
        echo '7: tailscale0: <UP>'
        if [ "$scenario" = wifi ]; then
            for _ in {1..200}; do
                [ ! -s checks ] || break
                /usr/bin/sleep 0.01
            done
            flock lock true
            echo 'default via 192.0.2.1 dev wlan0'
        fi
        for _ in {1..200}; do
            [ ! -f finished ] || exit 0
            /usr/bin/sleep 0.01
        done
        ;;
    "link show wg0") exit 0 ;;
    "-4 route show table main default")
        [ ! -f offline ] || exit 0
        echo 'default via 192.0.2.1 dev wlan0' ;;
    "-4 route get "*)
        read -r result <steps
        sed -i '1d' steps
        echo "$result" >>checks
        echo "$result" >current
        if [ "$result" = route ]; then echo '9.9.9.9 dev wlan0'
        else echo '9.9.9.9 dev wg0'; fi ;;
esac
EOF
cat >curl <<'EOF'
#!/bin/bash
case "$(cat current)" in
    dns) exit 6 ;;
    timeout) echo 204; exit 28 ;;
    login) echo 200 ;;
    ok) echo 204 ;;
    *) exit 1 ;;
esac
EOF
cat >./sleep <<'EOF'
#!/bin/bash
[ "$1" = 3 ] || exit 0
echo "$1" >>delays
case "$scenario" in
    portal|offline) touch "$scenario" finished ;;
esac
EOF
cat >./logger <<'EOF'
#!/bin/bash
case "$*" in
    *'already online'*|*'traffic is verified'*)
        if [ "$scenario" != wifi ] || [ "$(wc -l <checks)" -gt 1 ]; then touch finished; fi ;;
esac
EOF
cat >helper <<'EOF'
#!/bin/bash
echo "$*" >>calls
EOF
cat >systemctl <<'EOF'
#!/bin/bash
echo "$*" >>systemctl.calls
EOF
chmod +x ip curl sleep logger helper systemctl
bash "$repo/wireguard-reconnect-sleep" pre
test ! -e systemctl.calls
bash "$repo/wireguard-reconnect-sleep" post
test "$(cat systemctl.calls)" = 'try-restart wireguard-monitor.service'

run_case() {
    export scenario="$1"
    shift
    rm -f portal offline finished
    : >checks
    : >calls
    : >delays
    printf '%s\n' "$@" >steps
    "$repo/wireguard-monitor" 2>log
    flock lock true
    test -f finished
    test ! -s steps
    if [ "$scenario" != outage ]; then test ! -s calls; fi
}
run_case resume route dns ok
grep -Fq '(1/3): routing check failed' log
grep -Fq '(2/3): DNS check failed' log
test "$(cat delays)" = $'3\n3'
run_case wifi ok timeout ok
grep -Fq 'physical network change (1/3): HTTP check failed (curl exit 28)' log
test "$(cat delays)" = 3
run_case outage login dns timeout ok
grep -Fq '(1/3): HTTP check failed (status 200)' log
test "$(cat calls)" = 'auto-reconnect wg0'
test "$(cat delays)" = $'3\n3'
run_case portal route
run_case offline dns
echo 'Monitor transient, resume, Wi-Fi and outage checks: OK'
