#!/usr/bin/env bash
# post_build.sh - finish a bundle that Flutter leaves unusable on its own.
#
# Usage: post_build.sh <platform> <debug|profile|release>
#
# Linux: media_kit links libmpv.so.2, but a raw Flutter bundle ships only
# Flutter's own libraries. On a host without mpv - and in the Flatpak runtime -
# the app dies at launch with "libmpv.so.2: cannot open shared object file".
# Copy libmpv and its shared-library closure into bundle/lib so the tar and the
# Flatpak built from it are self-contained.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLATFORM="${1:-linux}"
MODE="${2:-release}"

[ "$PLATFORM" = "linux" ] || exit 0
[ "$MODE" = "release" ] || exit 0

bundle="$ROOT/.build/app/build/linux/x64/release/bundle"
libdir="$bundle/lib"
mpv="$(ldconfig -p | awk '/libmpv\.so\.2 /{print $NF; exit}')"
if [ -z "$mpv" ]; then
  echo "error: libmpv.so.2 not found on the build host (install libmpv-dev)" >&2
  exit 1
fi
mkdir -p "$libdir"

# The exclusion set is the Flatpak runtime itself: $FLATPAK_RUNTIME_LIBS names a
# file of the sonames the runtime provides (the Linux CI job generates it from
# the actual runtime), and anything listed there is left to the runtime. That is
# authoritative and needs no hand-maintained list - bundling a library the
# runtime also has shadows the runtime's copy (the host's glib 2.80 broke the
# runtime's libgstreamer with "undefined symbol: g_sort_array"), while omitting
# one it lacks leaves the app with no provider (libjpeg.so.8, libXpresent.so.1).
# Without the file, fall back to the curated desktop list.
runtime_libs="${FLATPAK_RUNTIME_LIBS:-}"
copied=()
copy_closure() {
  local lib="$1" base dep
  base="$(basename "$lib")"
  if [ -e "$libdir/$base" ]; then return 0; fi
  case "$base" in
    libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|libnsl.so*|libgcc_s.so*|libstdc++.so*|ld-linux*) return 0 ;;
  esac
  if [ -n "$runtime_libs" ] && [ -f "$runtime_libs" ]; then
    if grep -qxF "$base" "$runtime_libs"; then return 0; fi
  else
    case "$base" in
      libglib-2.0*|libgobject-2.0*|libgio-2.0*|libgmodule-2.0*|libgthread-2.0*) return 0 ;;
      libgst*|libgtk*|libgdk*|libpango*|libcairo*|libatk*|libgraphene*) return 0 ;;
      libharfbuzz*|libfontconfig*|libfreetype*|libfribidi*|libexpat*) return 0 ;;
      libwayland*|libX*|libxcb*|libxkbcommon*|libgbm*|libdrm*|libepoxy*|libEGL*|libGL*|libvulkan*|libva*|libvdpau*) return 0 ;;
      libpulse*|libasound*|libpipewire*|libsndfile*) return 0 ;;
      libdbus-1*|libsystemd*|libselinux*|libmount*|libblkid*|libuuid*) return 0 ;;
      libffi*|libpcre*|libgcrypt*|libgpg-error*|libcrypto*|libssl*|libcurl*|libnghttp2*) return 0 ;;
      libsqlite3*|libxml2*|libicu*|liborc*|libgudev*|libudev*) return 0 ;;
    esac
  fi
  cp -L "$lib" "$libdir/$base"
  copied+=("$libdir/$base")
  while read -r dep; do
    case "$dep" in /*) copy_closure "$dep" ;; esac
  done < <(ldd "$lib" 2>/dev/null | awk '/=> \//{print $3}')
  return 0
}
copy_closure "$mpv"

# libavif is dlopen()ed by the native image decoder, so it is not in libmpv's
# closure; copy it explicitly so AVIF decoding works in the bundle.
avif="$(ldconfig -p | awk '/libavif\.so\.16 /{print $NF; exit}')"
[ -n "$avif" ] && copy_closure "$avif"

# Point each bundled library at its own directory so its dependencies resolve
# inside bundle/lib; the executable already carries $ORIGIN/lib and finds libmpv
# directly. Nothing outside the media stack is shadowed, so the Flatpak runtime
# keeps its own glib/GTK/gstreamer.
for f in "${copied[@]}"; do
  patchelf --set-rpath '$ORIGIN' "$f"
done

# Flutter plugins can be installed with a build-tree rpath (media_kit's video
# plugin points at the CI workspace), and an object's own RUNPATH is used instead
# of the executable's rpath. Repoint any such stale rpath at the bundle's own lib
# dir, or the plugin never finds the bundled libmpv.
for f in "$libdir"/*.so*; do
  rp="$(patchelf --print-rpath "$f" 2>/dev/null || true)"
  case "$rp" in
    *"$ROOT/.build/app"*) patchelf --set-rpath '$ORIGIN' "$f" ;;
  esac
done
echo "--- bundled media libs:"
ls "$libdir" | grep -E '^lib(mpv|av|sw|ass|placebo|uchardet|luajit)' || true
