#!/usr/bin/env bash
# Repairs and ad hoc signs the PayNym macOS test app, then packs it in a dmg.
# Usage: sign_and_package.sh <path to .app> <output .dmg>
set -euo pipefail

APP="$1"
DMG="$2"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

# pub.dev packages cannot hold symlinks, so frameworks from them arrive with
# full copies instead of links, and codesign rejects that layout.
for fw in "$APP"/Contents/Frameworks/*.framework; do
  [ -d "$fw/Versions/A" ] || continue
  if [ -L "$fw/Versions/Current" ]; then continue; fi
  echo "Restoring links in $(basename "$fw")"
  rm -rf "$fw/Versions/Current"
  ln -s A "$fw/Versions/Current"
  for item in "$fw/Versions/A"/*; do
    name="$(basename "$item")"
    [ "$name" = _CodeSignature ] && continue
    rm -rf "${fw:?}/$name"
    ln -s "Versions/Current/$name" "$fw/$name"
  done
done

# Inside out: libraries first, the app last with its sandbox entitlements.
find "$APP/Contents/Frameworks" -name '*.dylib' -type f -print0 |
  while IFS= read -r -d '' lib; do codesign --force --sign - "$lib"; done
for fw in "$APP"/Contents/Frameworks/*.framework; do
  codesign --force --sign - "$fw"
done
codesign --force --sign - \
  --entitlements "$ROOT/macos/Runner/Release.entitlements" "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q app-sandbox ||
  { echo "::error::sandbox entitlement missing"; exit 1; }

EXE="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Contents/Info.plist")"
/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist"
for bin in "$EXE" "$APP"/Contents/Frameworks/*.framework/Versions/Current/*; do
  file -b "$bin" | grep -q Mach-O || continue
  archs="$(lipo -archs "$bin")"
  [[ "$archs" == *arm64* ]] || { echo "::error::$bin has no arm64: $archs"; exit 1; }
done

STAGE="$(mktemp -d)"
ditto "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Stack PayNym Test" -srcfolder "$STAGE" -format UDZO "$DMG"
