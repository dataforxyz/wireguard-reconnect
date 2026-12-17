#!/bin/bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Exercise the same parallel probes and decision logic used in production.
# shellcheck disable=SC1090
source <(sed '/^case /,$d' "$REPO_DIR/wireguard-portal")

ip() {
    [ "$1 $2 $3 $4" = "netns exec wgportal curl" ] || return 1
    case "${!#}" in
        "$CHECK_URL") printf '\n204' ;;
        "$SECONDARY_CHECK_URL") printf '\n204' ;;
        "$APPLE_CHECK_URL") printf '<title>Success</title>\n200' ;;
        "$MICROSOFT_CHECK_URL") printf '%s' "$microsoft" ;;
        "$NEVERSSL_CHECK_URL")
            printf '%s' "$neverssl"
            return "$curl_status"
            ;;
        *) return 1 ;;
    esac
}

# A walled garden may allow the original detectors and Apple through.
microsoft=$'Sign in\n200'
neverssl=$'\n302'
curl_status=0
run_probe_set wgportal
[[ $PROBE_PORTAL_COUNT == 2 && $PROBE_ONLINE_COUNT == 3 ]]
[[ $PROBE_BROWSER_URL == "$MICROSOFT_CHECK_URL" ]]
if probes_confirm_online; then exit 1; fi

# An incomplete transfer must not count as a second interception.
curl_status=28
run_probe_set wgportal
[[ $PROBE_PORTAL_COUNT == 1 ]]
microsoft=$'Microsoft Connect Test\n200'
probe_online wgportal
[[ $PROBE_ONLINE_COUNT == 4 && $PROBE_PORTAL_COUNT == 0 ]]
curl_status=0
neverssl=$'<title>NeverSSL</title>\n200'
probe_online wgportal
[[ $PROBE_ONLINE_COUNT == 5 && -z "$PROBE_BROWSER_URL" ]]

[[ $(classify_probe_response 511 204 '' '') == portal ]]
[[ $(classify_probe_response 500 204 '' '') == unknown ]]
[[ $(classify_probe_response 000 204 '' '') == unknown ]]
[[ $(classify_probe_response 200 204 '' 'login') == portal ]]
[[ $(classify_probe_response 200 200 Success 'login') == portal ]]
printf 'captive portal probe classification tests: OK\n'
