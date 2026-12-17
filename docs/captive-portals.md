# Captive-portal workflow

Captive-portal support is enabled by default but can be removed from the active
policy with `ENABLE_CAPTIVE_PORTAL=0`. Keep manual isolated portal handling but
disable automatic detection with `ENABLE_AUTO_PORTAL=0`. The workflow requires
the kill switch; `ENABLE_KILLSWITCH=0` automatically disables portal support.
Re-run the installer to change these persisted choices.

When automatic detection is enabled, the monitor starts portal handling only
after a protected WireGuard reconnect
still cannot pass traffic on Wi-Fi. If the Wi-Fi link appears before the
default route, the monitor retries once after the burst of network events.
Manual fallback uses the same transaction:

```bash
make portal
make portal DOMAIN=wifi.example.com
```

## Detection restrictions

Automatic launch requires:

- Wi-Fi as the physical default-route interface;
- VPN intent still on;
- the installer-recorded desktop UID;
- an active, local, non-remote Wayland session;
- two concrete portal-like probe responses; and
- per-BSSID and global rate limits.

The isolated checker asks Google and Cloudflare for HTTP 204 and checks the
expected content from Apple, Microsoft and NeverSSL. Two independent signs of
interception can trigger login even when another service times out or the
network lets some checks through. DNS errors, timeouts and server errors
do not count as interception. A single redirect cannot open a browser.

The browser starts on a plain HTTP address that showed interception. Use
`make portal DOMAIN=wifi.example.com` to supply the login address yourself.
This changes the starting page and keeps the same detection requirements.
Login completes once at least three checks match their expected responses
and fewer than two still indicate interception.

Network, BSSID, route, or session changes
cancel the transaction and return fail-closed.

## Isolated transaction

Automatic and manual modes:

1. acquire the portal lock and verify the host guard;
2. take the selected WireGuard interface down without removing the guard;
3. create the `wgportal` network namespace and veth pair;
4. enable and remember only required per-interface forwarding state;
5. allow namespace DNS, HTTP, HTTPS, and QUIC while rejecting host-service and
   other namespace traffic;
6. check for interception through the physical network;
7. open a Chromium-family browser with a fresh temporary profile only after
   interception is confirmed;
8. resolve and stage the WireGuard endpoint from the isolated namespace;
9. verify removal of browser/profile, namespace, NAT table, veth, and forwarding
   changes; and
10. reconnect WireGuard and verify route and real HTTP traffic.

Temporary IPv4 policy rules keep the portal browser and its replies on the
physical network even when a Tailscale exit node supplies a default route.
The helper reserves priority 100 during login and stops if it is already
occupied. It removes both rules during cleanup. It leaves the Tailscale daemon,
exit-node selection and DNS preferences alone. Normal host traffic stays
behind the kill switch.

Endpoint candidates discovered during portal mode remain runtime-only until
traffic succeeds through WireGuard. They cannot overwrite ordinary persistent
endpoint state before verification.

## Privacy and failure behavior

No normal host process receives direct underlay access. The temporary browser
has no regular cookies, extensions, password manager, sync state, or normal
profile. Closing it, cancellation, timeout, cleanup failure, or reconnect
failure leaves the host fail-closed.

The local and Docker-backed simulations do not touch live WireGuard or the host
ruleset:

```bash
make portal-simulate
make portal-container-simulate
```

The simulators exercise redirect/login/HTTP-204 transitions and, when supported,
a throwaway user/network namespace proving that web traffic works while
non-web and host-veth services remain blocked.
