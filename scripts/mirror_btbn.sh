#!/usr/bin/env bash
# Download the pinned dated BtbN GPL tarball, verify it, and stage a binary image payload.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/mirror_btbn.sh <linux/amd64|linux/arm64> [output-dir]

Downloads the dated BtbN asset from pins/btbn-mirror.pin, verifies SHA-256,
checks that the binary is GPL version 3 and not nonfree, and stages:
  ffmpeg, ffprobe, ffplay (if present), SHA256SUMS, BUILDINFO.json, LICENSE, NOTICE
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 1; }

PLATFORM="$1"
OUTDIR="${2:-${ROOT}/dist/${PLATFORM//\//-}/binary}"

need_cmd curl
need_cmd tar
need_cmd sha256sum
need_cmd python3
need_cmd find
need_cmd uname
need_cmd install

load_pin

ASSET="$(platform_asset "$PLATFORM")"
SHA256="$(platform_sha256 "$PLATFORM")"
TAG="$(platform_tag "$PLATFORM")"
URL="${RELEASE_BASE_URL}/${ASSET}"

WORKDIR="${WORKDIR:-$(mktemp -d)}"
cleanup() {
  if [[ "${KEEP_WORKDIR:-0}" != "1" && "$WORKDIR" == /tmp/* ]]; then
    rm -rf "$WORKDIR"
  fi
}
trap cleanup EXIT

mkdir -p "$WORKDIR" "$OUTDIR"
ARCHIVE="${WORKDIR}/${ASSET}"

printf 'Downloading %s\n' "$URL"
curl -fL --retry 4 --retry-delay 4 --retry-all-errors -o "$ARCHIVE" "$URL"

printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c

EXTRACT="${WORKDIR}/extract"
mkdir -p "$EXTRACT"
tar -xJf "$ARCHIVE" -C "$EXTRACT"

FFMPEG_BIN="$(find "$EXTRACT" -type f -path '*/bin/ffmpeg' -print -quit)"
FFPROBE_BIN="$(find "$EXTRACT" -type f -path '*/bin/ffprobe' -print -quit)"
FFPLAY_BIN="$(find "$EXTRACT" -type f -path '*/bin/ffplay' -print -quit)"

[[ -n "$FFMPEG_BIN" && -x "$FFMPEG_BIN" ]] || die "extracted archive is missing bin/ffmpeg"
[[ -n "$FFPROBE_BIN" && -x "$FFPROBE_BIN" ]] || die "extracted archive is missing bin/ffprobe"

run_target() {
  local bin="$1"
  shift
  local host_arch target_arch qemu=""
  host_arch="$(uname -m)"
  case "$PLATFORM" in
    linux/amd64) target_arch="x86_64" ;;
    linux/arm64) target_arch="aarch64" ;;
  esac

  if [[ "$host_arch" == "$target_arch" ]]; then
    "$bin" "$@"
    return
  fi

  local sysroot=""
  case "$target_arch" in
    aarch64)
      qemu="$(command -v qemu-aarch64-static || command -v qemu-aarch64 || true)"
      [[ -d /usr/aarch64-linux-gnu ]] && sysroot="/usr/aarch64-linux-gnu"
      ;;
    x86_64)
      qemu="$(command -v qemu-x86_64-static || command -v qemu-x86_64 || true)"
      [[ -d /usr/x86_64-linux-gnu ]] && sysroot="/usr/x86_64-linux-gnu"
      ;;
  esac
  [[ -n "$qemu" ]] || die "cannot execute $target_arch binary on $host_arch; install qemu-user-static"
  if [[ -n "$sysroot" ]]; then
    "$qemu" -L "$sysroot" "$bin" "$@"
  else
    "$qemu" "$bin" "$@"
  fi
}

LICENSE_TEXT="$(run_target "$FFMPEG_BIN" -L)"
printf '%s\n' "$LICENSE_TEXT"
printf '%s\n' "$LICENSE_TEXT" | grep -q 'version 3 of the License' \
  || die "ffmpeg -L did not report GPL version 3"

BUILDCONF="$(run_target "$FFMPEG_BIN" -hide_banner -buildconf)"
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

VERSION_TEXT="$(run_target "$FFMPEG_BIN" -version)"
VERSION_LINE="$(printf '%s\n' "$VERSION_TEXT" | awk 'NR==1 {print; exit}')"
printf '%s\n' "$VERSION_LINE" | grep -q "$BUILD_ID" \
  || die "ffmpeg version does not contain pinned BUILD_ID $BUILD_ID"

CONFIGURE_LINE="$(printf '%s\n' "$VERSION_TEXT" | awk '
  /^[[:space:]]*configuration:/ {
    sub(/^[[:space:]]*configuration:[[:space:]]*/, "")
    if (length($0) > 0) { print; exit }
  }
')"
if [[ -z "$CONFIGURE_LINE" ]]; then
  CONFIGURE_LINE="$(printf '%s\n' "$BUILDCONF" | awk '
    /^[[:space:]]*--/ {
      line=$0
      sub(/^[[:space:]]+/, "", line)
      conf = conf (conf ? " " : "") line
    }
    END { if (conf) print conf }
  ')"
fi
[[ -n "$CONFIGURE_LINE" ]] || die "unable to extract configure line"

find "$OUTDIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
install -m 0755 "$FFMPEG_BIN" "${OUTDIR}/ffmpeg"
install -m 0755 "$FFPROBE_BIN" "${OUTDIR}/ffprobe"
if [[ -n "$FFPLAY_BIN" && -x "$FFPLAY_BIN" ]]; then
  install -m 0755 "$FFPLAY_BIN" "${OUTDIR}/ffplay"
fi
install -m 0644 "${ROOT}/LICENSE" "${OUTDIR}/LICENSE"
install -m 0644 "${ROOT}/NOTICE" "${OUTDIR}/NOTICE"

export BTBN_REPO BTBN_COMMIT RELEASE_TAG BUILD_ID FFMPEG_COMMIT
export PLATFORM ASSET URL SHA256 TAG CONFIGURE_LINE VERSION_LINE
python3 - "$OUTDIR/BUILDINFO.json" <<'PY'
import json, os, sys
out = sys.argv[1]
info = {
    "source": "BtbN FFmpeg-Builds",
    "btbn_repo": os.environ["BTBN_REPO"],
    "btbn_commit": os.environ["BTBN_COMMIT"],
    "release_tag": os.environ["RELEASE_TAG"],
    "build_id": os.environ["BUILD_ID"],
    "ffmpeg_commit": os.environ["FFMPEG_COMMIT"],
    "platform": os.environ["PLATFORM"],
    "asset": os.environ["ASSET"],
    "asset_url": os.environ["URL"],
    "asset_sha256": os.environ["SHA256"],
    "image_tag": os.environ["TAG"],
    "configure": os.environ["CONFIGURE_LINE"],
    "ffmpeg_version_line": os.environ["VERSION_LINE"],
}
with open(out, "w", encoding="utf-8") as fh:
    json.dump(info, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY

(
  cd "$OUTDIR"
  # Hash every staged payload file except SHA256SUMS itself.
  mapfile -t payload_files < <(find . -type f ! -name SHA256SUMS -printf '%P\n' | sort)
  sha256sum "${payload_files[@]}" > SHA256SUMS
)

printf 'Staged binary payload for %s (%s) in %s\n' "$PLATFORM" "$TAG" "$OUTDIR"
ls -l "$OUTDIR"
