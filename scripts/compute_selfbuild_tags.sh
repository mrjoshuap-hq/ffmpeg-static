#!/usr/bin/env bash
# Print the immutable self-build image name and tags for one architecture.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/compute_selfbuild_tags.sh <linux/amd64|linux/arm64|darwin/arm64> <dev:true|false> [run_id]

Prints:
  IMAGE_NAME=...
  BINARY_TAG=...
  SOURCE_TAG=...
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 2 && $# -le 3 ]] || { usage >&2; exit 1; }

load_ffmpeg_pin

PLATFORM="$1"
DEV="$2"
RUN_ID="${3:-}"

validate_selfbuild_platform "$PLATFORM"
[[ "$DEV" == "true" || "$DEV" == "false" ]] || die "dev must be true or false"

IMAGE="$(selfbuild_image_name "$DEV")"
TAG="$(selfbuild_platform_tag "$PLATFORM" "$DEV" "$RUN_ID")"

printf 'IMAGE_NAME=%s\n' "$IMAGE"
printf 'BINARY_TAG=%s\n' "$TAG"
printf 'SOURCE_TAG=%s-source\n' "$TAG"
