#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(awk -F= '/^VERSION=/{print $2; exit}' make-app.sh)
: "${VERSION:=0.3.3}"

echo "==> Running BigMac.Tests..."
dotnet test windows/BigMac.Tests/BigMac.Tests.csproj --verbosity minimal

mkdir -p dist

publish_rid() {
  local rid="$1"
  local out_dir="build/windows/${rid}"
  local zip_path="dist/BigMac-${VERSION}-${rid}.zip"

  echo "==> Publishing self-contained single-file BigMac.exe for ${rid}..."
  rm -rf "$out_dir" "$zip_path"
  dotnet publish windows/BigMac.App/BigMac.App.csproj \
    -c Release \
    -r "$rid" \
    --self-contained true \
    -p:PublishSingleFile=true \
    -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=true \
    -p:DebugType=None \
    -p:DebugSymbols=false \
    -p:Version="$VERSION" \
    -o "$out_dir"

  # If the local blocking-engine browser extension was staged into build/BrowserExtension, include it
  if [ -f "build/BrowserExtension/manifest.json" ]; then
    echo "==> Bundling BrowserExtension into ${out_dir}/BrowserExtension..."
    rm -rf "${out_dir}/BrowserExtension"
    cp -R build/BrowserExtension "${out_dir}/BrowserExtension"
  fi

  echo "==> Packaging ${zip_path}..."
  (cd "$out_dir" && zip -rq "../../../${zip_path}" .)
  shasum -a 256 "$zip_path"
}

publish_rid "win-x64"
publish_rid "win-arm64"

echo "==> Done."
ls -lh "dist/BigMac-${VERSION}-win-"*.zip
