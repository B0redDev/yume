#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="release"
if [[ "${1:-}" == "--debug" ]]; then
  CONFIG="debug"
fi

echo "==> Building Yume ($CONFIG)..."
cd "$ROOT_DIR"
VERSION="${YUME_VERSION:-}"
if [[ -z "$VERSION" ]]; then
  VERSION="$(git describe --tags --match 'v*' --abbrev=0 2>/dev/null || true)"
  VERSION="${VERSION#v}"
fi
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${YUME_BUILD_NUMBER:-$(git rev-list --count HEAD)}"

swift build -c "$CONFIG" --product Yume

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP_DIR="${YUME_BUILD_DIR:-$ROOT_DIR/build}/Yume.app"
CONTENTS_DIR="$APP_DIR/Contents"

rm -rf "$APP_DIR"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"

cp "$BIN_DIR/Yume" "$CONTENTS_DIR/MacOS/Yume"
chmod +x "$CONTENTS_DIR/MacOS/Yume"
ditto "$BIN_DIR/Yume_YumeCore.bundle" "$CONTENTS_DIR/Resources/Yume_YumeCore.bundle"
ditto "$BIN_DIR/Yume_YumeApp.bundle" "$CONTENTS_DIR/Resources/Yume_YumeApp.bundle"

mkdir -p "$CONTENTS_DIR/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$CONTENTS_DIR/Frameworks/Sparkle.framework"

if [[ -f "$ROOT_DIR/Resources/Assets.car" ]]; then
  cp "$ROOT_DIR/Resources/Assets.car" "$CONTENTS_DIR/Resources/Assets.car"
fi

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$CONTENTS_DIR/Resources/AppIcon.icns"
fi

if [[ -d "$ROOT_DIR/Resources/AppIcon.icon" ]] && xcrun --find actool >/dev/null 2>&1; then
  TMP_ICON_PLIST="$(mktemp /tmp/yume-icon-info.XXXXXX.plist)"
  xcrun actool "$ROOT_DIR/Resources/AppIcon.icon" \
    --compile "$CONTENTS_DIR/Resources" \
    --app-icon AppIcon \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target 14.0 \
    --standalone-icon-behavior all \
    --output-partial-info-plist "$TMP_ICON_PLIST" >/dev/null
  rm -f "$TMP_ICON_PLIST"
fi

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>it</string>
  </array>
  <key>CFBundleExecutable</key>
  <string>Yume</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIconName</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>dev.yume.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Yume</string>
  <key>CFBundleDisplayName</key>
  <string>Yume</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
  <key>SUFeedURL</key>
  <string>https://github.com/B0redDev/yume/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key>
  <string>n36yPOYGs2xVG7fDx2fotLFsOX1UzD7/AmAifL0/bmA=</string>
  <key>SUEnableAutomaticChecks</key>
  <true/>
</dict>
</plist>
EOF

xattr -cr "$APP_DIR" 2>/dev/null || true
if command -v codesign >/dev/null 2>&1; then
  SPARKLE_DIR="$CONTENTS_DIR/Frameworks/Sparkle.framework/Versions/B"
  # Ad-hoc, inside-out: --deep would not sign Sparkle's nested helpers correctly.
  codesign --force --sign - "$SPARKLE_DIR/XPCServices/Installer.xpc"
  codesign --force --sign - --preserve-metadata=entitlements "$SPARKLE_DIR/XPCServices/Downloader.xpc"
  codesign --force --sign - "$SPARKLE_DIR/Autoupdate"
  codesign --force --sign - "$SPARKLE_DIR/Updater.app"
  codesign --force --sign - "$CONTENTS_DIR/Frameworks/Sparkle.framework"
  codesign --force --sign - "$APP_DIR"
fi

touch "$APP_DIR"
echo "==> Bundle ready: $APP_DIR ($VERSION, build $BUILD_NUMBER)"
