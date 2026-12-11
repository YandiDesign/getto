#!/bin/bash
# Build Getto.app UNIVERSAL (x86_64 + arm64) Release + codesign.
# Identitas tanda tangan:
#   - default: ad-hoc (-s -) untuk build lokal
#   - DEVELOPER_IDENTITY="Developer ID Application: Nama (TEAMID)": dipakai
#     untuk helper DAN .app bila diinginkan build yang bisa dinotarisasi.
#     Jangan mengandalkan `-s -` untuk distribusi/Notarytool.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$SCRIPT_DIR/.."

log() { echo "$@"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# Jangan pernah menimpa DEVELOPER_DIR yang sudah diset (CI/xcode-select).
# Kalau kosong: pakai xcode-select -p lebih dulu; baru jatuh ke
# /Applications/Xcode.app BILA memang ada.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  selected="$(xcode-select -p 2>/dev/null || true)"
  if [ -n "$selected" ] && [ -x "$selected/usr/bin/xcodebuild" ]; then
    export DEVELOPER_DIR="$selected"
  elif [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
fi
log "DEVELOPER_DIR=${DEVELOPER_DIR:-<default xcode-select>}"

cd "$ROOT"
# Gambar gagal → build gagal. Jangan pernah diamkan error unduhan/checksum.
bash scripts/fetch-binaries.sh
bash scripts/verify-helpers.sh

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
  [ -d "$d" ] || die "direktori helper tidak ditemukan: $d"
done

# README: "Getto dan GettoNativeHost dibangun universal (ARCHS = arm64 x86_64,
# lipo-verified). Tanpa Rosetta." — gagal build bila klaim ini tidak benar.
log "== Verifikasi arsitektur binary aplikasi (lipo) =="
for bin in "$APP/Contents/MacOS/Getto" "$APP/Contents/MacOS/GettoNativeHost"; do
  [ -f "$bin" ] || continue
  arches="$(lipo -archs "$bin")"
  log "  $bin: $arches"
  for want in x86_64 arm64; do
    printf '%s\n' "$arches" | grep -qw "$want" \
      || die "$bin tidak punya slice $want (README menjanjikan universal)"
  done
done

# ----- Tanda tangan -----
SIGN_IDENTITY="${DEVELOPER_IDENTITY:-}"
TIMESTAMP_ARG=(--timestamp=none)
if [ -n "$SIGN_IDENTITY" ] && [ "${CODESIGN_TIMESTAMP:-auto}" != "none" ]; then
  TIMESTAMP_ARG=(--timestamp)
fi

sign_code() { # $1 = file atau bundle
  local f="$1"
  if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --options runtime "${TIMESTAMP_ARG[@]}" "$f" \
      || die "codesign (Developer ID) gagal: $f"
  else
    codesign --force -s - --options runtime "$f" || die "codesign ad-hoc gagal: $f"
  fi
}

sign_with_entitlements() { # $1 = bundle, $2 = entitlements
  local f="$1" ent="$2"
  if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --options runtime "${TIMESTAMP_ARG[@]}" \
      --entitlements "$ent" "$f" || die "codesign (Developer ID) gagal: $f"
  else
    codesign --force -s - --options runtime --entitlements "$ent" "$f" \
      || die "codesign ad-hoc gagal: $f"
  fi
}

log "Codesign executable/dylib di Contents/MacOS dan Contents/Resources/bin..."
# -perm -111 juga mencakup .dylib conda (mode 755): semuanya harus bertanda
# tangan supaya Gatekeeper/notarisasi tidak menemukan nested code tanpa tanda.
while IFS= read -r -d '' f; do
  sign_code "$f"
done < <(find "${HELPER_DIRS[@]}" -type f \( -perm -111 -o -name '*.dylib' \) -print0)

# App Extension (Widget/Share) harus ditandatangani SEBELUM app induk, dengan
# entitlements App Group masing-masing. Tanpa ini containerURL App Group = nil
# dan widget/share tidak bisa bertukar data.
if [ -d "$APP/Contents/PlugIns" ]; then
  while IFS= read -r -d '' appex; do
    case "$(basename "$appex")" in
      GettoWidgets.appex) ent="$ROOT/Getto/Widget/GettoWidgets.entitlements" ;;
      GettoShare.appex) ent="$ROOT/Getto/ShareExtension/GettoShare.entitlements" ;;
      *) ent="" ;;
    esac
    if [ -n "$ent" ]; then
      log "Codesign extension: $(basename "$appex")"
      sign_with_entitlements "$appex" "$ent"
    else
      sign_code "$appex"
    fi
  done < <(find "$APP/Contents/PlugIns" -type d -name '*.appex' -print0)
fi

sign_with_entitlements "$APP" "$ROOT/Getto/Getto.entitlements"

log "Verifikasi tanda tangan..."
while IFS= read -r -d '' f; do
  codesign --verify --strict --deep "$f" || die "verifikasi gagal: $f"
done < <(find "${HELPER_DIRS[@]}" -type f \( -perm -111 -o -name '*.dylib' \) -print0)
codesign --verify --strict --deep "$APP"

log "OK: $APP"
codesign -dv "$APP" 2>&1 | sed -n '1,8p'
