#!/bin/sh
# Installs the Cmd+S tab switcher autoconfig into Firefox.app. Re-run after a Firefox update if Cmd+S stops working.
set -e
APP="${1:-/Applications/Firefox.app}"
SRC="$(cd "$(dirname "$0")" && pwd)"
RES="$APP/Contents/Resources"
if ! sudo -v; then
	echo "sudo needs a password. Run this from an interactive terminal." >&2
	exit 1
fi
if ! sudo mkdir -p "$RES/defaults/pref"; then
	echo "macOS blocked the write. Allow your terminal app in System Settings > Privacy & Security > App Management, restart it, and run this again." >&2
	exit 1
fi
sudo cp "$SRC/defaults/pref/autoconfig.js" "$RES/defaults/pref/autoconfig.js"
sudo cp "$SRC/firefox.cfg" "$RES/firefox.cfg"
echo "Installed into $APP. Quit Firefox fully (Cmd+Q) and reopen it."
