#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="WuxPro"
BUNDLE_ID="dev.phuc.wux-pro"
VERSION="1.0.0"
BIN_PATH="$ROOT_DIR/.build/release/$APP_NAME"
CORE_PATH="$ROOT_DIR/.build/release/libWuxCore.dylib"
OUT_APP="$ROOT_DIR/dist/$APP_NAME.app"

(cd "$ROOT_DIR" && swift build -c release)

rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS" "$OUT_APP/Contents/Resources" "$OUT_APP/Contents/Frameworks"

cp "$BIN_PATH" "$OUT_APP/Contents/MacOS/$APP_NAME"
chmod +x "$OUT_APP/Contents/MacOS/$APP_NAME"
cp "$CORE_PATH" "$OUT_APP/Contents/Frameworks/libWuxCore.dylib"

cat > "$OUT_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>WUX Pro</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>WUX Pro controls window switching and system shortcuts.</string>
</dict>
</plist>
EOF

cp "$ROOT_DIR/Resources/AppIcon.icns" "$OUT_APP/Contents/Resources/AppIcon.icns"

printf "APPL????" > "$OUT_APP/Contents/PkgInfo"

"$ROOT_DIR/scripts/sign.sh" "$OUT_APP"
echo "Bundled: $OUT_APP"
