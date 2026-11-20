#!/bin/sh
# iqos_cli installer for macOS and Linux.
#   curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.sh | sh
# Options (environment): IQOS_CLI_VERSION=v1.0.0  IQOS_CLI_INSTALL_DIR=$HOME/bin
set -eu

REPO="yxod/iqos_cli"
VERSION="${IQOS_CLI_VERSION:-latest}"

case "$(uname -s)" in
    Darwin) ASSET="iqos_cli-macos-universal.tar.gz" ;;
    Linux)
        case "$(uname -m)" in
            x86_64|amd64) ASSET="iqos_cli-linux-x86_64.tar.gz" ;;
            aarch64|arm64) ASSET="iqos_cli-linux-aarch64.tar.gz" ;;
            *) echo "Unsupported CPU: $(uname -m)" >&2; exit 1 ;;
        esac ;;
    *) echo "Unsupported OS: $(uname -s). On Windows use scripts/install.ps1." >&2; exit 1 ;;
esac

if [ "$VERSION" = latest ]; then
    BASE="https://github.com/$REPO/releases/latest/download"
else
    BASE="https://github.com/$REPO/releases/download/$VERSION"
fi

fetch() {
    if command -v curl >/dev/null 2>&1; then curl -fsSL "$1" -o "$2"
    elif command -v wget >/dev/null 2>&1; then wget -qO "$2" "$1"
    else echo "curl or wget is required" >&2; exit 1; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "Downloading $ASSET ($VERSION)…"
fetch "$BASE/$ASSET" "$TMP/$ASSET"

if fetch "$BASE/SHA256SUMS.txt" "$TMP/SHA256SUMS.txt" 2>/dev/null; then
    EXPECTED="$(grep " $ASSET\$" "$TMP/SHA256SUMS.txt" | cut -d' ' -f1)"
    if command -v sha256sum >/dev/null 2>&1; then ACTUAL="$(sha256sum "$TMP/$ASSET" | cut -d' ' -f1)"
    else ACTUAL="$(shasum -a 256 "$TMP/$ASSET" | cut -d' ' -f1)"; fi
    if [ -n "$EXPECTED" ] && [ "$EXPECTED" != "$ACTUAL" ]; then
        echo "Checksum mismatch for $ASSET" >&2; exit 1
    fi
fi

tar -xzf "$TMP/$ASSET" -C "$TMP"

DIR="${IQOS_CLI_INSTALL_DIR:-}"
if [ -z "$DIR" ]; then
    DIR="$HOME/.local/bin"
    mkdir -p "$DIR" 2>/dev/null || DIR="/usr/local/bin"
fi
if [ -w "$DIR" ] || mkdir -p "$DIR" 2>/dev/null && [ -w "$DIR" ]; then
    install -m 755 "$TMP/iqos_cli" "$DIR/iqos_cli"
else
    sudo install -m 755 "$TMP/iqos_cli" "$DIR/iqos_cli"
fi
[ "$(uname -s)" = Darwin ] && xattr -d com.apple.quarantine "$DIR/iqos_cli" 2>/dev/null || true

echo "Installed: $DIR/iqos_cli"
case ":$PATH:" in *":$DIR:"*) ;; *) echo "Add $DIR to your PATH to run iqos_cli from anywhere." ;; esac
if [ "$(uname -s)" = Linux ] && [ -f "$TMP/99-iqos.rules" ]; then
    echo "For USB access without sudo: sudo cp $TMP/99-iqos.rules /etc/udev/rules.d/ — or see the README."
fi
