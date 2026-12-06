#!/usr/bin/env bash
# compose.sh - build the Yuri-Reader app tree from upstream mangayomi + dart overlay.
#
# The Yuri-Reader repo no longer contains the mangayomi app tree. Instead:
#   dart/vendor/mangayomi  - upstream mangayomi submodule (pinned SHA)
#   dart/      - Yuri-Reader's own files (replace or add to upstream)
# This script combines them into a buildable app tree:
#   1. copy upstream tree
#   2. apply the fork's global renames (package name, rust lib, app id,
#      binary names, display names) - matching exactly what the fork renamed
#      and what it deliberately left alone (runtime strings, iOS/macOS)
#   3. overlay the dart files
#   4. rename the brand inside the translation catalogues
#
# Usage: compose.sh [--overlay-only] [OUT_DIR]
#   (default: <repo>/.build/app)
#   --overlay-only  re-apply the overlay onto a tree that is already prepared,
#                   keeping its build caches. The caller only uses this when the
#                   upstream pin has not moved.
# Env:   SRC=<upstream tree>    (default: <repo>/dart/vendor/mangayomi)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="${SRC:-$ROOT/dart/vendor/mangayomi}"
OVERLAY_ONLY=0
if [ "${1:-}" = "--overlay-only" ]; then OVERLAY_ONLY=1; shift; fi
OUT="${1:-$ROOT/.build/app}"

if [ ! -f "$SRC/pubspec.yaml" ]; then
  echo "error: upstream mangayomi not found at $SRC" >&2
  echo "       run: git submodule update --init --recursive" >&2
  exit 1
fi

if [ "$OVERLAY_ONLY" = 0 ]; then
rm -rf "$OUT"
mkdir -p "$OUT"
cp -a "$SRC/." "$OUT/"

# --- Pass 1: Dart files - package + rust lib renames only -------------------
# The fork renamed imports (package:mangayomi -> package:yuri_reader) and the
# rust lib name everywhere, but KEPT runtime strings in Dart code
# (user-data paths, URL schemes, display text, github URLs).
find "$OUT" -name "*.dart" \
  ! -path "$OUT/lib/src/rust/frb_generated.io.dart" \
  -print0 | xargs -0 sed -i \
    -e 's/package:mangayomi/package:yuri_reader/g' \
    -e 's/rust_lib_mangayomi/rust_lib_yuri_reader/g'

# --- Pass 2: platform / config files - full rename set ----------------------
# The fork renamed app id, binary names, display names and rust symbols in
# platform configs. Files the fork left untouched (iOS/macOS project files,
# stale bindings) are excluded so the composed tree matches the fork exactly.
find "$OUT" -type f \
  \( -name "*.gradle" -o -name "*.xml" -o -name "*.plist" -o -name "*.xcconfig" \
     -o -name "*.rc" -o -name "*.cpp" -o -name "*.cc" -o -name "*.yaml" \
     -o -name "*.json" -o -name "*.sh" -o -name "*.desktop" -o -name "*.podspec" \
     -o -name "*.toml" -o -name "*.lock" -o -name "*.cmake" -o -name "*.rs" \
     -o -name "*.go" -o -name "*.kt" -o -name "CMakeLists.txt" \) \
  ! -path "$OUT/ios/*" \
  ! -path "$OUT/macos/*" \
  -print0 | xargs -0 sed -i \
    -e 's/rust_lib_mangayomi/rust_lib_yuri_reader/g' \
    -e 's/com\.mangayomi\.forked/com.mena.yurireader/g' \
    -e 's/com\.kodjodevf\.mangayomi/com.mena.yurireader/g' \
    -e 's/mangayomi_rust/yuri_reader_rust/g' \
    -e 's/Mangayomi Forked/YuriReader/g' \
    -e 's/mangayomi forked/yurireader/g' \
    -e 's/mangayomi/yurireader/g' \
    -e 's/Mangayomi/YuriReader/g'

