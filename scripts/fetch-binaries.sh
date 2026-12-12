#!/bin/bash
# Unduh binary pendukung UNIVERSAL ke Getto/Resources/bin/<arch>/ — VERSI DI-PIN.
#   x86_64: yt-dlp 2026.08.19 (universal), ffmpeg evermeet 6.1, aria2 conda-forge 1.37.0 (hb6a4411_4)
#   arm64 : yt-dlp 2026.08.19 (universal), ffmpeg osxexperts 9.1, aria2 conda-forge 1.37.0 (h01cec69_4)
#
# Dua jenis pin di scripts/helper-checksums.sha256:
#   src/...    = hash artefa hasil UNDUH (dipakai sebelum install)
#   final/...  = hash file di Getto/Resources/bin/<arch>/ SETELAH
#                install_name_tool + codesign ad-hoc+runtime (dipakai untuk
#                cache acceptance DAN verifikasi akhir).
#
# Aturan penting: cache HANYA diterima bila hash final cocok DAN tanda tangan
# valid. Pin sumber TIDAK pernah dipakai untuk menerima cache — kalau tidak,
# file unsigned (mis. ffmpeg x86_64 evermeet) lolos tanpa ditandatangani.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$SCRIPT_DIR/../Getto/Resources/bin"
MANIFEST="$SCRIPT_DIR/helper-checksums.sha256"
YTDLP_VERSION="2026.08.19"
ARIA2_VERSION="1.37.0"
ARIA2_BUILD_X86="hb6a4411_4"
ARIA2_BUILD_ARM="h01cec69_4"
CURL_MAX_TIME="${CURL_MAX_TIME:-600}"

ARIA2_DYLIBS=(
  libc++.1.dylib libcares.2.dylib libcrypto.3.dylib libgmp.10.dylib
  libsqlite3.dylib libssh2.1.dylib libssl.3.dylib libxml2.16.dylib libz.1.dylib
)

