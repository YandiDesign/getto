#!/bin/bash
# Notarisasi DMG Getto via notarytool, staple ticket, lalu cek Gatekeeper.
#
# Pemakaian:
#   bash scripts/notarize.sh [path/ke/Getto.dmg]   # default: build/Getto.dmg
#
# Kredensial (jangan pernah di-hardcode / di-commit):
#   Opsi A (Apple ID + app-specific password):
#     APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD
#   Opsi B (App Store Connect API key):
#     APPLE_API_KEY (key ID), APPLE_API_ISSUER (issuer ID), APPLE_API_KEY_PATH (file .p8)
#
# CATATAN: notarisasi hanya berhasil untuk binary yang ditandatangani dengan
# sertifikat "Developer ID Application". scripts/build.sh memakai tanda tangan
# ad-hoc untuk build lokal; untuk distribusi, ganti identitas codesign-nya.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$SCRIPT_DIR/.."

DMG="${1:-$ROOT/build/Getto.dmg}"

# ---------- Validasi kredensial ----------
MODE=""
MISSING=""
if [ -n "${APPLE_ID:-}" ] || [ -n "${APPLE_TEAM_ID:-}" ] || [ -n "${APPLE_APP_PASSWORD:-}" ]; then
  MODE="id"
  for var in APPLE_ID APPLE_TEAM_ID APPLE_APP_PASSWORD; do
    [ -n "${!var:-}" ] || MISSING="$MISSING $var"
  done
elif [ -n "${APPLE_API_KEY:-}" ] || [ -n "${APPLE_API_ISSUER:-}" ] || [ -n "${APPLE_API_KEY_PATH:-}" ]; then
  MODE="api"
  for var in APPLE_API_KEY APPLE_API_ISSUER APPLE_API_KEY_PATH; do
    [ -n "${!var:-}" ] || MISSING="$MISSING $var"
  done
  if [ -n "${APPLE_API_KEY_PATH:-}" ] && [ ! -f "$APPLE_API_KEY_PATH" ]; then
    echo "ERROR: file APPLE_API_KEY_PATH tidak ditemukan: $APPLE_API_KEY_PATH"
    exit 1
  fi
else
  echo "ERROR: kredensial Apple belum diset."
fi

if [ -z "$MODE" ] || [ -n "$MISSING" ]; then
  if [ -n "$MISSING" ]; then
    echo "ERROR: variabel berikut belum diisi:$MISSING"
  fi
  echo
  echo "Pilih salah satu:"
  echo "  A) export APPLE_ID=... APPLE_TEAM_ID=... APPLE_APP_PASSWORD=..."
  echo "     (APPLE_APP_PASSWORD = app-specific password, bukan password Apple ID)"
  echo "  B) export APPLE_API_KEY=... APPLE_API_ISSUER=... APPLE_API_KEY_PATH=/path/AuthKey_XXX.p8"
  echo
  echo "Jangan simpan nilai ini di repository."
  exit 1
fi

# Argumen relatif biasanya ditulis dari root proyek; dukung juga dari CWD.
if [[ "$DMG" != /* ]] && [ -f "$PWD/$DMG" ]; then DMG="$PWD/$DMG"; fi
if [ ! -f "$DMG" ]; then
  echo "ERROR: DMG tidak ditemukan: $DMG"
  echo "       Jalankan scripts/build.sh dan scripts/make-dmg.sh dulu."
  exit 1
fi

echo "== Kirim ke notarytool (mode $MODE): $(basename "$DMG") =="
if [ "$MODE" = "id" ]; then
  xcrun notarytool submit "$DMG" --wait \
    --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD"
else
  xcrun notarytool submit "$DMG" --wait \
    --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY" --issuer "$APPLE_API_ISSUER"
fi

echo "== Staple ticket ke DMG =="
xcrun stapler staple "$DMG"

# spctl butuh path .app, jadi mount DMG sementara (readonly).
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/getto-notarize.XXXXXX")"
MOUNTED=0
cleanup() {
  if [ "$MOUNTED" = "1" ]; then hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true; fi
  rmdir "$MOUNT" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== Cek Gatekeeper pada .app di dalam DMG =="
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT" >/dev/null
MOUNTED=1
APP="$(find "$MOUNT" -maxdepth 1 -type d -name '*.app' -print -quit)"
if [ -z "$APP" ]; then
  echo "ERROR: tidak ada .app di root DMG: $DMG"
  exit 1
fi
spctl -a -vv -t install "$APP"

echo "OK: $DMG dinotarisasi, di-staple, dan lolos Gatekeeper."
