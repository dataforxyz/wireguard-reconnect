#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import json
import re
from pathlib import Path

manifest = json.loads(Path("manifest.json").read_text())
assert manifest["schemaVersion"] == 1
assert Path("preview.png").read_bytes().startswith(b"\x89PNG\r\n\x1a\n")
assert manifest["license"] == "GPL-3.0-or-later"
assert manifest["version"] == Path("VERSION").read_text().strip()
assert manifest["author"] == "dataforxyz"
assert manifest["barWidget"]["allowMultiple"] is False
assert manifest["barWidget"]["defaultSection"] == "tray"
widget = Path(manifest["entryPoints"]["barWidget"]).read_text()
assert f'moduleName: "{manifest["id"]}"' in widget
assert "WIREGUARD_AUTORECONNECT=0" in widget
assert "WIREGUARD_CLICK_MENU=1" in widget
catalog = json.loads(Path("i18n/en.json").read_text())
assert set(re.findall(r'"((?:popup|status)\.[A-Za-z]+)"', widget)) <= catalog.keys()
assert "Qt.MiddleButton" in widget
assert "Qt.LeftButton" in widget and "Qt.RightButton" not in widget
PY

if command -v omarchy-plugin-validate >/dev/null; then
    omarchy-plugin-validate .
fi

# Exercise first-run confirmation without invoking a real system installer.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" PATH="$tmp:$PATH"
cat >"$tmp/gum" <<'STUB'
#!/bin/bash
[[ $1 == confirm && $ANSWER == yes ]]
STUB
cat >"$tmp/sudo" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" >"$HOME/request"
STUB
chmod +x "$tmp/gum" "$tmp/sudo"
rc=0
ANSWER=no ./bin/plugin-setup >/dev/null || rc=$?
test "$rc" = 130
test ! -e "$tmp/request"
ANSWER=yes ./bin/plugin-setup >/dev/null
test "$(cat "$tmp/request")" = "$PWD/install.sh"

cat >"$tmp/omarchy-launch-floating-terminal-with-presentation" <<'STUB'
#!/bin/bash
printf '%s\n' "$1" >"$HOME/launch"
STUB
chmod +x "$tmp/omarchy-launch-floating-terminal-with-presentation"
rc=0
./bin/plugin-control || rc=$?
test "$rc" = 127
test ! -e "$tmp/launch"
./bin/plugin-control menu
test "$(cat "$tmp/launch")" = "$(printf '%q' "$PWD/bin/plugin-setup")"
echo 'Omarchy plugin and confirmation tests: OK'
