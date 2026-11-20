#!/bin/sh
# Builds a universal (Apple Silicon + Intel) StickTracker.app and zips it for a GitHub release.
# Sign with your Apple Development certificate (found automatically) — macOS hides ad-hoc-signed widgets.
#   scripts/package-app.sh            → dist/StickTracker-macos.zip
#   gh release upload v1.0.0 dist/StickTracker-macos.zip
set -e
cd "$(dirname "$0")/.."
UNIVERSAL=1 macos/build_app.sh
mkdir -p dist
rm -f dist/StickTracker-macos.zip
ditto -c -k --keepParent macos/build/StickTracker.app dist/StickTracker-macos.zip
shasum -a 256 dist/StickTracker-macos.zip
