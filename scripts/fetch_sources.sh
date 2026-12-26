#!/usr/bin/env bash
# Download and verify the pinned FFmpeg tarball and every libs.lock archive.
# Fail closed if any download, checksum, or signature check fails.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/fetch_sources.sh [output-dir]

Downloads the official FFmpeg tarball and every archive in pins/libs.lock,
verifies SHA-256 checksums, and verifies the FFmpeg detached signature
against the pinned release signing key.
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -le 1 ]] || { usage >&2; exit 1; }

need_cmd curl
need_cmd sha256sum
need_cmd gpg

load_ffmpeg_pin
validate_libs_lock

OUTDIR="${1:-${ROOT}/work/sources}"
mkdir -p "$OUTDIR/ffmpeg" "$OUTDIR/libs"

download() {
  local url="$1"
  local dest="$2"
  printf 'Downloading %s\n' "$url"
  curl -fL --connect-timeout 20 --retry 8 --retry-delay 5 --retry-max-time 180 --retry-all-errors -o "$dest" "$url"
}

verify_sha256() {
  local expected="$1"
  local path="$2"
  printf '%s  %s\n' "$expected" "$path" | sha256sum -c
}

FFMPEG_ARCHIVE="${OUTDIR}/ffmpeg/${FFMPEG_TARBALL}"
FFMPEG_SIG="${OUTDIR}/ffmpeg/${FFMPEG_SIG_FILE}"
download "$FFMPEG_URL" "$FFMPEG_ARCHIVE"
download "$FFMPEG_SIG_URL" "$FFMPEG_SIG"
verify_sha256 "$FFMPEG_SHA256" "$FFMPEG_ARCHIVE"

GNUPGHOME="$(mktemp -d)"
export GNUPGHOME
cleanup_gpg() {
  rm -rf "$GNUPGHOME"
}
trap cleanup_gpg EXIT

gpg --batch --import "${ROOT}/${FFMPEG_GPG_KEY_FILE}"
ACTUAL_FPR="$(gpg --batch --with-colons --fingerprint "$FFMPEG_GPG_FINGERPRINT" | awk -F: '/^fpr:/ {print $10; exit}')"
[[ "$ACTUAL_FPR" == "$FFMPEG_GPG_FINGERPRINT" ]] \
  || die "imported FFmpeg key fingerprint mismatch: ${ACTUAL_FPR:-missing}"
gpg --batch --verify "$FFMPEG_SIG" "$FFMPEG_ARCHIVE"

while IFS= read -r line; do
  IFS='|' read -r name version commit url sha filename license arch <<<"$line"
  dest="${OUTDIR}/libs/${filename}"
  download "$url" "$dest"
  verify_sha256 "$sha" "$dest"
done < <(libs_lock_records)

printf 'All pinned sources downloaded and verified in %s\n' "$OUTDIR"
