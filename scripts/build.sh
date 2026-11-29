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
HELPER_DIRS=("$APP/Contents/MacOS" "$APP/Contents/Resources/bin")
for d in "${HELPER_DIRS[@]}"; do
  [ -d "$d" ] || { echo "ERROR: direktori helper tidak ditemukan: $d"; exit 1; }
done

echo "Codesign semua executable di Contents/MacOS dan Contents/Resources/bin..."
# -perm -111 juga mencakup .dylib conda (mode 755): semuanya harus bertanda
# tangan supaya Gatekeeper/notarisasi tidak menemukan nested code tanpa tanda.
while IFS= read -r -d '' f; do
  codesign --force -s - --options runtime "$f"
done < <(find "${HELPER_DIRS[@]}" -type f -perm -111 -print0)
codesign --force --deep -s - --options runtime "$APP"

echo "Verifikasi tanda tangan..."
while IFS= read -r -d '' f; do
  codesign --verify --strict "$f" || { echo "ERROR: verifikasi gagal: $f"; exit 1; }
done < <(find "${HELPER_DIRS[@]}" -type f -perm -111 -print0)
codesign --verify --strict --deep "$APP"
echo "OK: $APP"
codesign -dv "$APP" 2>&1 | sed -n '1,5p'
