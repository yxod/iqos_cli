#!/bin/sh
# Builds a universal (Apple Silicon + Intel) StickTracker.app and zips it for a GitHub release.
# Release builds are signed ad-hoc so no personal certificate (name, Team ID) ends up in public files.
# The menu-bar app works; for the desktop widget, users build it themselves with macos/install.sh.
#   scripts/package-app.sh            → dist/StickTracker-macos.zip
#   gh release upload v1.0.0 dist/StickTracker-macos.zip
set -e
cd "$(dirname "$0")/.."
UNIVERSAL=1 SIGN_IDENTITY="${SIGN_IDENTITY:--}" macos/build_app.sh
mkdir -p dist
rm -f dist/StickTracker-macos.zip
ditto -c -k --keepParent macos/build/StickTracker.app dist/StickTracker-macos.zip
shasum -a 256 dist/StickTracker-macos.zip
