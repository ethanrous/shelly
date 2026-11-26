#!/bin/sh
# Removes the Cmd+S tab switcher autoconfig from Firefox.app.
set -e
RES="${1:-/Applications/Firefox.app}/Contents/Resources"
sudo rm -f "$RES/defaults/pref/autoconfig.js" "$RES/firefox.cfg"
echo "Removed. Restart Firefox."
