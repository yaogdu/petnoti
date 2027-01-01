#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="PetNoti"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
BUILD_BIN="$ROOT_DIR/.build/release/$APP_NAME"

cd "$ROOT_DIR"
CLANG_MODULE_CACHE_PATH=/tmp/petnoti-clang-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/petnoti-swift-cache swift build -c release --disable-sandbox

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BUILD_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
# Strip local build-path debug symbols (N_OSO / STABS) before signing
strip -S -x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>PetNoti</string>
    <key>CFBundleExecutable</key>
    <string>PetNoti</string>
    <key>CFBundleIdentifier</key>
    <string>com.toby.petnoti</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>PetNoti</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Prefer a local Developer ID Application certificate SHA-1 (or explicit PETNOTI_SIGN_ID)
# so macOS TCC preserves Full Disk Access across rebuilds; gracefully fall back to ad-hoc if unavailable.
SIGN_ID="${PETNOTI_SIGN_ID:-}"
if [ -z "$SIGN_ID" ]; then
    SIGN_ID="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk '/Developer ID Application:/ && !found {print $2; found=1}' )"
fi
if [ -n "$SIGN_ID" ]; then
    codesign --force --deep --options runtime --sign "$SIGN_ID" --identifier "com.toby.petnoti" "$APP_BUNDLE"
else
    codesign --force --deep --sign - --identifier "com.toby.petnoti" "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE"

# Install directly to /Applications/PetNoti.app when writable
if [ -w "/Applications" ]; then
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
    echo "Installed /Applications/$APP_NAME.app"
fi
