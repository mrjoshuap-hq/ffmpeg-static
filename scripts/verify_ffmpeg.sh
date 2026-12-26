#!/usr/bin/env bash
# Verify a self-built FFmpeg binary: GPLv3, no nonfree/fdk-aac, CPU smoke encode.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/verify_ffmpeg.sh <linux/amd64|linux/arm64|darwin/arm64> [binary-dir]

Checks:
  - ffmpeg -L reports GPL version 3
  - ffmpeg -buildconf contains neither --enable-nonfree nor --enable-libfdk-aac
  - linux/*: ffmpeg, ffprobe, and qt-faststart have no DT_NEEDED shared library outside the base system set
  - linux/*: required GLIBC_ symbol versions are <= MAX_GLIBC_VERSION (default 2.39)
  - darwin/arm64: otool/lipo/vtool/codesign guards, VideoToolbox/AudioToolbox, no Homebrew dylibs
  - qt-faststart is present, executable, and prints usage with no arguments (exit 0)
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
QTFASTSTART="${BINDIR}/qt-faststart"

validate_selfbuild_platform "$PLATFORM"
[[ -x "$FFMPEG" ]] || die "missing executable: $FFMPEG"
[[ -x "$FFPROBE" ]] || die "missing executable: $FFPROBE"
[[ -x "$QTFASTSTART" ]] || die "missing executable: $QTFASTSTART"

# Fail closed if ffmpeg, ffprobe, or qt-faststart depends on a shared library
# outside the base system set. A static FFmpeg must not pick up libraries such
# as librockchip_mpp.so.1 or libva.so.2.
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

# Compare dotted glibc versions numerically so 2.9 < 2.39 and 2.38 <= 2.39.
glibc_version_gt() {
  local left="$1"
  local right="$2"
  local -a left_parts=()
  local -a right_parts=()
  local i max_parts left_part right_part

  IFS=. read -r -a left_parts <<< "$left"
  IFS=. read -r -a right_parts <<< "$right"
  max_parts=${#left_parts[@]}
  if ((${#right_parts[@]} > max_parts)); then
    max_parts=${#right_parts[@]}
  fi

  for ((i = 0; i < max_parts; i++)); do
    left_part="${left_parts[i]:-0}"
    right_part="${right_parts[i]:-0}"
    [[ "$left_part" =~ ^[0-9]+$ ]] || die "invalid glibc version component in '$left'"
    [[ "$right_part" =~ ^[0-9]+$ ]] || die "invalid glibc version component in '$right'"
    if ((10#$left_part > 10#$right_part)); then
      return 0
    fi
    if ((10#$left_part < 10#$right_part)); then
      return 1
    fi
  done
  return 1
}

check_max_glibc() {
  local bin="$1"
  local ceiling="$2"
  local info versions version max_seen=""
  local -a too_new=()

  info="$(readelf --version-info "$bin")" || die "readelf --version-info failed for $bin"
  versions="$(printf '%s\n' "$info" | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' | sed 's/^GLIBC_//' | sort -u || true)"

  while IFS= read -r version; do
    [[ -n "$version" ]] || continue
    if [[ -z "$max_seen" ]] || glibc_version_gt "$version" "$max_seen"; then
      max_seen="$version"
    fi
    if glibc_version_gt "$version" "$ceiling"; then
      too_new+=("$version")
    fi
  done <<< "$versions"

  if ((${#too_new[@]} > 0)); then
    die "$bin requires GLIBC versions newer than MAX_GLIBC_VERSION=${ceiling}: ${too_new[*]}"
  fi
  printf '%s max GLIBC_%s (ceiling %s)\n' "$bin" "${max_seen:-none}" "$ceiling"
}

is_allowed_darwin_link() {
  local lib="$1"
  case "$lib" in
    /usr/lib/libSystem.B.dylib|/usr/lib/libc++.1.dylib|/usr/lib/libobjc.A.dylib|/usr/lib/libz.1.dylib|/usr/lib/libxml2.2.dylib)
      return 0
      ;;
    /usr/lib/libiconv*.dylib)
      return 0
      ;;
    /System/Library/Frameworks/*.framework/*|/System/Library/PrivateFrameworks/*.framework/*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

is_system_darwin_rpath() {
  local path="$1"
  case "$path" in
    /usr/lib|/usr/lib/*|/System/Library|/System/Library/*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

check_darwin_otool_links() {
  local bin="$1"
  local line lib
  local -a bad=()
  local listing

  listing="$(otool -L "$bin")" || die "otool -L failed for $bin"
  printf '%s\n' "$listing"

  while IFS= read -r line; do
    [[ "$line" == *$'\t'* || "$line" == " "* ]] || continue
    lib="$(printf '%s\n' "$line" | awk '{ print $1 }')"
    [[ -n "$lib" ]] || continue
    case "$lib" in
      /opt/homebrew*|/usr/local*|@rpath*|@loader_path*|@executable_path*)
        bad+=("$lib")
        continue
        ;;
    esac
    if ! is_allowed_darwin_link "$lib"; then
      bad+=("$lib")
    fi
  done <<< "$listing"

  if ((${#bad[@]} > 0)); then
    die "$bin links libraries outside the Apple system allowlist: ${bad[*]}"
  fi
}

check_darwin_rpaths() {
  local bin="$1"
  local listing path
  local -a bad=()

  listing="$(otool -l "$bin")" || die "otool -l failed for $bin"
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    case "$path" in
      /opt/homebrew*|/usr/local*|@rpath*|@loader_path*|@executable_path*)
        bad+=("$path")
        continue
        ;;
    esac
    if ! is_system_darwin_rpath "$path"; then
      bad+=("$path")
    fi
  done < <(printf '%s\n' "$listing" | awk '
    $1 == "cmd" && $2 == "LC_RPATH" { in_rpath=1; next }
    in_rpath && $1 == "path" { print $2; in_rpath=0 }
  ')

  if ((${#bad[@]} > 0)); then
    die "$bin has LC_RPATH entries outside system paths: ${bad[*]}"
  fi
}

check_darwin_arch_and_minos() {
  local bin="$1"
  local archs minos expected
  expected="${MACOSX_DEPLOYMENT_TARGET:-13.0}"

  archs="$(lipo -archs "$bin")" || die "lipo -archs failed for $bin"
  [[ "$archs" == "arm64" ]] || die "$bin lipo -archs reported '$archs', expected arm64"

  minos=""
  if command -v vtool >/dev/null 2>&1; then
    minos="$(vtool -show-build "$bin" | awk '/minos/ { print $2; exit }')"
  fi
  if [[ -z "$minos" ]]; then
    minos="$(otool -l "$bin" | awk '/minos/ { print $2; exit }')"
  fi
  [[ -n "$minos" ]] || die "$bin is missing a minos deployment target"
  [[ "$minos" == "$expected" ]] || die "$bin minos is $minos, expected $expected"
  printf '%s arch=%s minos=%s\n' "$bin" "$archs" "$minos"
}

if [[ "$PLATFORM" == linux/* ]]; then
  need_cmd readelf
  MAX_GLIBC_VERSION="${MAX_GLIBC_VERSION:-2.39}"
  [[ "$MAX_GLIBC_VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]] \
    || die "MAX_GLIBC_VERSION must be a dotted version such as 2.39, got: $MAX_GLIBC_VERSION"
  check_dt_needed "$FFMPEG"
  check_dt_needed "$FFPROBE"
  check_dt_needed "$QTFASTSTART"
  check_max_glibc "$FFMPEG" "$MAX_GLIBC_VERSION"
  check_max_glibc "$FFPROBE" "$MAX_GLIBC_VERSION"
  check_max_glibc "$QTFASTSTART" "$MAX_GLIBC_VERSION"
elif [[ "$PLATFORM" == "darwin/arm64" ]]; then
  need_cmd otool
  need_cmd lipo
  need_cmd codesign
  check_darwin_otool_links "$FFMPEG"
  check_darwin_otool_links "$FFPROBE"
  check_darwin_otool_links "$QTFASTSTART"
  check_darwin_rpaths "$FFMPEG"
  check_darwin_rpaths "$FFPROBE"
  check_darwin_rpaths "$QTFASTSTART"
  check_darwin_arch_and_minos "$FFMPEG"
  check_darwin_arch_and_minos "$FFPROBE"
  check_darwin_arch_and_minos "$QTFASTSTART"
  codesign --verify --verbose "$FFMPEG" "$FFPROBE" "$QTFASTSTART"
else
  die "unsupported platform '$PLATFORM'"
fi

# FFmpeg 8.1.4 qt-faststart prints usage and returns 0 when argc != 3.
# Capture the status so a usage invocation cannot trip set -e.
QT_USAGE_STATUS=0
QT_USAGE_OUTPUT="$("$QTFASTSTART" 2>&1)" || QT_USAGE_STATUS=$?
printf '%s\n' "$QT_USAGE_OUTPUT"
[[ "$QT_USAGE_STATUS" -eq 0 ]] \
  || die "qt-faststart with no args exited ${QT_USAGE_STATUS}, expected 0"
printf '%s\n' "$QT_USAGE_OUTPUT" | grep -q 'Usage: qt-faststart' \
  || die "qt-faststart with no args did not print usage"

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

if [[ "$PLATFORM" == "darwin/arm64" ]]; then
  printf '%s\n' "$BUILDCONF" | grep -q -- '--enable-videotoolbox' \
    || die "ffmpeg -buildconf is missing --enable-videotoolbox"
  printf '%s\n' "$BUILDCONF" | grep -q -- '--enable-audiotoolbox' \
    || die "ffmpeg -buildconf is missing --enable-audiotoolbox"
  for forbidden in vaapi nvenc rkmpp nonfree libfdk-aac; do
    if printf '%s\n' "$BUILDCONF" | grep -q -- "$forbidden"; then
      die "ffmpeg -buildconf contains forbidden darwin token: $forbidden"
    fi
  done

  ENCODERS="$("$FFMPEG" -hide_banner -encoders)"
  printf '%s\n' "$ENCODERS" | grep -q 'h264_videotoolbox' \
    || die "ffmpeg -encoders is missing h264_videotoolbox"
  printf '%s\n' "$ENCODERS" | grep -q 'hevc_videotoolbox' \
    || die "ffmpeg -encoders is missing hevc_videotoolbox"
  HWACCELS="$("$FFMPEG" -hide_banner -hwaccels)"
  printf '%s\n' "$HWACCELS"
  printf '%s\n' "$HWACCELS" | grep -q 'videotoolbox' \
    || die "ffmpeg -hwaccels is missing videotoolbox"
fi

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
