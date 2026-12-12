#!/bin/bash
# Notarisasi DMG Getto via notarytool, staple ticket, lalu cek Gatekeeper.
#
# Pemakaian:
#   bash scripts/notarize.sh [path/ke/Getto.dmg]   # default: build/Getto.dmg
#
# Kredensial (jangan pernah di-hardcode / di-commit). Prioritas:
#   A) NOTARYTOOL_PROFILE (atau KEYCHAIN_PROFILE) — DISARANKAN.
#      `xcrun notarytool store-credentials "$PROFILE" ...` sekali, lalu cukup
#      export NOTARYTOOL_PROFILE=nama-profile. Tidak ada secret di argv/ps.
#   B) APPLE_API_KEY (key ID), APPLE_API_ISSUER (issuer ID), APPLE_API_KEY_PATH (.p8)
#      Isi .p8 tidak pernah dikirim lewat command line (cuma path-nya).
#   C) APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD — fallback; notarytool
#      mewajibkan --password jadi nilai ini tetap terlihat di `ps`. Pakai A/B.
#
# CATATAN: notarisasi hanya berhasil untuk binary yang ditandatangani dengan
# sertifikat "Developer ID Application". scripts/build.sh memakai ad-hoc
# secara default; untuk distribusi set DEVELOPER_IDENTITY sebelum build.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$SCRIPT_DIR/.."
DMG="${1:-$ROOT/build/Getto.dmg}"

log() { echo "$@"; }
die() { echo "ERROR: $*" >&2; exit 1; }

command -v xcrun >/dev/null 2>&1 || die "xcrun tidak ditemukan (butuh Xcode command line tools)."

# ---------- Pilih mode kredensial ----------
NOTARY_ARGS=()
PROFILE="${NOTARYTOOL_PROFILE:-${KEYCHAIN_PROFILE:-}}"
if [ -n "$PROFILE" ]; then
  MODE="keychain-profile"
  NOTARY_ARGS=(--keychain-profile "$PROFILE")
elif [ -n "${APPLE_API_KEY:-}" ] || [ -n "${APPLE_API_ISSUER:-}" ] || [ -n "${APPLE_API_KEY_PATH:-}" ]; then
  MODE="api"
  for var in APPLE_API_KEY APPLE_API_ISSUER APPLE_API_KEY_PATH; do
    [ -n "${!var:-}" ] || die "variabel $var belum diisi (mode API)"
  done
  [ -f "$APPLE_API_KEY_PATH" ] || die "file APPLE_API_KEY_PATH tidak ditemukan: $APPLE_API_KEY_PATH"
  # Hanya path/key-ID/issuer yang lewat argv — isi .p8 tidak pernah.
  NOTARY_ARGS=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY" --issuer "$APPLE_API_ISSUER")
elif [ -n "${APPLE_ID:-}" ] || [ -n "${APPLE_TEAM_ID:-}" ] || [ -n "${APPLE_APP_PASSWORD:-}" ]; then
  MODE="apple-id"
  for var in APPLE_ID APPLE_TEAM_ID APPLE_APP_PASSWORD; do
    [ -n "${!var:-}" ] || die "variabel $var belum diisi (mode Apple ID)"
  done
  log "PERINGATAN: --password terlihat di process list. Gunakan NOTARYTOOL_PROFILE atau kredensial API."
  NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
else
  die "kredensial Apple belum diset.

Pilih salah satu:
  A) export NOTARYTOOL_PROFILE=nama-profile
     (simpan sekali: xcrun notarytool store-credentials nama-profile --apple-id ... --team-id ... --password ...)
  B) export APPLE_API_KEY=... APPLE_API_ISSUER=... APPLE_API_KEY_PATH=/path/AuthKey_XXX.p8
  C) export APPLE_ID=... APPLE_TEAM_ID=... APPLE_APP_PASSWORD=...   (kurang aman)

Jangan simpan nilai ini di repository."
fi

# Argumen relatif biasanya ditulis dari root proyek; dukung juga dari CWD.
if [[ "$DMG" != /* ]] && [ -f "$PWD/$DMG" ]; then DMG="$PWD/$DMG"; fi
[ -f "$DMG" ] || die "DMG tidak ditemukan: $DMG (jalankan scripts/build.sh dan scripts/make-dmg.sh dulu)"

log "== Kirim ke notarytool (mode $MODE): $(basename "$DMG") =="
xcrun notarytool submit "$DMG" --wait "${NOTARY_ARGS[@]}"

log "== Staple ticket ke DMG =="
xcrun stapler staple "$DMG"

# spctl butuh path .app, jadi mount DMG sementara (readonly).
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/getto-notarize.XXXXXX")"
MOUNTED=0
cleanup() {
  if [ "$MOUNTED" = "1" ]; then hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true; fi
  rmdir "$MOUNT" >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "== Cek Gatekeeper pada .app di dalam DMG =="
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT" >/dev/null
MOUNTED=1
APP="$(find "$MOUNT" -maxdepth 1 -type d -name '*.app' -print -quit)"
[ -n "$APP" ] || die "tidak ada .app di root DMG: $DMG"
# -t exec untuk .app; -t install hanya untuk paket installer.
spctl -a -vv -t exec "$APP"

log "OK: $DMG dinotarisasi, di-staple, dan lolos Gatekeeper."
