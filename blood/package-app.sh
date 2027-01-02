#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD_DIR="$ROOT/blood"
APP_DIR="$ROOT/build/BigMacBlood.app"
ASSETS_OUT="$APP_DIR/Contents/Resources/assets"

cd "$BLOOD_DIR"
blood check
blood build app.main -o ./bigmac-blood

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$ASSETS_OUT" "$BLOOD_DIR/assets"

cp "$BLOOD_DIR/bigmac-blood" "$APP_DIR/Contents/MacOS/BigMac"
chmod +x "$APP_DIR/Contents/MacOS/BigMac"

# Use the exact original BigMac app icon (.icns)
cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

# Bake original BigMac logo, 24-frame ceramic burger relief, 24-frame Bloodshot purge sweep, and empty-state artwork
ffmpeg -y -i "$ROOT/Resources/AppIcon.png" -vf "scale=128:128" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/app_icon.rgba" -loglevel error

# 24-frame CeramicBurgerRelief (128x128 RGBA pack)
ffmpeg -y -framerate 24 -i "$ROOT/Resources/Assets/burger_relief/frame_%02d.png" -vf "scale=128:128" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/burger_relief_24.rgba" -loglevel error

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
cp "$BLOOD_DIR/assets/burger_relief_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/purge_sweep_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/purge_airlock_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/purge_shred_24.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_clean.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_duplicates.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_network.rgba" "$ASSETS_OUT/"
cp "$BLOOD_DIR/assets/empty_security.rgba" "$ASSETS_OUT/"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>BigMac</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.bigmac.blood</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>BigMac</string>
  <key>CFBundleDisplayName</key>
  <string>BigMac</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.4.0</string>
  <key>CFBundleVersion</key>
  <string>40</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
echo "Packaged and signed with original icon + animations: $APP_DIR"
