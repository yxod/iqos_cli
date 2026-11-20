#!/bin/sh
# Builds the app and installs it to /Applications (the widget and login item are tied to that location).
set -e
cd "$(dirname "$0")"
./build_app.sh

SRC="$(pwd)/build/StickTracker.app"
DST="/Applications/StickTracker.app"
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

pkill -x StickTracker 2>/dev/null && sleep 1 || true

# Unregister the copy in build/ so the widget does not stick to it.
pluginkit -r "$SRC/Contents/PlugIns/StickTrackerWidget.appex" 2>/dev/null || true
"$LSR" -u "$SRC" 2>/dev/null || true

rm -rf "$DST"
ditto "$SRC" "$DST"
"$LSR" -f -R "$DST"
pluginkit -a "$DST/Contents/PlugIns/StickTrackerWidget.appex"

open "$DST"
echo "Installed: $DST"
