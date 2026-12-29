#!/bin/zsh
# Packages the Chrome Web Store (.zip) and Firefox Add-on (.xpi) archives from the
# bundled browser extension (build/BrowserExtension, produced by scripts/bundle-browser-extension.sh).
#
# Usage:
#   scripts/package-browser-extensions.sh
#
# Optional Firefox AMO signing (unlisted self-distribution for permanent 1-click install):
#   AMO_JWT_ISSUER=... AMO_JWT_SECRET=... scripts/package-browser-extensions.sh
#   (writes the signed XPI to build/BrowserExtension.xpi so make-app.sh embeds it in BigMac.app)
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/bundle-browser-extension.sh --require build/BrowserExtension
SRC="build/BrowserExtension"
VER=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version","1.0"))' "$SRC/manifest.json")

mkdir -p dist build
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# --- 1. Chrome / Brave / Edge / Arc Web Store package ---
CHROME_DIR="$TMP/chrome"
ditto --norsrc --noextattr "$SRC" "$CHROME_DIR"
python3 - "$CHROME_DIR/manifest.json" <<'PY'
import json, sys
p = sys.argv[1]
m = json.load(open(p, "r", encoding="utf-8"))
# Strip Firefox-specific keys so Chrome Web Store MV3 validation has zero warnings.
m.pop("browser_specific_settings", None)
bg = m.get("background")
if isinstance(bg, dict) and "service_worker" in bg:
    bg.pop("scripts", None)
with open(p, "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2)
    f.write("\n")
PY

CHROME_ZIP="dist/BigMac-chrome-extension-$VER.zip"
rm -f "$CHROME_ZIP"
(cd "$CHROME_DIR" && zip -q -r -X "$OLDPWD/$CHROME_ZIP" .)
CHROME_SHA=$(shasum -a 256 "$CHROME_ZIP" | awk '{print $1}')
echo "Chrome Web Store package: $CHROME_ZIP (sha256: $CHROME_SHA)"

# --- 2. Firefox Add-on (.xpi) package ---
FF_DIR="$TMP/firefox"
ditto --norsrc --noextattr "$SRC" "$FF_DIR"
python3 - "$FF_DIR/manifest.json" <<'PY'
import json, sys
p = sys.argv[1]
m = json.load(open(p, "r", encoding="utf-8"))
# Firefox MV3 uses background.scripts (removing service_worker avoids AMO schema warnings).
bg = m.get("background")
if isinstance(bg, dict) and "scripts" in bg:
    bg.pop("service_worker", None)
with open(p, "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2)
    f.write("\n")
PY

FF_XPI="dist/BigMac-firefox-extension-$VER.xpi"
rm -f "$FF_XPI"
(cd "$FF_DIR" && zip -q -r -X "$OLDPWD/$FF_XPI" .)
FF_SHA=$(shasum -a 256 "$FF_XPI" | awk '{print $1}')
echo "Firefox XPI package (unsigned): $FF_XPI (sha256: $FF_SHA)"

# Optional: sign via Mozilla AMO for permanent 1-click install when credentials are present.
if [[ -n "${AMO_JWT_ISSUER:-}" && -n "${AMO_JWT_SECRET:-}" ]]; then
  SIGN_OUT="$TMP/signed"
  mkdir -p "$SIGN_OUT"
  if command -v web-ext >/dev/null 2>&1; then
    WEB_EXT=(web-ext)
  else
    WEB_EXT=(npx --yes web-ext)
  fi
  echo "==> Signing Firefox extension via Mozilla AMO (channel: unlisted)..."
  "${WEB_EXT[@]}" sign \
    --source-dir="$FF_DIR" \
    --artifacts-dir="$SIGN_OUT" \
    --channel=unlisted \
    --api-key="$AMO_JWT_ISSUER" \
    --api-secret="$AMO_JWT_SECRET"
  SIGNED=$(find "$SIGN_OUT" -name '*.xpi' | head -n 1)
  if [[ -n "$SIGNED" && -f "$SIGNED" ]]; then
    cp "$SIGNED" build/BrowserExtension.xpi
    shasum -a 256 build/BrowserExtension.xpi | awk '{print $1 "  BrowserExtension.xpi"}' > build/BrowserExtension.xpi.sha256
    cp "$SIGNED" "dist/BigMac-firefox-extension-$VER-signed.xpi"
    echo "Signed Firefox XPI ready for bundling: build/BrowserExtension.xpi"
  else
    echo "warning: web-ext sign finished without producing an .xpi" >&2
  fi
else
  echo "Note: set AMO_JWT_ISSUER and AMO_JWT_SECRET to sign the Firefox .xpi via Mozilla AMO for permanent 1-click install."
fi
