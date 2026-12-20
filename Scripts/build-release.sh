#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

if [[ ! -f "Resources/AppIcon.icns" ]]; then
  bash Scripts/generate-icon.sh
fi

swift build --build-system native --sdk "$(xcrun --sdk macosx --show-sdk-path)" -c release
BIN_DIR="$(swift build --build-system native --sdk "$(xcrun --sdk macosx --show-sdk-path)" --show-bin-path -c release)"

sdk="$(otool -l "$BIN_DIR/MacStat" | awk '$1 == "sdk" {print $2; exit}')"
if [[ -z "$sdk" || "${sdk%%.*}" -lt 26 ]]; then
    echo "MacStat needs to link against macOS SDK 26 or newer (found $sdk)." >&2
    exit 1
fi
APP_DIR="$PROJECT_DIR/dist/MacStat.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Helpers"
mkdir -p "$APP_DIR/Contents/Resources"

cp -f "$BIN_DIR/MacStat" "$APP_DIR/Contents/MacOS/MacStat"
cp -f "$BIN_DIR/macstat-helper" "$APP_DIR/Contents/Helpers/macstat-helper"
chmod 755 "$APP_DIR/Contents/MacOS/MacStat" "$APP_DIR/Contents/Helpers/macstat-helper"
cp -f "Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>MacStat</string>
    <key>CFBundleExecutable</key>
    <string>MacStat</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.macstat.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacStat</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.3.3</string>
    <key>CFBundleVersion</key>
    <string>7</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
echo "Built and signed $APP_DIR"
