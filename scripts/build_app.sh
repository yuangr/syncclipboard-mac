#!/usr/bin/env bash
set -e

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$DIR/build"
APP_DIR="$BUILD_DIR/SyncClipboardMac.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "=== Building SyncClipboard macOS Native Client ==="
rm -rf "$BUILD_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

ARCH="$(uname -m)"
echo "[1/4] Compiling Swift source files for $ARCH-apple-macos13.0..."

swiftc -O \
  -target "${ARCH}-apple-macos13.0" \
  "$DIR/Sources/Core/Models.swift" \
  "$DIR/Sources/Core/PasteboardFilter.swift" \
  "$DIR/Sources/Core/RimeSyncHelpers.swift" \
  "$DIR/Sources/Media/HashHelper.swift" \
  "$DIR/Sources/Media/ImageProcessor.swift" \
  "$DIR/Sources/Storage/AppLogger.swift" \
  "$DIR/Sources/Storage/KeychainHelper.swift" \
  "$DIR/Sources/Storage/Preferences.swift" \
  "$DIR/Sources/Network/SyncHTTPClient.swift" \
  "$DIR/Sources/Network/WebDAVClient.swift" \
  "$DIR/Sources/Network/SignalRService.swift" \
  "$DIR/Sources/Network/FallbackPoller.swift" \
  "$DIR/Sources/Core/SyncCoordinator.swift" \
  "$DIR/Sources/Core/RimeSyncManager.swift" \
  "$DIR/Sources/Core/ClipboardMonitor.swift" \
  "$DIR/Sources/App/MenuBarController.swift" \
  "$DIR/Sources/App/AppDelegate.swift" \
  "$DIR/Sources/App/main.swift" \
  -o "$MACOS_DIR/SyncClipboardMac"

echo "[2/4] Generating Info.plist..."
cat << 'EOF' > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>SyncClipboardMac</string>
    <key>CFBundleIdentifier</key>
    <string>xyz.jericx.syncclipboard.mac</string>
    <key>CFBundleName</key>
    <string>SyncClipboard</string>
    <key>CFBundleDisplayName</key>
    <string>SyncClipboard</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>icon.icns</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
</dict>
</plist>
EOF

echo "[3/4] Creating PkgInfo and copying icon..."
echo -n "APPL????" > "$CONTENTS_DIR/PkgInfo"
if [ -f "$DIR/Resources/icon.icns" ]; then
    cp "$DIR/Resources/icon.icns" "$RESOURCES_DIR/icon.icns"
fi

echo "[4/4] Signing app bundle..."
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --deep --sign - "$APP_DIR"
else
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_DIR"
fi
codesign --verify --deep --strict "$APP_DIR"

echo "=== Build Complete! App bundle created at: $APP_DIR ==="
ls -lh "$MACOS_DIR/SyncClipboardMac"
