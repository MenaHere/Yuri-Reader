#!/usr/bin/env bash
# entry.sh - run any Flutter command against this fork's composed app tree.
#
# Usage: ./entry.sh <flutter command> [flutter arguments...]
#
#   ./entry.sh run                  flutter run
#   ./entry.sh run -d linux         flutter run -d linux (hot reload)
#   ./entry.sh build linux --debug  flutter build linux --debug
#   ./entry.sh build apk --release  signed when the keystore secrets are set
#   ./entry.sh pub get              flutter pub get
#   ./entry.sh analyze | test | drive | attach
#
# Every argument is Flutter's own; nothing here invents flags. The tree is
# prepared first (see .scripts/sync.sh), and only when it actually changed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$ROOT/.build/app"

usage() {
  sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  ""|help|-h|--help) usage; exit 0 ;;
  clean)
    echo "refusing: flutter clean deletes the Rust build cache and forces a full rebuild." >&2
    echo "use ./entry.sh build <target> --debug, or delete .build/app if you really mean it." >&2
    exit 1 ;;
esac

# Commands that do not touch the app tree: run them untouched, no sync cost.
case "$1" in
  --version|doctor|devices|config|channel|upgrade|create|precache|emulators)
    exec flutter "$@" ;;
esac

# Which platform the arguments target, for the sidecar binary and the keystore.
args=" $* "
case "$args" in
  *apk*|*appbundle*|*aar*) TARGET="android" ;;
  *windows*) TARGET="windows" ;;
  *macos*)   TARGET="macos" ;;
  *linux*)   TARGET="linux" ;;
  *)
    case "$(uname -s)" in
      Darwin) TARGET="macos" ;;
      MINGW*|MSYS*|CYGWIN*) TARGET="windows" ;;
      *) TARGET="linux" ;;
    esac ;;
esac

MODE="debug"
case "$args" in
  *--release*) MODE="release" ;;
  *--profile*) MODE="profile" ;;
esac

# One command at a time in this checkout: preparing the tree wipes it, so a
# second command starting while the first builds would delete the files it is
# building from. The lock is held for the whole run, not just the preparation.
exec 9>"$ROOT/.build.lock"
if ! flock -w 3600 9; then
  echo "error: timed out waiting for another build in this checkout" >&2
  exit 1
fi

"$ROOT/.scripts/sync.sh" "$TARGET"
cd "$OUT"
if [ "$1" = "build" ]; then
  flutter "$@"
  "$ROOT/.scripts/post_build.sh" "$TARGET" "$MODE"
else
  exec flutter "$@"
fi