# ios/macos display-name files (the fork renamed these, kept the rest as-is)
sed -i -e 's/com\.mangayomi\.forked/com.mena.yurireader/g' \
  -e 's/com\.kodjodevf\.mangayomi/com.mena.yurireader/g' \
  -e 's/Mangayomi Forked/YuriReader/g' -e 's/mangayomi forked/yurireader/g' \
  -e 's/mangayomi/yurireader/g' -e 's/Mangayomi/YuriReader/g' \
  "$OUT/ios/Runner/Info.plist" \
  "$OUT/macos/Runner/Configs/AppInfo.xcconfig" \
  "$OUT/macos/Runner/Info.plist"

# Windows version block: the display strings above went through the lowercase
# rename, so the executable's properties read "yurireader" while every other
# platform reads "YuriReader". Only these two lines are display text;
# InternalName and OriginalFilename name the file itself and stay lowercase,
# as does the binary name the build produces.
RC_FILE="$OUT/windows/runner/Runner.rc"
sed -i \
  -e 's/VALUE "FileDescription", "yurireader"/VALUE "FileDescription", "YuriReader"/' \
  -e 's/VALUE "ProductName", "yurireader"/VALUE "ProductName", "YuriReader"/' \
  "$RC_FILE"
if [ "$(grep -c 'VALUE "\(FileDescription\|ProductName\)", "YuriReader"' "$RC_FILE")" -ne 2 ]; then
  echo "error: the windows version block no longer carries the display brand" >&2
  exit 1
fi

# --- directory / file renames ----------------------------------------------
# The package directory has been named both ways across upstream revisions.
ANDROID_PKG=""
for p in "com/kodjodevf/mangayomi" "com/mangayomi/forked"; do
  if [ -d "$OUT/android/app/src/main/kotlin/$p" ]; then ANDROID_PKG="$p"; break; fi
done
if [ -z "$ANDROID_PKG" ]; then
  echo "error: no known android package directory in the upstream tree" >&2
  exit 1
fi
mkdir -p "$OUT/android/app/src/main/kotlin/com/mena"
mv "$OUT/android/app/src/main/kotlin/$ANDROID_PKG" \
   "$OUT/android/app/src/main/kotlin/com/mena/yurireader"
mv "$OUT/linux/mangayomi.desktop" "$OUT/linux/yurireader.desktop"
mv "$OUT/rust_builder/ios/rust_lib_mangayomi.podspec" \
   "$OUT/rust_builder/ios/rust_lib_yuri_reader.podspec"
mv "$OUT/rust_builder/macos/rust_lib_mangayomi.podspec" \
   "$OUT/rust_builder/macos/rust_lib_yuri_reader.podspec"
fi  # end full composition

# --- bridge custom files ---------------------------------------------------
# On an overlay-only pass, files the previous overlay put in the tree that no
# longer exist here have to go, or they keep compiling as if they were ours.
if [ "$OVERLAY_ONLY" = 1 ] && [ -f "$ROOT/.build/.overlay-files" ]; then
  while IFS= read -r rel; do
    [ -e "$ROOT/dart/$rel" ] || rm -f "$OUT/${rel#./}"
  done < "$ROOT/.build/.overlay-files"
fi
rsync -a --exclude vendor "$ROOT/dart/." "$OUT/"
(cd "$ROOT/dart" && find . -type f ! -path './vendor/*' -print) \
  > "$ROOT/.build/.overlay-files"