log()  { echo "$@"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

# ---------- Guard: semua helper di bawah adalah Mach-O / tool macOS ----------
[ "$(uname -s)" = "Darwin" ] || die "scripts/fetch-binaries.sh hanya untuk macOS (terdeteksi: $(uname -s))."
for tool in curl shasum awk file lipo otool install_name_tool codesign unzip; do
  command -v "$tool" >/dev/null 2>&1 || die "tool macOS tidak ditemukan: $tool"
done

[ -f "$MANIFEST" ] || die "manifest checksum tidak ditemukan: $MANIFEST"
mkdir -p "$BIN_DIR/x86_64" "$BIN_DIR/arm64"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/getto-helpers.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# ---------- Utilitas manifest ----------
hash_of() { shasum -a 256 "$1" | awk '{print $1}'; }

pin() { # key -> hash (kosong bila tak ada)
  awk -v k="$1" 'length($1)==64 && $1 ~ /^[0-9a-f]+$/ && $2==k {print $1; exit}' "$MANIFEST"
}

require_pin() { # key -> hash, gagal bila tidak ada
  local value
  value="$(pin "$1")"
  [ -n "$value" ] || die "checksum tidak ada untuk '$1' di $MANIFEST"
  printf '%s' "$value"
}

verify_pin() { # key, file -> verifikasi SHA-256 terhadap pin
  local key="$1" file="$2" expected got
  expected="$(require_pin "$key")"
  [ -f "$file" ] || die "file tidak ditemukan untuk '$key': $file"
  got="$(hash_of "$file")"
  if [ "$got" != "$expected" ]; then
    die "SHA-256 mismatch untuk $key
  expected: $expected
  actual:   $got  ($file)
  Jalankan ulang scripts/fetch-binaries.sh (cache ditolak / binary berubah)."
  fi
  log "  OK $key"
}

final_ok() { # key, file -> 0 bila hash FINAL cocok DAN tanda tangan valid
  local key="$1" file="$2" expected
  expected="$(pin "$key")"
  [ -n "$expected" ] && [ -f "$file" ] || return 1
  [ "$(hash_of "$file")" = "$expected" ] || return 1
  codesign --verify --strict --deep "$file" >/dev/null 2>&1 || return 1
  return 0
}

run_install_name_tool() { # jangan pernah diamkan kegagalan (dulu: 2>/dev/null || true)
  if ! install_name_tool "$@"; then
    die "install_name_tool gagal: $*"
  fi
}

sign_helper() { # tandatangani ad-hoc + hardened runtime, lalu verifikasi
  local f="$1"
  codesign --force -s - --options runtime "$f" >/dev/null 2>&1 \
    || die "codesign gagal: $f"
  codesign --verify --strict --deep "$f" >/dev/null 2>&1 \
    || die "verifikasi tanda tangan gagal: $f"
}

assert_arch() { # file, arch -> verifikasi struktural Mach-O tanpa eksekusi
  local f="$1" want="$2" info
  info="$(file -b "$f")"
  printf '%s' "$info" | grep -q "Mach-O.*$want" \
    || die "$f bukan Mach-O $want: $info"
  log "  OK $want: $f"
}

download() { # url, tujuan
  local url="$1" dest="$2"
  log "  unduh $url"
  # Batasi ke HTTPS saja: redirect ke http:// atau file:// tidak boleh.
  curl -fL --proto '=https' --proto-redir '=https' --tlsv1.2 \
    --retry 3 --connect-timeout 20 --max-time "$CURL_MAX_TIME" \
    -o "$dest" "$url" || die "gagal mengunduh $url"
}

fix_rpaths() { # $1 = dir: @rpath -> @loader_path agar bundel mandiri
  local dir="$1" f dep base
  [ -f "$dir/libaria2.0.dylib" ] || die "libaria2.0.dylib tidak ada di $dir"
  run_install_name_tool -id @loader_path/libaria2.0.dylib "$dir/libaria2.0.dylib"
  while IFS= read -r f; do
    while IFS= read -r dep; do
      [ -n "$dep" ] || continue
      base="${dep##*/}"
      run_install_name_tool -change "$dep" "@loader_path/$base" "$f"
    done < <(otool -L "$f" | grep '@rpath' | awk '{print $1}')
  done < <(find "$dir" -type f \( -name 'aria2c' -o -name '*.dylib' \) -print)
}

# ---------- yt-dlp (satu file universal, dipakai di kedua arch) ----------
fetch_ytdlp() {
  log "== yt-dlp $YTDLP_VERSION (universal) =="
  if final_ok "final/x86_64/yt-dlp" "$BIN_DIR/x86_64/yt-dlp" &&
     final_ok "final/arm64/yt-dlp" "$BIN_DIR/arm64/yt-dlp"; then
    log "  sudah sesuai pin final + tanda tangan"; return 0
  fi
  download "https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/yt-dlp_macos" "$TMP/yt-dlp_macos"
  verify_pin "src/yt-dlp_macos" "$TMP/yt-dlp_macos"
  install -m 755 "$TMP/yt-dlp_macos" "$BIN_DIR/x86_64/yt-dlp"
  install -m 755 "$TMP/yt-dlp_macos" "$BIN_DIR/arm64/yt-dlp"
  sign_helper "$BIN_DIR/x86_64/yt-dlp"
  sign_helper "$BIN_DIR/arm64/yt-dlp"
  verify_pin "final/x86_64/yt-dlp" "$BIN_DIR/x86_64/yt-dlp"
  verify_pin "final/arm64/yt-dlp" "$BIN_DIR/arm64/yt-dlp"
}

# ---------- ffmpeg ----------
fetch_ffmpeg_intel() {
  log "== ffmpeg x86_64 evermeet 6.1 =="
  if final_ok "final/x86_64/ffmpeg" "$BIN_DIR/x86_64/ffmpeg"; then
    log "  sudah sesuai pin final + tanda tangan"; return 0
  fi
  download "https://evermeet.cx/ffmpeg/ffmpeg-6.1.zip" "$TMP/ffmpeg-intel.zip"
  verify_pin "src/ffmpeg-intel.zip" "$TMP/ffmpeg-intel.zip"
  mkdir -p "$TMP/ffmpeg-intel"
  unzip -o -j "$TMP/ffmpeg-intel.zip" "ffmpeg" -d "$TMP/ffmpeg-intel"
  verify_pin "src/ffmpeg-intel/ffmpeg" "$TMP/ffmpeg-intel/ffmpeg"
  install -m 755 "$TMP/ffmpeg-intel/ffmpeg" "$BIN_DIR/x86_64/ffmpeg"
  # evermeet mengirim binary tanpa tanda tangan — SELALU tandatangani setelah install.
  sign_helper "$BIN_DIR/x86_64/ffmpeg"
  verify_pin "final/x86_64/ffmpeg" "$BIN_DIR/x86_64/ffmpeg"
}

fetch_ffmpeg_arm() {
  # evermeet tidak punya build Apple Silicon; osxexperts static 9.1.
  log "== ffmpeg arm64 osxexperts 9.1 =="
  if final_ok "final/arm64/ffmpeg" "$BIN_DIR/arm64/ffmpeg"; then
    log "  sudah sesuai pin final + tanda tangan"; return 0
  fi
  download "https://www.osxexperts.net/ffmpeg91arm.zip" "$TMP/ffmpeg-arm.zip"
  verify_pin "src/ffmpeg-arm.zip" "$TMP/ffmpeg-arm.zip"
  mkdir -p "$TMP/ffmpeg-arm"
  unzip -o -j "$TMP/ffmpeg-arm.zip" "ffmpeg" -d "$TMP/ffmpeg-arm"
  verify_pin "src/ffmpeg-arm/ffmpeg" "$TMP/ffmpeg-arm/ffmpeg"
  install -m 755 "$TMP/ffmpeg-arm/ffmpeg" "$BIN_DIR/arm64/ffmpeg"
  # Vendor memberi tanda tangan linker ad-hoc; ganti dengan runtime ad-hoc.
  sign_helper "$BIN_DIR/arm64/ffmpeg"
  verify_pin "final/arm64/ffmpeg" "$BIN_DIR/arm64/ffmpeg"
}

# ---------- aria2 + dylib conda-forge ----------
aria2_files() { # arch -> daftar path (baris per file)
  local arch="$1" d
  printf '%s\n' "$BIN_DIR/$arch/aria2c" "$BIN_DIR/$arch/libaria2.0.dylib"
  for d in "${ARIA2_DYLIBS[@]}"; do printf '%s\n' "$BIN_DIR/$arch/$d"; done
}

aria2_cache_ok() { # arch -> 0 bila SEMUA file aria2 sesuai pin final + tanda tangan
  local arch="$1" f
  while IFS= read -r f; do
    final_ok "final/$arch/$(basename "$f")" "$f" || return 1
  done < <(aria2_files "$arch")
  return 0
}

fetch_aria2() { # arch, conda subdir, build string, key prefix
  local arch="$1" subdir="$2" build="$3" key="$4"
  log "== aria2c $ARIA2_VERSION $arch (conda-forge $subdir, build $build) =="
  # Cache diterima HANYA lewat pin final + codesign. Tidak ada lagi jalan pintas
  # `--version` yang bisa menerima binary vendored unsigned / hasil modify.
  if aria2_cache_ok "$arch"; then
    log "  sudah sesuai pin final + tanda tangan"; return 0
  fi
  command -v conda >/dev/null 2>&1 || die "butuh conda untuk aria2 $arch. Lihat README."

  local scratch="$TMP/aria2-$arch" d f
  CONDA_SUBDIR="$subdir" conda create -y -p "$scratch" -c conda-forge --override-channels \
    "aria2=$ARIA2_VERSION=$build" || die "conda create gagal untuk aria2 $arch"

  install -m 755 "$scratch/bin/aria2c" "$BIN_DIR/$arch/aria2c"
  verify_pin "src/$key/aria2c" "$BIN_DIR/$arch/aria2c"
  [ -f "$scratch/lib/libaria2.0.dylib" ] || die "libaria2.0.dylib tidak ada di env conda ($arch)"
  install -m 755 "$scratch/lib/libaria2.0.dylib" "$BIN_DIR/$arch/libaria2.0.dylib"
  verify_pin "src/$key/libaria2.0.dylib" "$BIN_DIR/$arch/libaria2.0.dylib"
  for d in "${ARIA2_DYLIBS[@]}"; do
    [ -f "$scratch/lib/$d" ] || die "dylib conda wajib tidak ada: $d ($arch)"
    install -m 755 "$scratch/lib/$d" "$BIN_DIR/$arch/$d"
  done

  fix_rpaths "$BIN_DIR/$arch"
  # install_name_tool mengubah load command → tanda tangan conda jadi invalid.
  for f in aria2c libaria2.0.dylib "${ARIA2_DYLIBS[@]}"; do
    sign_helper "$BIN_DIR/$arch/$f"
  done
  while IFS= read -r f; do
    verify_pin "final/$arch/$(basename "$f")" "$f"
  done < <(aria2_files "$arch")
}

fetch_ytdlp
fetch_ffmpeg_intel
fetch_ffmpeg_arm
fetch_aria2 x86_64 osx-64   "$ARIA2_BUILD_X86" aria2-osx-64
fetch_aria2 arm64  osx-arm64 "$ARIA2_BUILD_ARM" aria2-osx-arm64

log "== Verifikasi akhir =="
cd "$BIN_DIR"

# yt-dlp harus benar-benar universal (klaim README: tanpa Rosetta).
if ! lipo -archs ./x86_64/yt-dlp | grep -qw x86_64 ||
   ! lipo -archs ./arm64/yt-dlp | grep -qw arm64; then
  die "yt-dlp tidak universal (x86_64 + arm64)"
fi
log "  OK universal yt-dlp: $(lipo -archs ./x86_64/yt-dlp)"

for f in x86_64/ffmpeg x86_64/aria2c x86_64/*.dylib; do assert_arch "$f" x86_64; done
for f in arm64/ffmpeg arm64/aria2c arm64/*.dylib; do assert_arch "$f" arm64; done

case "$(uname -m)" in
  x86_64)
    version="$(./x86_64/yt-dlp --version 2>/dev/null)" || die "yt-dlp x86_64 tidak bisa dijalankan"
    [ "$version" = "$YTDLP_VERSION" ] || die "yt-dlp $version != $YTDLP_VERSION"
    ./x86_64/ffmpeg -version 2>/dev/null | head -1 || die "ffmpeg x86_64 tidak bisa dijalankan"
    ./x86_64/aria2c --version 2>/dev/null | head -1 || die "aria2c x86_64 tidak bisa dijalankan"
    ;;
  arm64)
    version="$(./arm64/yt-dlp --version 2>/dev/null)" || die "yt-dlp arm64 tidak bisa dijalankan"
    [ "$version" = "$YTDLP_VERSION" ] || die "yt-dlp $version != $YTDLP_VERSION"
    ./arm64/ffmpeg -version 2>/dev/null | head -1 || die "ffmpeg arm64 tidak bisa dijalankan"
    ./arm64/aria2c --version 2>/dev/null | head -1 || die "aria2c arm64 tidak bisa dijalankan"
    ;;
  *)
    log "  INFO: mesin $(uname -m) tidak bisa menjalankan helper macOS —"
    log "  struktur (file/lipo), hash final, dan tanda tangan tetap diverifikasi."
    ;;
esac

log "== Verifikasi hash pin final (semua helper) =="
for arch in x86_64 arm64; do
  while IFS= read -r f; do
    verify_pin "final/$arch/$(basename "$f")" "$f"
  done < <(find "./$arch" -type f \( -perm -111 -o -name '*.dylib' \) -print | sort)
done

log "== Verifikasi tanda tangan helper =="
while IFS= read -r f; do
  codesign --verify --strict --deep "$f" || die "tanda tangan invalid: $f"
  log "  OK tanda tangan: $f"
done < <(find ./x86_64 ./arm64 -type f \( -perm -111 -o -name '*.dylib' \) -print | sort)

log "Selesai. Binary terverifikasi di $BIN_DIR/{x86_64,arm64}"
