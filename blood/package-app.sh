#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD_DIR="$ROOT/blood"
APP_DIR="$ROOT/build/BigMacBlood.app"

cd "$BLOOD_DIR"
blood check
blood build app.main -o ./bigmac-blood

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources/assets" "$BLOOD_DIR/assets"

cp "$BLOOD_DIR/bigmac-blood" "$APP_DIR/Contents/MacOS/BigMac"
chmod +x "$APP_DIR/Contents/MacOS/BigMac"

# Use the exact original BigMac app icon (.icns) and original relief/logo assets
cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

ffmpeg -y -i "$ROOT/Resources/AppIcon.png" -vf "scale=256:256" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/app_icon.rgba" -loglevel error
ffmpeg -y -i "$ROOT/Resources/Assets/burger_relief/frame_00.png" -vf "scale=256:256" -f rawvideo -pix_fmt rgba "$BLOOD_DIR/assets/burger_relief.rgba" -loglevel error
cp "$BLOOD_DIR/assets/app_icon.rgba" "$APP_DIR/Contents/Resources/assets/"
cp "$BLOOD_DIR/assets/burger_relief.rgba" "$APP_DIR/Contents/Resources/assets/"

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
echo "Packaged and signed with original BigMac icon: $APP_DIR"
