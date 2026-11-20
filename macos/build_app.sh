#!/bin/sh
# Builds StickTracker.app (with the desktop widget) into build/
set -e
cd "$(dirname "$0")"
# UNIVERSAL=1 builds for Apple Silicon and Intel (needs Xcode).
if [ "$UNIVERSAL" = 1 ]; then
    [ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
    ARCHS="arm64 x86_64"
    swift build -c release --arch arm64 --arch x86_64
    BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
    ARCHS="$(uname -m)"
    swift build -c release
    BIN="$(swift build -c release --show-bin-path)"
fi
APP=build/StickTracker.app
# Sign with an Apple Development certificate when available (macOS hides ad-hoc-signed widgets), else ad-hoc.
# SIGN_IDENTITY=- forces ad-hoc (used for public releases: no personal name in the signature).
if [ -n "${SIGN_IDENTITY:-}" ]; then
    SIGN="$SIGN_IDENTITY"
else
    SIGN=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')
    SIGN=${SIGN:--}
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/StickTracker" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"

# Widget: a WidgetKit extension built directly with swiftc. -e _NSExtensionMain is required.
WX="$APP/Contents/PlugIns/StickTrackerWidget.appex"
mkdir -p "$WX/Contents/MacOS"
SLICES=""
for A in $ARCHS; do
    swiftc -O -parse-as-library -application-extension \
        -module-name StickTrackerWidget \
        -target "$A-apple-macos14.0" \
        -sdk "$(xcrun --show-sdk-path)" \
        Widget/StickWidget.swift Sources/StickCore/WidgetSnapshot.swift \
        -Xlinker -e -Xlinker _NSExtensionMain \
        -o "build/StickTrackerWidget-$A"
    SLICES="$SLICES build/StickTrackerWidget-$A"
done
lipo -create $SLICES -output "$WX/Contents/MacOS/StickTrackerWidget"
rm -f $SLICES
cp Widget/Info.plist "$WX/Contents/"
codesign --force --timestamp=none --sign "$SIGN" --entitlements Widget/Widget.entitlements "$WX"

codesign --force --timestamp=none --sign "$SIGN" "$APP"
echo "Built: $(pwd)/$APP"
