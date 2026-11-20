#!/bin/sh
# StickTracker.app installer for macOS (menu-bar app).
#   curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install-app.sh | sh
# Downloads the latest release, checks SHA256SUMS.txt, installs to /Applications, clears the
# Gatekeeper quarantine flag and launches the app. Option: IQOS_CLI_VERSION=v1.0.0
set -eu

REPO="yxod/iqos_cli"
VERSION="${IQOS_CLI_VERSION:-latest}"
ASSET="StickTracker-macos.zip"
DEST="/Applications/StickTracker.app"

[ "$(uname -s)" = Darwin ] || { echo "StickTracker.app is for macOS. On Windows use scripts/install-tray.ps1." >&2; exit 1; }

if [ "$VERSION" = latest ]; then BASE="https://github.com/$REPO/releases/latest/download"
else BASE="https://github.com/$REPO/releases/download/$VERSION"; fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "Downloading $ASSET ($VERSION)…"
curl -fsSL "$BASE/$ASSET" -o "$TMP/$ASSET"
if curl -fsSL "$BASE/SHA256SUMS.txt" -o "$TMP/SHA256SUMS.txt" 2>/dev/null; then
    EXPECTED="$(grep " $ASSET\$" "$TMP/SHA256SUMS.txt" | cut -d' ' -f1)"
    ACTUAL="$(shasum -a 256 "$TMP/$ASSET" | cut -d' ' -f1)"
    if [ -n "$EXPECTED" ] && [ "$EXPECTED" != "$ACTUAL" ]; then echo "Checksum mismatch for $ASSET" >&2; exit 1; fi
fi
ditto -x -k "$TMP/$ASSET" "$TMP/app"

pkill -x StickTracker 2>/dev/null && sleep 1 || true
if [ -w /Applications ]; then
    rm -rf "$DEST" && ditto "$TMP/app/StickTracker.app" "$DEST"
else
    sudo rm -rf "$DEST" && sudo ditto "$TMP/app/StickTracker.app" "$DEST"
fi
# The build is not notarized: remove the quarantine flag so Gatekeeper lets it start.
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || sudo xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" 2>/dev/null || true
open "$DEST"
echo "Installed: $DEST — look for the flame icon in the menu bar."
