#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD_DIR="$ROOT/blood"
VERSION="${VERSION:-0.4.0}"
BUILD="${BUILD:-9}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP_DIR="${APP_DIR:-$ROOT/build/Lockbay.app}"
ASSETS_OUT="$APP_DIR/Contents/Resources/assets"

cd "$BLOOD_DIR"
blood check
blood build --release app.main -o ./bigmac-blood

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$ASSETS_OUT" "$BLOOD_DIR/assets"

cp "$BLOOD_DIR/bigmac-blood" "$APP_DIR/Contents/MacOS/Lockbay"
chmod +x "$APP_DIR/Contents/MacOS/Lockbay"

# Use the new Lockbay industrial airlock app icon (.icns)
cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

# Bake Lockbay icon, 24-frame airlock relief, 3x 24-frame halftone CRT removal overlays, and empty-state artwork
ffmpeg -y -i "$ROOT/Resources/AppIcon.png" -vf "scale=128:128" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/app_icon.rgba" -loglevel error

# 24-frame Lockbay Airlock Relief (128x128 RGBA pack)
ffmpeg -y -framerate 24 -i "$ROOT/Resources/Assets/lockbay_relief/frame_%02d.png" -vf "scale=128:128" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/lockbay_relief_24.rgba" -loglevel error

# 3 distinct 24-frame halftone CRT removal overlays (480x222 exact aspect ratio, zero cropping)
ffmpeg -y -framerate 24 -i "$ROOT/Resources/Assets/purge_sweep/frame_%02d.png" -vf "scale=480:222" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/purge_sweep_24.rgba" -loglevel error
ffmpeg -y -framerate 24 -i "$ROOT/Resources/Assets/purge_airlock/frame_%02d.png" -vf "scale=480:222" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/purge_airlock_24.rgba" -loglevel error
ffmpeg -y -framerate 24 -i "$ROOT/Resources/Assets/purge_shred/frame_%02d.png" -vf "scale=480:222" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/purge_shred_24.rgba" -loglevel error

# Original empty-state editorial artwork
ffmpeg -y -i "$ROOT/Resources/Assets/empty_clean_dark.jpg" -vf "scale=220:124:force_original_aspect_ratio=increase,crop=220:124" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/empty_clean.rgba" -loglevel error
ffmpeg -y -i "$ROOT/Resources/Assets/empty_duplicates.png" -vf "scale=220:124:force_original_aspect_ratio=decrease,pad=220:124:(ow-iw)/2:(oh-ih)/2:color=0x00000000" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/empty_duplicates.rgba" -loglevel error
ffmpeg -y -i "$ROOT/Resources/Assets/empty_network_dark.jpg" -vf "scale=240:124:force_original_aspect_ratio=increase,crop=240:124" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/empty_network.rgba" -loglevel error
ffmpeg -y -i "$ROOT/Resources/Assets/empty_security.png" -vf "scale=220:124:force_original_aspect_ratio=decrease,pad=220:124:(ow-iw)/2:(oh-ih)/2:color=0x00000000" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/empty_security.rgba" -loglevel error

cp "$BLOOD_DIR/assets/app_icon.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/lockbay_relief_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/purge_sweep_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/purge_airlock_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/purge_shred_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_clean.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_duplicates.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_network.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_security.rgba" "$ASSETS_OUT/"

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>Lockbay</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.lockbay.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Lockbay</string>
  <key>CFBundleDisplayName</key>
  <string>Lockbay</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.utilities</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

# Strip extended attributes / provenance before Developer ID signing
xattr -cr "$APP_DIR"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP_DIR"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_DIR"
fi
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

# Optional notarization + stapling when Developer ID signed and credentials are present
NOTARY_AUTH=()
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
  NOTARY_AUTH=(--apple-id "$APPLE_ID" --password "$APPLE_APP_PASSWORD" --team-id "$APPLE_TEAM_ID")
fi

if [[ ${#NOTARY_AUTH[@]} -gt 0 && "$SIGN_IDENTITY" != "-" ]]; then
  NOTARY_ZIP="$ROOT/build/Lockbay-notarize.zip"
  rm -f "$NOTARY_ZIP"
  ditto -c -k --norsrc --keepParent "$APP_DIR" "$NOTARY_ZIP"
  echo "==> Submitting $APP_DIR for Apple notarization..."
  xcrun notarytool submit "$NOTARY_ZIP" "${NOTARY_AUTH[@]}" --wait
  xcrun stapler staple "$APP_DIR"
  xcrun stapler validate "$APP_DIR"
  rm -f "$NOTARY_ZIP"
fi

echo "Packaged and signed ($VERSION / build $BUILD): $APP_DIR"
