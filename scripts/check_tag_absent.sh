#!/usr/bin/env bash
# Fail if an immutable GHCR tag already exists. Never overwrite tags.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/check_tag_absent.sh <tag> [image]

Exits non-zero if <image>:<tag> already exists in GHCR.
Default image: ghcr.io/mrjoshuap-hq/ffmpeg-static
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 1; }

need_cmd curl
need_cmd jq

load_pin

TAG="$1"
IMAGE="${2:-$IMAGE_NAME}"

[[ "$TAG" != *latest* ]] || die "refusing to check floating tag: $TAG"

STATUS="$(ghcr_manifest_status "$IMAGE" "$TAG")"
case "$STATUS" in
  200)
    die "immutable tag already exists and will not be overwritten: ${IMAGE}:${TAG}"
    ;;
  404)
    printf 'tag absent: %s:%s\n' "$IMAGE" "$TAG"
    ;;
  *)
    die "unable to determine whether ${IMAGE}:${TAG} exists (HTTP ${STATUS})"
    ;;
esac
