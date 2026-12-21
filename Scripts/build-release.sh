#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

if [[ ! -f "Resources/AppIcon.icns" ]]; then
  bash Scripts/generate-icon.sh
fi

bash Scripts/fetch-sparkle.sh
sparkle="$PROJECT_DIR/Vendor/Sparkle"
swift build --build-system native --sdk "$(xcrun --sdk macosx --show-sdk-path)" -c release \
  -Xswiftc -F -Xswiftc "$sparkle" -Xlinker -F -Xlinker "$sparkle" \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks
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
    <string>2.0.1</string>
    <key>CFBundleVersion</key>
    <string>10</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>SUFeedURL</key>
    <string>https://github.com/sherlockzang/MacStat/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>irtw7oavuZpVFxMvGlo1nIf+7/g8zheCEkzZBBPODug=</string>
    <key>SURequireSignedFeed</key>
    <true/>
    <key>SURequireFeedBundleIdentifier</key>
    <true/>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUScheduledCheckInterval</key>
    <integer>86400</integer>
    <key>SUAutomaticallyUpdate</key>
    <false/>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

mkdir -p "$APP_DIR/Contents/Frameworks"
ditto "$sparkle/Sparkle.framework" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$APP_DIR/Contents/Resources/Sparkle-LICENSE.txt"
otool -L "$APP_DIR/Contents/MacOS/MacStat" | grep -F '@rpath/Sparkle.framework/'
codesign --force --sign - "$APP_DIR/Contents/Helpers/macstat-helper"
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
echo "Built and signed $APP_DIR"
