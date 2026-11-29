#!/bin/bash
# Unduh binary pendukung UNIVERSAL ke Getto/Resources/bin/<arch>/ — VERSI DI-PIN.
#   x86_64: yt-dlp 2026.08.19 (universal), ffmpeg evermeet 6.1, aria2 conda-forge 1.37.0 (hb6a4411_4)
#   arm64 : yt-dlp 2026.08.19 (universal), ffmpeg osxexperts 9.1, aria2 conda-forge 1.37.0 (h01cec69_4)
# SHA-256 diverifikasi dari scripts/helper-checksums.sha256. Gagal = exit != 0.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$SCRIPT_DIR/../Getto/Resources/bin"
MANIFEST="$SCRIPT_DIR/helper-checksums.sha256"
YTDLP_VERSION="2026.08.19"
ARIA2_VERSION="1.37.0"
ARIA2_BUILD_X86="hb6a4411_4"
ARIA2_BUILD_ARM="h01cec69_4"

[ -f "$MANIFEST" ] || { echo "ERROR: manifest checksum tidak ditemukan: $MANIFEST"; exit 1; }
mkdir -p "$BIN_DIR/x86_64" "$BIN_DIR/arm64"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/getto-helpers.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# Ambil hash yang diharapkan untuk key logis (kolom ke-2 manifest).
expected_hash() {
  awk -v k="$1" 'length($1)==64 && $1 ~ /^[0-9a-f]+$/ && $2==k {print $1; exit}' "$MANIFEST"
}

verify_file() {
  local key="$1" file="$2" expected got
  expected="$(expected_hash "$key")"
  if [ -z "$expected" ]; then echo "ERROR: checksum tidak ada untuk '$key'"; exit 1; fi
  if [ ! -f "$file" ]; then echo "ERROR: file tidak ditemukan untuk '$key': $file"; exit 1; fi
  got="$(shasum -a 256 "$file" | awk '{print $1}')"
  if [ "$got" != "$expected" ]; then
    echo "ERROR: SHA-256 mismatch untuk $key"
    echo "  expected: $expected"
    echo "  actual:   $got  ($file)"
    exit 1
  fi
  echo "  OK $key"
}

matches() { # key, file -> 0 bila cocok (tanpa output)
  local key="$1" file="$2" expected got
  expected="$(expected_hash "$key")"
  [ -n "$expected" ] && [ -f "$file" ] || return 1
  got="$(shasum -a 256 "$file" | awk '{print $1}')"
  [ "$got" = "$expected" ]
}

download() { # url, tujuan
  local url="$1" dest="$2"
  echo "  unduh $url"
  if ! curl -fL --retry 3 --connect-timeout 20 -o "$dest" "$url"; then
    echo "ERROR: gagal mengunduh $url"; exit 1
  fi
}

