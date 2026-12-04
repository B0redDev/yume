#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/build/Yume.app"
DMG_PATH="${YUME_DMG_PATH:-$ROOT_DIR/build/Yume.dmg}"

if [[ "${1:-}" != "--skip-build" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

if [[ ! -d "$APP_DIR" ]]; then
  echo "Errore: bundle non trovato in $APP_DIR" >&2
  exit 1
fi

codesign --verify --deep --strict "$APP_DIR"

# Ensure no stale Yume volume is mounted so Finder unambiguously targets our RW image
hdiutil detach /Volumes/Yume -quiet 2>/dev/null || true

STAGE_DIR="$(mktemp -d /tmp/yume-dmg-stage.XXXXXX)"
chmod 755 "$STAGE_DIR"
RW_DMG="$(mktemp -u /tmp/yume-rw.XXXXXX).dmg"
MOUNT_DEVICE=""

cleanup() {
  if [[ -n "$MOUNT_DEVICE" ]]; then
    hdiutil detach "$MOUNT_DEVICE" -quiet 2>/dev/null || hdiutil detach "$MOUNT_DEVICE" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$STAGE_DIR" "$RW_DMG"
}
trap cleanup EXIT

ditto "$APP_DIR" "$STAGE_DIR/Yume.app"
xattr -cr "$STAGE_DIR/Yume.app" 2>/dev/null || true
ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$STAGE_DIR/.background"
echo "==> Generating Retina DMG background..."
swift "$ROOT_DIR/scripts/generate-dmg-background.swift" "$STAGE_DIR/.background"
tiffutil -cathidpicheck \
  "$STAGE_DIR/.background/background.png" \
  "$STAGE_DIR/.background/background@2x.png" \
  -out "$STAGE_DIR/.background/background.tiff"
rm -f "$STAGE_DIR/.background/background.png" "$STAGE_DIR/.background/background@2x.png"

STAGE_MB="$(du -sm "$STAGE_DIR" | awk '{print $1}')"
RW_MB=$((STAGE_MB + 32))

echo "==> Creating temporary read-write HFS+ DMG (${RW_MB}M)..."
hdiutil create \
  -volname "Yume" \
  -srcfolder "$STAGE_DIR" \
  -fs HFS+ \
  -size "${RW_MB}m" \
  -ov \
  -format UDRW \
  "$RW_DMG" >/dev/null

ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_DEVICE="$(echo "$ATTACH_OUTPUT" | awk '/\/Volumes\// {print $1; exit}')"
MOUNT_POINT="$(echo "$ATTACH_OUTPUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"

if [[ -z "$MOUNT_DEVICE" || -z "$MOUNT_POINT" || ! -d "$MOUNT_POINT" ]]; then
  echo "Errore: impossibile montare l'immagine temporanea UDRW" >&2
  exit 1
fi

SetFile -a V "$MOUNT_POINT/.background"

echo "==> Styling Finder DMG window..."
VOL_NAME="$(basename "$MOUNT_POINT")"
osascript - "$VOL_NAME" "$MOUNT_POINT/.background/background.tiff" << 'APPLESCRIPT'
on run argv
  set volName to item 1 of argv
  set bgPath to item 2 of argv
  set bgAlias to POSIX file bgPath as alias

  tell application "Finder"
    tell disk volName
      open
      delay 1
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {200, 140, 860, 568}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 128
      set text size of viewOptions to 13
      set shows item info of viewOptions to false
      set shows icon preview of viewOptions to true
      set background picture of viewOptions to bgAlias
      set position of item "Yume.app" of container window to {154, 250}
      set position of item "Applications" of container window to {501, 250}
      close
      open
      update without registering applications
      delay 2
      close
    end tell
  end tell
end run
APPLESCRIPT

sync
for _ in 1 2 3 4 5; do
  if [[ -s "$MOUNT_POINT/.DS_Store" ]]; then
    break
  fi
  sleep 1
  sync
done

if [[ ! -s "$MOUNT_POINT/.DS_Store" ]]; then
  echo "Errore: Finder non ha generato .DS_Store in $MOUNT_POINT" >&2
  exit 1
fi

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$MOUNT_POINT/.VolumeIcon.icns"
  SetFile -a C "$MOUNT_POINT"
  SetFile -a V "$MOUNT_POINT/.VolumeIcon.icns"
  sync
  if [[ ! -f "$MOUNT_POINT/.VolumeIcon.icns" || "$(GetFileInfo -aC "$MOUNT_POINT")" != "1" ]]; then
    echo "Errore: impossibile applicare l'icona personalizzata del volume" >&2
    exit 1
  fi
fi

hdiutil detach "$MOUNT_DEVICE" -quiet || (sleep 2 && hdiutil detach "$MOUNT_DEVICE" -quiet) || hdiutil detach "$MOUNT_DEVICE" -force -quiet
MOUNT_DEVICE=""

mkdir -p "$(dirname "$DMG_PATH")"
rm -f "$DMG_PATH"
echo "==> Converting to compressed read-only DMG at $DMG_PATH..."
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null

echo "==> DMG ready: $DMG_PATH ($(du -sh "$DMG_PATH" | cut -f1))"
