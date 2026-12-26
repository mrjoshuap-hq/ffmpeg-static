#!/usr/bin/env bash
# Verify a self-built FFmpeg binary: GPLv3, no nonfree/fdk-aac, CPU smoke encode.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/verify_ffmpeg.sh <linux/amd64|linux/arm64> [binary-dir]

Checks:
  - ffmpeg -L reports GPL version 3
  - ffmpeg -buildconf contains neither --enable-nonfree nor --enable-libfdk-aac
  - ffmpeg and ffprobe have no DT_NEEDED shared library outside the base system set
  - a short CPU smoke encode/probe: testsrc -> H.264/AAC MP4 + ffprobe
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 1; }

PLATFORM="$1"
BINDIR="${2:-${ROOT}/dist/${PLATFORM//\//-}/binary}"
FFMPEG="${BINDIR}/ffmpeg"
FFPROBE="${BINDIR}/ffprobe"

[[ -x "$FFMPEG" ]] || die "missing executable: $FFMPEG"
[[ -x "$FFPROBE" ]] || die "missing executable: $FFPROBE"

need_cmd readelf

# Fail closed if ffmpeg or ffprobe depends on a shared library outside the
# base system set. A static FFmpeg must not pick up libraries such as
# librockchip_mpp.so.1 or libva.so.2.
is_allowed_needed() {
  local lib="$1"
  case "$lib" in
    libc.so.*|libm.so.*|libmvec.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libgcc_s.so.*|libstdc++.so.*|ld-linux-*.so.*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

check_dt_needed() {
  local bin="$1"
  local dyn needed lib
  local -a bad=()

  dyn="$(readelf -d "$bin")" || die "readelf -d failed for $bin"
  needed="$(printf '%s\n' "$dyn" | awk '/\(NEEDED\)/ { gsub(/[][]/, "", $NF); print $NF }')"

  while IFS= read -r lib; do
    [[ -n "$lib" ]] || continue
    if ! is_allowed_needed "$lib"; then
      bad+=("$lib")
    fi
  done <<< "$needed"

  if ((${#bad[@]} > 0)); then
    die "$bin has unexpected DT_NEEDED shared libraries: ${bad[*]}"
  fi
  printf '%s DT_NEEDED: %s\n' "$bin" "$(printf '%s' "${needed:-<none>}" | tr '\n' ' ')"
}

check_dt_needed "$FFMPEG"
check_dt_needed "$FFPROBE"

LICENSE_TEXT="$("$FFMPEG" -L)"
printf '%s\n' "$LICENSE_TEXT"
printf '%s\n' "$LICENSE_TEXT" | grep -q 'version 3 of the License' \
  || die "ffmpeg -L did not report GPL version 3"

BUILDCONF="$("$FFMPEG" -hide_banner -buildconf)"
printf '%s\n' "$BUILDCONF"
if printf '%s\n' "$BUILDCONF" | grep -q -- '--enable-nonfree'; then
  die "ffmpeg -buildconf contains --enable-nonfree"
fi
if printf '%s\n' "$BUILDCONF" | grep -q -- '--enable-libfdk-aac'; then
  die "ffmpeg -buildconf contains --enable-libfdk-aac"
fi
printf '%s\n' "$BUILDCONF" | grep -q -- '--enable-gpl' \
  || die "ffmpeg -buildconf is missing --enable-gpl"
printf '%s\n' "$BUILDCONF" | grep -q -- '--enable-version3' \
  || die "ffmpeg -buildconf is missing --enable-version3"

WORKDIR="$(mktemp -d)"
cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

SMOKE="${WORKDIR}/smoke.mp4"
"$FFMPEG" -hide_banner -y \
  -f lavfi -i "testsrc=duration=1:size=320x240:rate=25" \
  -f lavfi -i "sine=frequency=1000:duration=1" \
  -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest \
  "$SMOKE"

PROBE="$("$FFPROBE" -hide_banner -show_streams -show_format "$SMOKE")"
printf '%s\n' "$PROBE"
printf '%s\n' "$PROBE" | grep -q 'codec_name=h264' || die "smoke MP4 is missing H.264 video"
printf '%s\n' "$PROBE" | grep -q 'codec_name=aac' || die "smoke MP4 is missing AAC audio"

printf 'Verified %s binaries in %s\n' "$PLATFORM" "$BINDIR"
