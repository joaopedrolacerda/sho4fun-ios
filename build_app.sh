#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "ðŸ”¨ Compilando Shot4Fun (Swift release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/Shot4Fun"
APP_DIR="$SCRIPT_DIR/Shot4Fun.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Shot4Fun"
cp "$SCRIPT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/Shot4Fun"

# Ad-hoc codesign so macOS Screen Recording permissions stick cleanly across launches
if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$APP_DIR" || true
fi

echo ""
echo "âœ… Pronto: $APP_DIR"
echo "   Para abrir: open \"$APP_DIR\""
echo "   Para instalar: arraste Shot4Fun.app para /Applications"