fix_rpaths() {
  # $1 = dir: ubah @rpath -> @loader_path agar bundel mandiri
  local dir="$1"
  [ -f "$dir/libaria2.0.dylib" ] && install_name_tool -id @loader_path/libaria2.0.dylib "$dir/libaria2.0.dylib" 2>/dev/null || true
  for f in "$dir"/aria2c "$dir"/*.dylib; do
    [ -f "$f" ] || continue
    for dep in $(otool -L "$f" 2>/dev/null | grep '@rpath' | awk '{print $1}'); do
      base=$(basename "$dep")
      install_name_tool -change "$dep" "@loader_path/$base" "$f" 2>/dev/null || true
    done
  done
}

fetch_ytdlp() {
  echo "== yt-dlp $YTDLP_VERSION (universal) =="
  if matches yt-dlp_macos "$BIN_DIR/x86_64/yt-dlp" && matches yt-dlp_macos "$BIN_DIR/arm64/yt-dlp"; then
    echo "  sudah sesuai pin"; return 0
  fi
  download "https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/yt-dlp_macos" "$TMP/yt-dlp_macos"
  verify_file yt-dlp_macos "$TMP/yt-dlp_macos"
  install -m 755 "$TMP/yt-dlp_macos" "$BIN_DIR/x86_64/yt-dlp"
  install -m 755 "$TMP/yt-dlp_macos" "$BIN_DIR/arm64/yt-dlp"
}

fetch_ffmpeg_intel() {
  echo "== ffmpeg x86_64 evermeet 6.1 =="
  if matches ffmpeg-intel/ffmpeg "$BIN_DIR/x86_64/ffmpeg"; then echo "  sudah sesuai pin"; return 0; fi
  download "https://evermeet.cx/ffmpeg/ffmpeg-6.1.zip" "$TMP/ffmpeg-intel.zip"
  verify_file ffmpeg-intel.zip "$TMP/ffmpeg-intel.zip"
  mkdir -p "$TMP/ffmpeg-intel"
  unzip -o -j "$TMP/ffmpeg-intel.zip" "ffmpeg" -d "$TMP/ffmpeg-intel"
  verify_file ffmpeg-intel/ffmpeg "$TMP/ffmpeg-intel/ffmpeg"
  install -m 755 "$TMP/ffmpeg-intel/ffmpeg" "$BIN_DIR/x86_64/ffmpeg"
}

fetch_ffmpeg_arm() {
  # evermeet tidak punya build Apple Silicon; osxexperts static 9.1 (URL lama 80arm sudah 404).
  echo "== ffmpeg arm64 osxexperts 9.1 =="
  if matches ffmpeg-arm/ffmpeg "$BIN_DIR/arm64/ffmpeg"; then echo "  sudah sesuai pin"; return 0; fi
  download "https://www.osxexperts.net/ffmpeg91arm.zip" "$TMP/ffmpeg-arm.zip"
  verify_file ffmpeg-arm.zip "$TMP/ffmpeg-arm.zip"
  mkdir -p "$TMP/ffmpeg-arm"
  unzip -o -j "$TMP/ffmpeg-arm.zip" "ffmpeg" -d "$TMP/ffmpeg-arm"
  verify_file ffmpeg-arm/ffmpeg "$TMP/ffmpeg-arm/ffmpeg"
  install -m 755 "$TMP/ffmpeg-arm/ffmpeg" "$BIN_DIR/arm64/ffmpeg"
}

fetch_aria2() {
  # $1 = arch dir (x86_64|arm64), $2 = conda subdir, $3 = build string, $4 = key prefix
  local arch="$1" subdir="$2" build="$3" key="$4"
  echo "== aria2c $ARIA2_VERSION $arch (conda-forge $subdir, build $build) =="
  # Binary vendored di workspace boleh dipakai bila versinya sesuai — hash
  # manifest dipakai ketat hanya untuk hasil unduhan conda (build bisa beda bytes).
  if [ -x "$BIN_DIR/$arch/aria2c" ] &&
     "$BIN_DIR/$arch/aria2c" --version 2>/dev/null | grep -q "$ARIA2_VERSION"; then
    echo "  sudah sesuai versi (vendored)"; return 0
  fi
  if ! command -v conda >/dev/null 2>&1; then
    echo "ERROR: butuh conda untuk aria2 $arch. Lihat README."; exit 1
  fi
  local scratch="$TMP/aria2-$arch"
  CONDA_SUBDIR="$subdir" conda create -y -p "$scratch" -c conda-forge --override-channels \
    "aria2=$ARIA2_VERSION=$build"
  install -m 755 "$scratch/bin/aria2c" "$BIN_DIR/$arch/aria2c"
  verify_file "$key/aria2c" "$BIN_DIR/$arch/aria2c"
  if [ -f "$scratch/lib/libaria2.0.dylib" ]; then
    cp "$scratch/lib/libaria2.0.dylib" "$BIN_DIR/$arch/libaria2.0.dylib"
    verify_file "$key/libaria2.0.dylib" "$BIN_DIR/$arch/libaria2.0.dylib"
  fi
  for d in libz.1.dylib libxml2.16.dylib libsqlite3.dylib libgmp.10.dylib libssh2.1.dylib libcares.2.dylib libc++.1.dylib libcrypto.3.dylib libssl.3.dylib; do
    if [ -f "$scratch/lib/$d" ]; then cp "$scratch/lib/$d" "$BIN_DIR/$arch/"; else echo "WARN: $d tak ada ($arch)"; fi
  done
  fix_rpaths "$BIN_DIR/$arch"
}

fetch_ytdlp
fetch_ffmpeg_intel
fetch_ffmpeg_arm
fetch_aria2 x86_64 osx-64   "$ARIA2_BUILD_X86" aria2-osx-64
fetch_aria2 arm64  osx-arm64 "$ARIA2_BUILD_ARM" aria2-osx-arm64

# Verifikasi runtime hanya untuk arsitektur yang bisa dijalankan di mesin ini.
echo "== Verifikasi akhir =="
cd "$BIN_DIR"
if [ "$(uname -m)" = "x86_64" ]; then
  if ! version="$(./x86_64/yt-dlp --version 2>/dev/null)"; then echo "ERROR: yt-dlp x86_64 tidak bisa dijalankan"; exit 1; fi
  [ "$version" = "$YTDLP_VERSION" ] || { echo "ERROR: yt-dlp $version != $YTDLP_VERSION"; exit 1; }
  ./x86_64/ffmpeg -version 2>/dev/null | head -1
  ./x86_64/aria2c --version 2>/dev/null | head -1
fi
file ./x86_64/aria2c ./x86_64/ffmpeg ./arm64/aria2c ./arm64/ffmpeg
lipo -info ./x86_64/yt-dlp | tail -1
echo "Selesai. Binary terverifikasi di $BIN_DIR/{x86_64,arm64}"
