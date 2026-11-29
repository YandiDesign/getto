#!/bin/bash
# Verifikasi SEMUA helper binary di Getto/Resources/bin/{x86_64,arm64}/:
#   1. SHA-256 sesuai pin `final/...` di scripts/helper-checksums.sha256
#   2. codesign --verify --strict --deep lolos untuk setiap executable/dylib
#   3. tidak ada file tanpa pin, tidak ada pin tanpa file
#   4. yt-dlp benar-benar universal (x86_64 + arm64)
# Dipakai oleh CI dan scripts/build.sh; tidak mengunduh/mengubah apa pun.
#
# Pemakaian: bash scripts/verify-helpers.sh [path/alternatif/ke/bin]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="${1:-$SCRIPT_DIR/../Getto/Resources/bin}"
MANIFEST="$SCRIPT_DIR/helper-checksums.sha256"
ARCHS=(x86_64 arm64)

log() { echo "$@"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "verify-helpers.sh hanya untuk macOS (terdeteksi: $(uname -s))."
for tool in shasum awk grep find file lipo codesign; do
  command -v "$tool" >/dev/null 2>&1 || die "tool macOS tidak ditemukan: $tool"
done
[ -f "$MANIFEST" ] || die "manifest checksum tidak ditemukan: $MANIFEST"
[ -d "$BIN_DIR" ] || die "direktori helper tidak ditemukan: $BIN_DIR"

hash_of() { shasum -a 256 "$1" | awk '{print $1}'; }
has_pin() { awk -v k="$1" '$2==k {found=1} END {exit !found}' "$MANIFEST"; }

count=0
while read -r hash key; do
  case "$hash" in ''|\#*) continue ;; esac
  case "$key" in final/*/*) ;; *) continue ;; esac
  rest="${key#final/}"
  arch="${rest%%/*}"
  name="${rest#*/}"
  case " ${ARCHS[*]} " in *" $arch "*) ;; *) die "arsitektur tidak dikenal di pin: $key" ;; esac
  [ -n "$name" ] && [ "$name" != "$key" ] || die "pin final tidak valid: $key"
  file="$BIN_DIR/$arch/$name"

  [ -f "$file" ] || die "pin tanpa file: $key -> $file"
  got="$(hash_of "$file")"
  [ "$got" = "$hash" ] || die "SHA-256 mismatch: $key
  expected: $hash
  actual:   $got  ($file)"

  codesign --verify --strict --deep "$file" >/dev/null 2>&1 \
    || die "codesign --verify --strict --deep gagal: $file"
  printf '  OK %-38s %s\n' "$key" "$got"
  count=$((count + 1))
done < "$MANIFEST"

[ "$count" -gt 0 ] || die "tidak ada pin final di $MANIFEST"

# Pastikan tidak ada executable/dylib yang tidak tercatat (helper liar).
while IFS= read -r -d '' file; do
  rel="${file#$BIN_DIR/}"
  arch="${rel%%/*}"
  name="${rel#*/}"
  has_pin "final/$arch/$name" || die "file tanpa pin: $rel"
done < <(find "$BIN_DIR" -type f \( -perm -111 -o -name '*.dylib' \) -print0)

# yt-dlp harus universal di kedua direktori arsitektur (klaim README: tanpa Rosetta).
log "== Verifikasi universal yt-dlp =="
for arch in "${ARCHS[@]}"; do
  file="$BIN_DIR/$arch/yt-dlp"
  [ -f "$file" ] || die "yt-dlp tidak ada: $file"
  arches="$(lipo -archs "$file")"
  for want in x86_64 arm64; do
    printf '%s\n' "$arches" | grep -qw "$want" \
      || die "$file tidak punya slice $want (lipo -archs: $arches)"
  done
  log "  OK universal: $file ($arches)"
done

log "OK: $count helper terverifikasi (hash + codesign), yt-dlp universal."
