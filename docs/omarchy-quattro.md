# Omarchy Quattro desktop integration

`main` contains the Quattro native-menu port. The preceding `main` is preserved
as `archive/pre-quattro-20261115`; this is a historical reference, not a maintained
legacy release. To inspect or install that older version from a separate clone:

```bash
git clone --branch archive/pre-quattro-20261115 https://github.com/dataforxyz/wireguard-reconnect.git wireguard-reconnect-legacy
```

Read the [installer and rollback guide](installer.md) before any privileged
installation. Selecting a Git branch alone does not change the running VPN.

## What changed

`wireguard-status` opens recovery choices using `omarchy-menu-select`, with
Zenity as a fallback. It no longer depends on Walker for that menu. Closing the
picker leaves VPN connection and leak-protection state unchanged. Menu choices
retain the existing fixed privileged helper actions.

This desktop port does not change routes, keys, kill-switch rules, or Tailscale
settings. Tailscale integration remains an explicit installer option; it does
not log in or run `tailscale up`. See [Tailscale integration](tailscale.md).

## Native Omarchy plugin

Install and enable the tray widget from your regular user account:

```bash
omarchy plugin add https://github.com/dataforxyz/wireguard-reconnect.git --enable
```

Omarchy manages the widget and its placement. Adding the plugin only installs
QML and scripts under the plugin checkout. It does not install system services,
connect a tunnel, or alter firewall rules.

The menu closes as soon as you choose an action. You can reopen it while
a reconnect is running. The privileged helper still serializes changes, and
notifications report the result. If the Tailscale status lookup times out,
WireGuard controls remain available. During an isolated captive portal login,
the controls stay locked until the session ends.

Left-click opens the status panel, which displays connection status, the
kill-switch intent marker, interface traffic counters, an estimated interface
age, and available recovery controls. The marker reports the runtime intent
file used by this tool. It does not independently inspect nftables. Interface
age is approximated from the sysfs directory modification time because Linux
sysfs does not expose interface creation time. Traffic totals come from local
network interface counters and reset when the interface is recreated. The
plugin uses `jq` for its local status and counter output, which is included with
Omarchy. Status polling is passive. The panel can refresh counters while it is open. Actions
continue to use the existing privileged helper and fixed action list.

When the system backend is missing, choose **Set up** in the panel or
middle-click. The setup asks before invoking the system installer and requires `gum` plus
`sudo`. The first install defaults enable the kill switch, boot connection, automatic reconnect,
and captive-portal features, and connect WireGuard immediately. Existing saved
settings are preserved during upgrades. Read the [installer guide](installer.md)
before setup, especially if a failed connection could interrupt your network.

### Update and remove

```bash
omarchy plugin update dataforxyz.wireguard-reconnect
cd ~/.config/omarchy/plugins/dataforxyz.wireguard-reconnect
sudo ./install.sh
```

The first command updates the widget checkout. The last two commands update
the root-owned helpers and services. The installer retains
previously saved feature choices. Omarchy plugin disable/remove affects only
the widget. To remove the system integration too, run `make uninstall` from the
checkout before removing the plugin. The uninstall disconnects the tunnel and
removes the kill switch. It leaves `/etc/wireguard` and installer backups in
place. See [rollback details](installer.md).

To hide or restore the icon, use `omarchy plugin disable dataforxyz.wireguard-reconnect`
or `omarchy plugin enable dataforxyz.wireguard-reconnect`. To delete the checkout,
run `omarchy plugin remove dataforxyz.wireguard-reconnect`.

### Migrating from the private status widget

Verify the native plugin first. Then remove the `custom.wireguard` item from
your bar configuration and any dotfiles that generate it. Other widgets can
continue to use the shared `StatusWidget.qml` module.

### Optional legacy Waybar integration

Older Waybar desktops can consume the same JSON helper. This configuration is
for Waybar, not Quattro’s shell.json:

```jsonc
"custom/wireguard": {
  "exec": "wireguard-status",
  "return-type": "json",
  "interval": 10,
  "signal": 10,
  "on-click-middle": "wireguard-status toggle"
}
```

The legacy example uses the helper’s configured autoreconnect policy. Set
`WIREGUARD_AUTORECONNECT=0` in its exec command for passive polling if desired.
Neither desktop integration changes saved VPN credentials.

## NetworkManager ordering

The migrated Quattro workstation uses NetworkManager. The helpers observe
kernel netlink/link/route state and wait for a physical route. The repository’s
base service units retain their old iwd/networkd `After=` entries; those entries
do not start or enable the old network managers.

The migration added this ordering drop-in for both
`wireguard-autostart.service` and `wireguard-monitor.service`:

```ini
[Unit]
After=NetworkManager.service
```

Use `/etc/systemd/system/UNIT.service.d/90-quattro-network.conf` for each unit,
with administrator authorization, then reload systemd definitions. This guide
does not direct stopping services or switching network managers. Wi-Fi profile
migration, live kill-switch verification, and peer reachability are separate
checks; preserve an independent recovery path before changing networking.

## Validation limits

Mocked tests cover menu dispatch, closing the picker, connection intent,
portal isolation status, and safe click bindings. The migrated workstation has
live VPN/Tailscale connectivity evidence, but that is not proof that every
NetworkManager, captive-portal, suspend/resume, or Wi-Fi-roaming scenario works.
The [testing guide](testing.md) distinguishes fixtures, namespace checks, and
real network acceptance. Never use a production connection for failure tests
without a coordinated recovery path.
