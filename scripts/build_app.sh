#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ClipLite"
BUNDLE_ID="dev.cliplite.app"
APP_VERSION="${CLIPLITE_VERSION:-1.3.0}"
BUILD_NUMBER="${CLIPLITE_BUILD_NUMBER:-6}"
TARGET_ARCH="${CLIPLITE_ARCH:-$(uname -m)}"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
ICON_SRC="$ROOT_DIR/Resources/AppIcon.icns"

cd "$ROOT_DIR"

if [[ ! -f "$ICON_SRC" ]]; then
    echo "Error: Icon file not found at $ICON_SRC"
    exit 1
fi

echo "==> Building $APP_NAME v$APP_VERSION (release, arch=$TARGET_ARCH)..."
swift build --disable-sandbox -c release --arch "$TARGET_ARCH"

BIN_PATH="$ROOT_DIR/.build/${TARGET_ARCH}-apple-macosx/release/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Binary not found at $BIN_PATH"
    exit 1
fi

echo "==> Assembling $APP_NAME.app..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/$APP_NAME"
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$ICON_SRC" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

SIGN_IDENTITY="${CLIPLITE_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ClipLite Dev"'; then
        SIGN_IDENTITY="ClipLite Dev"
    else
        SIGN_IDENTITY="-"
    fi
fi

echo "==> Code signing $APP_NAME.app with identity: $SIGN_IDENTITY ..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"

echo "==> Done! App bundle created at: $APP_DIR ($TARGET_ARCH)"
