#!/usr/bin/env bash
# sync.sh - make .build/app match the overlay and the submodule pin.
#
# Called by entry.sh before any Flutter command that needs the tree. It is a
# no-op when nothing changed, which is what keeps repeated `run` calls
# incremental: composing wipes .build/app, and that would throw away .dart_tool
# and the cargokit (Rust) cache every time.
#
# Usage: sync.sh [linux|windows|macos|android]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/.build/app"
STAMP="$ROOT/.build/.stamp"
TARGET="${1:-linux}"

mkdir -p "$ROOT/.build"

# The entry point holds the checkout lock for the whole command, so preparation
# must not try to take it again.

pin="$(git -C "$ROOT/dart/vendor/mangayomi" rev-parse HEAD 2>/dev/null || echo unknown)"

if [ -f "$STAMP" ] && [ "$(sed -n 1p "$STAMP")" = "$pin" ] && [ -f "$OUT/pubspec.yaml" ]; then
  if [ -z "$(find "$ROOT/dart" "$ROOT/.scripts" -newer "$STAMP" -type f -print -quit 2>/dev/null)" ]; then
    echo "sync: tree up to date ($pin)"
  else
    # The upstream pin did not move, so the tree stays and only the overlay is
    # refreshed. Rebuilding the tree from scratch would throw away the native
    # and Dart caches and make every edit cost a full rebuild.
    echo "sync: updating overlay ($pin)"
    if [ "$ROOT/dart/pubspec.yaml" -nt "$STAMP" ]; then manifest_changed=1; else manifest_changed=0; fi
    "$ROOT/.scripts/build/compose.sh" --overlay-only "$OUT"
    touch "$STAMP"
    # Dependencies only need resolving when the manifest itself changed.
    if [ "$manifest_changed" = 1 ] || [ ! -f "$OUT/pubspec.lock" ]; then
      (cd "$OUT" && flutter pub get)
    fi
  fi
else
  echo "sync: composing $pin"
  "$ROOT/.scripts/build/compose.sh" "$OUT"
  printf '%s\n' "$pin" > "$STAMP"
  # A fresh tree needs its dependencies and the launcher icons regenerated.
  (
    cd "$OUT"
    flutter pub get
    dart pub get --directory=rust_builder/cargokit/build_tool
    dart run flutter_launcher_icons
  )
fi

# --- yuri-sync sidecar -----------------------------------------------------
case "$TARGET" in
  windows) GLOB="*win*" ;;
  macos)   GLOB="*macos*" ;;
  *)       GLOB="*linux" ;;
esac
PKG_BIN="$(ls "$ROOT"/ts/dist/binaries/$GLOB 2>/dev/null | head -1 || true)"
if [ -n "$PKG_BIN" ] && [ -f "$PKG_BIN" ]; then
  DEST="$OUT/assets/yuri-sync/yuri-sync"
  if [ ! -f "$DEST" ] || [ "$PKG_BIN" -nt "$DEST" ]; then
    mkdir -p "$(dirname "$DEST")"
    cp "$PKG_BIN" "$DEST"
    chmod +x "$DEST"
  fi
else
  # The app still runs without it; only the tracker bridge is dead.
  echo "warning: no ts/dist/binaries binary matching $GLOB - the tracker bridge will not work" >&2
fi

# --- Android signing config ------------------------------------------------
# Written here, after any compose, because compose replaces android/.
if [ "$TARGET" = "android" ] && [ -n "${ANDROID_KEYSTORE_BASE64:-}" ]; then
  for n in ANDROID_KEYSTORE_BASE64 ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_ALIAS ANDROID_KEY_PASSWORD; do
    eval "v=\$$n"
    [ -n "$v" ] || { echo "error: missing $n" >&2; exit 1; }
  done
  printf '%s' "$ANDROID_KEYSTORE_BASE64" | tr -d '\n\r ' \
    | base64 --decode --ignore-garbage > "$OUT/android/app/yurireader.jks"
  test -s "$OUT/android/app/yurireader.jks"
  cat > "$OUT/android/key.properties" <<EOF
storePassword=$ANDROID_KEYSTORE_PASSWORD
keyPassword=$ANDROID_KEY_PASSWORD
keyAlias=$ANDROID_KEY_ALIAS
storeFile=yurireader.jks
EOF
fi
