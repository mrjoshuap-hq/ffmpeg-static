#!/usr/bin/env bash
# Dry-run report of unpaired GHCR tags. Never deletes anything.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/check_pairs.sh [image]

Dry-run report only. Lists:
  - binary tags whose <tag>-source pair is missing
  - <tag>-source tags whose binary pair is missing

This script never deletes, retags, or otherwise mutates GHCR.
Default image: ghcr.io/mrjoshuap-hq/ffmpeg-static
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -le 1 ]] || { usage >&2; exit 1; }

need_cmd curl
need_cmd jq

load_pin

IMAGE="${1:-$IMAGE_NAME}"

# Safety: this script is report-only. Refuse flags that look like mutation.
for arg in "$@"; do
  case "$arg" in
    --delete|--prune|--gc|--force)
      die "check_pairs.sh is dry-run only and will not delete anything"
      ;;
  esac
done

mapfile -t TAGS < <(ghcr_list_tags "$IMAGE" | sort -u)

printf 'Dry-run pair report for %s\n' "$IMAGE"
printf 'This report never deletes anything.\n'

if [[ ${#TAGS[@]} -eq 0 ]]; then
  printf 'No tags found.\n'
  exit 0
fi

declare -A PRESENT=()
for tag in "${TAGS[@]}"; do
  [[ -n "$tag" ]] || continue
  PRESENT["$tag"]=1
done

missing_source=0
missing_binary=0

printf '\nBinary tags missing their -source pair:\n'
for tag in "${TAGS[@]}"; do
  [[ "$tag" == *-source ]] && continue
  if [[ -z "${PRESENT[${tag}-source]-}" ]]; then
    printf '  %s (missing %s-source)\n' "$tag" "$tag"
    missing_source=1
  fi
done
if [[ "$missing_source" -eq 0 ]]; then
  printf '  none\n'
fi

printf '\nSource tags missing their binary pair:\n'
for tag in "${TAGS[@]}"; do
  [[ "$tag" == *-source ]] || continue
  binary="${tag%-source}"
  if [[ -z "${PRESENT[$binary]-}" ]]; then
    printf '  %s (missing %s)\n' "$tag" "$binary"
    missing_binary=1
  fi
done
if [[ "$missing_binary" -eq 0 ]]; then
  printf '  none\n'
fi

printf '\nTags inspected: %s\n' "${#TAGS[@]}"
exit 0
