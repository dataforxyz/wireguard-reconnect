# Tailscale integration

wireguard-reconnect separates Tailscale transport exceptions from optional
policy-rule repair. It never starts or reconfigures Tailscale.

## Route Tailscale through WireGuard

After updating the installed helper, run these commands from the repository:

```bash
make tailscale-auto
make tailscale-on
make tailscale-status
make tailscale-off
```

The setting defaults to off. Changes apply immediately when WireGuard is
connected, and the saved choice applies on future connections. Connected
WireGuard carries Tailscale's marked Linux transport, including relay and peer
connections. Tailnet destinations and MagicDNS can still use Tailscale's own
routing table. Disconnecting WireGuard removes the override until the next
connection. Turning the setting off restores the existing routing behavior,
including any separately configured policy-rule repair.

The setting uses the default route installed by a standard full-tunnel
`wg-quick` configuration and requires policy rule priorities 1–3 for each
address family. If one family has no WireGuard route, marked traffic for that
family is blocked while the override is active. Check the route with the marked
`ip route get` commands below.

## Automatic routing

Choose **Automatically manage Tailscale routing** from the middle-click menu
or run `make tailscale-auto`. Auto requires `jq` and the Tailscale CLI.
It checks routing when selected, when WireGuard connects, and when the
running monitor detects a change of uplink. Manual On or Off cancels Auto.

Auto temporarily restores normal routing and pings up to two online peers
by Tailscale IPv4 address, preferring active peers. A relay response counts.
After two failed rounds it tries the same peers through WireGuard. It keeps
the override only if a peer responds. With no online peers or no response
on either path, it uses normal routing. This check can take about 20 seconds
and briefly interrupt Tailscale connections. Use On if Tailscale transport
must always use the connected WireGuard tunnel.

`make tailscale-status` shows the mode and whether Auto has applied the override.
See `journalctl -t wireguard-reconnect` for the reason.

## Bypass scope

There are two distinct behaviors:

1. **The kill switch follows the saved transport setting.** By default,
   Tailscale's marked sockets can use the physical uplink. With
   `make tailscale-on`, both normal and emergency guards drop marked traffic
   headed for the physical uplink, even while a reconnect rebuilds routing
   rules. Loopback, WireGuard and `tailscale0` remain available. Unmarked
   traffic retains the usual LAN and tailnet destination exceptions.
2. **Policy-rule repair is explicit opt-in.** With
   `ENABLE_TAILSCALE_INTEGRATION=1`, the installer records the choice and the
   reconnect helper installs the rules even while `tailscaled` is starting,
   so its control connection can complete before tailnet routes arrive.
   If WireGuard's full-tunnel rules would win first, it adds root-owned,
   tracked rules immediately ahead of them: a mark
   rule sends only Tailscale's encrypted transport sockets through the normal
   uplink, and destination rules send tailnet traffic to table 52. Ordinary
   public traffic and general DNS remain on WireGuard. Empty table-52 lookups
   fall through to the existing routing policy; routes received after login
   become usable without another WireGuard reconnect. The helper preserves unrelated rules. If an older reconnect put the
   matching WireGuard full-tunnel and main-table suppression rules at
   priority zero, it moves that pair to free priorities 10 and 11. Before
   bringing the tunnel back up, it removes its own tracked rules so
   `wg-quick` can allocate priorities normally. The monitor checks for lost
   transport rules on Tailscale link-up and during network health checks.

Enable or disable policy-rule repair by re-running the transactional installer.
After the first explicit opt-in, later upgrades retain the recorded value when
the option is omitted:

```bash
sudo ENABLE_TAILSCALE_INTEGRATION=1 ./install.sh
sudo ENABLE_TAILSCALE_INTEGRATION=0 ./install.sh
```

Disabling removes only a rule recorded as project-owned. An absent runtime state
file is normal when an adequate pre-existing rule already precedes WireGuard.

## What it does not configure

The integration does **not** run `tailscale up`, change DNS or
`--accept-routes`, advertise routes, or select/configure an exit node. Configure
those behaviors with Tailscale itself. Existing exit-node policy is outside the
tested integration and may have additional ordering requirements; this project
only manages destination rules for already-active tailnet routes alongside the
WireGuard full tunnel.

## State and verification

```bash
sudo cat /etc/wireguard-reconnect/tailscale-enabled
sudo cat /run/wireguard-reconnect.tailscale-rules 2>/dev/null || true
sudo tailscale status
ip -4 route show table 52
ip -6 route show table 52
ip -4 rule show | grep -E '100\.64\.0\.0/10|lookup 51820'
ip -6 rule show | grep -E 'fd7a:115c:a1e0::/48|lookup 51820'
ip -4 route get 192.0.2.1 mark 0x80000
ip -6 route get 2001:db8::1 mark 0x80000
```

On disable, uninstall, or failed-install rollback, only rules recorded in the
root-only runtime state file are removed or restored.

The same exception principle applies to loopback, DHCP, LAN/private
destinations, local Docker/bridge interfaces, and the configured WireGuard UDP
endpoint. These are narrow reachability exceptions, not isolation from hostile
services reachable on those networks. See
[Kill-switch exceptions](../README.md#kill-switch-exceptions).
