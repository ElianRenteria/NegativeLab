#!/bin/bash
# Builds a release binary and wraps it as dist/NegativeLab.app.
#   ./scripts/build-app.sh             build only
#   ./scripts/build-app.sh --install   build, then copy to /Applications
# The icon (scripts/AppIcon.icns) is drawn by scripts/make-icon.swift; to change it:
#   swift scripts/make-icon.swift /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o scripts/AppIcon.icns
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/NegativeLab"

APP="dist/NegativeLab.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NegativeLab"
cp scripts/Info.plist "$APP/Contents/Info.plist"
cp scripts/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    DEST="/Applications/NegativeLab.app"
    if pgrep -x NegativeLab >/dev/null; then
        echo "NegativeLab is running. Quit it, then run this again." >&2
        exit 1
    fi
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    touch "$DEST"
    echo "Installed $DEST"
fi