# --- Pass 3: translation catalogues ----------------------------------------
# The renames above leave l10n alone, so the first-run screen and the lock,
# startup and error-report strings still call the app by the upstream name.
# The catalogues get the same brand set as the display names, so every surface
# a reader meets says the same thing. A catalogue string that carries a URL
# must keep pointing where it points, so the rename refuses to run while the
# brand sits inside one instead of quietly rewriting the link.
if grep -rhi 'mangayomi' "$OUT"/lib/l10n/*.arb | grep -q '://'; then
  echo "error: a catalogue string carries a URL containing the upstream brand" >&2
  echo "       rename that string by hand; it must not follow the brand" >&2
  exit 1
fi
# The committed gen-l10n output is renamed with them: the build regenerates it
# from the catalogues anyway, but analysis and a grep of the tree see this copy.
find "$OUT/lib/l10n" -type f \( -name "*.arb" -o -name "*.dart" \) -print0 \
  | xargs -0 sed -i \
    -e 's/mangayomi/yurireader/g' \
    -e 's/Mangayomi/YuriReader/g'

# Flutter 3.47 deprecated package:flutter/material.dart in favour of its own
# package. The tree predates that move, and the SDK this builds with does not,
# so the import is rewritten once here rather than in every file.
find "$OUT" -name '*.dart' -print0 | xargs -0 sed -i \
  -e 's|package:flutter/material\.dart|package:material_ui/material_ui.dart|g'

# --- extension compatibility version ---------------------------------------
# Mangayomi's extension index states the app version each extension needs
# (appMinVerReq, currently 0.5.0) and fetch_sources_list.dart compares that with
# the app's own version. The fork carries its own release numbering (0.2.x), so
# the comparison is false for every extension and the Browse extension list
# comes out empty while the same repository fills up on upstream. What the
# extensions are really tested against is the mangayomi version this tree is
# built from, so the check is pointed at that version instead. The fork's own
# numbering, and the update check that reads it, are left alone.
#
# Runs after the overlay so a fork copy of the file cannot undo it, and fails
# loudly if upstream reshapes the lines it edits.
BASE_VERSION="$(sed -n 's/^version: *\([0-9][0-9.]*\).*/\1/p' "$SRC/pubspec.yaml" | head -1)"
if [ -z "$BASE_VERSION" ]; then
  echo "error: cannot read the mangayomi version from $SRC/pubspec.yaml" >&2
  exit 1
fi
COMPAT_FILE="$OUT/lib/services/fetch_sources_list.dart"
# Two shapes exist across upstream revisions: an async platform lookup, and a
# const in lib/utils/app_version.dart. Both end up comparing the extension's
# stated minimum against the app's own numbering, which the fork renames; point
# the comparison at the mangayomi version this tree was composed from instead.
if [ "$(grep -c 'compareVersions(_mangayomiBaseVersion,' "$COMPAT_FILE" || true)" -ge 2 ]; then
  : # already pointed at the composed version; the const below is refreshed
elif [ "$(grep -c 'compareVersions(info.version,' "$COMPAT_FILE" || true)" -ge 2 ]; then
  sed -i \
    -e "/^import 'package:package_info_plus\/package_info_plus.dart';\$/d" \
    -e "s|^  final info = await PackageInfo.fromPlatform();\$|  final info = (version: _mangayomiBaseVersion);|" \
    "$COMPAT_FILE"
elif [ "$(grep -c 'compareVersions(appVersion,' "$COMPAT_FILE" || true)" -ge 2 ]; then
  sed -i \
    -e "/^import 'package:yuri_reader\/utils\/app_version.dart';\$/d" \
    -e "s/compareVersions(appVersion,/compareVersions(_mangayomiBaseVersion,/g" \
    "$COMPAT_FILE"
else
  echo "error: no known extension version comparison in fetch_sources_list.dart" >&2
  exit 1
fi
# Declared at the end: the const needs no import, and the directives stay first.
# Re-applying the overlay must not stack a second declaration.
if grep -q '^const _mangayomiBaseVersion = ' "$COMPAT_FILE"; then
  sed -i "s|^const _mangayomiBaseVersion = .*\$|const _mangayomiBaseVersion = '$BASE_VERSION';|" \
    "$COMPAT_FILE"
else
  {
    echo ""
    echo "/// The mangayomi version this tree is built from. The extension index"
    echo "/// states the app version each extension needs, and the fork numbers"
    echo "/// itself on its own scale, which the index knows nothing about, so the"
    echo "/// compatibility check reads this instead. Set by .scripts/build/compose.sh."
    echo "const _mangayomiBaseVersion = '$BASE_VERSION';"
  } >> "$COMPAT_FILE"
fi
if ! grep -q "^const _mangayomiBaseVersion = '$BASE_VERSION';\$" "$COMPAT_FILE" \
  || grep -q "PackageInfo.fromPlatform" "$COMPAT_FILE" \
  || [ "$(grep -c 'compareVersions(_mangayomiBaseVersion,\|compareVersions(info.version,' "$COMPAT_FILE")" -lt 2 ]; then
  echo "error: the extension compatibility patch no longer applies to fetch_sources_list.dart" >&2
  exit 1
fi
echo "extension compatibility version: $BASE_VERSION"

echo "composed: $OUT"