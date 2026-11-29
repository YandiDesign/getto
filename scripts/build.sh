#!/bin/bash
# Build Getto.app UNIVERSAL (x86_64 + arm64) Release + codesign ad-hoc
# (termasuk binary pendukung per-arch di Resources/bin/)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$SCRIPT_DIR/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

cd "$ROOT"
# Gambar gagal → build gagal. Jangan pernah diamkan error unduhan/checksum.
bash scripts/fetch-binaries.sh

# Tanpa -arch: pakai ARCHS proyek (universal). Debug build lokal otomatis
# hanya arch aktif (ONLY_ACTIVE_ARCH=YES), Release membangun keduanya.
xcodebuild -project Getto.xcodeproj \
  -scheme Getto \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  CONFIGURATION_BUILD_DIR="$ROOT/build/Getto.app/.." \
  build

APP="$ROOT/build/Getto.app"
echo "Codesign binary pendukung..."
find "$APP/Contents/MacOS" -type f -perm -111 -exec codesign --force -s - --options runtime {} \;
codesign --force --deep -s - --options runtime "$APP"
echo "Verifikasi tanda tangan..."
find "$APP/Contents/MacOS" -type f -perm -111 -exec codesign --verify --strict {} \;
codesign --verify --strict --deep "$APP"
echo "OK: $APP"
codesign -dv "$APP" 2>&1 | sed -n '1,5p'
