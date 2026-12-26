#!/usr/bin/env bash
# Assemble a draft GitHub Release from production cross-OS tarballs.
# Never publishes a release, never clobbers assets, and never moves a git tag.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/create_release_draft.sh --tarball-dir DIR --commit SHA --run-url URL [options]

Verifies the six production tarballs for linux/amd64, linux/arm64, and
darwin/arm64, writes release-level SHA256SUMS, records immutable GHCR
digests for the four Linux tags, and creates or updates a draft GitHub
Release named ffmpeg-<version>-build<N>.

Options:
  --tarball-dir DIR   Directory containing the downloaded *.tar.gz artifacts
  --commit SHA        Commit the git tag must point to
  --run-url URL       Workflow run URL written into the release notes
  --notes-file FILE   Write rendered notes here (default: <tarball-dir>/RELEASE_NOTES.md)
  --remote NAME       Git remote used for tag lookup and push (default: origin)
  --dry-run           Verify artifacts, digests, and notes; do not create tags or releases
  --help              Show this help

This script never publishes a release, never uses --clobber, and never
deletes, retags, or force-pushes a git tag, release asset, or GHCR tag.
EOF
}

TARBALL_DIR=""
COMMIT=""
RUN_URL=""
NOTES_FILE=""
REMOTE="origin"
DRY_RUN="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --tarball-dir)
      [[ $# -ge 2 ]] || die "--tarball-dir requires a directory"
      TARBALL_DIR="$2"
      shift 2
      ;;
    --commit)
      [[ $# -ge 2 ]] || die "--commit requires a SHA"
      COMMIT="$2"
      shift 2
      ;;
    --run-url)
      [[ $# -ge 2 ]] || die "--run-url requires a URL"
      RUN_URL="$2"
      shift 2
      ;;
    --notes-file)
      [[ $# -ge 2 ]] || die "--notes-file requires a path"
      NOTES_FILE="$2"
      shift 2
      ;;
    --remote)
      [[ $# -ge 2 ]] || die "--remote requires a remote name"
      REMOTE="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    --clobber|--force|--delete|--publish|--latest)
      die "refusing mutation flag: $1"
      ;;
    *)
      usage >&2
      die "unknown argument: $1"
      ;;
  esac
done

[[ -n "$TARBALL_DIR" && -n "$COMMIT" && -n "$RUN_URL" ]] || { usage >&2; exit 1; }

need_cmd sha256sum
need_cmd find
need_cmd git
need_cmd jq
need_cmd curl

load_ffmpeg_pin

[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "commit must be a full 40-character SHA, got: $COMMIT"
[[ "$RUN_URL" == https://* ]] || die "run URL must be an https URL"
[[ -d "$TARBALL_DIR" ]] || die "tarball directory not found: $TARBALL_DIR"

RELEASE_TAG="$(selfbuild_release_tag)"
[[ "$RELEASE_TAG" != *latest* ]] || die "refusing floating release tag: $RELEASE_TAG"
IMAGE="$IMAGE_NAME"

if [[ -z "$NOTES_FILE" ]]; then
  NOTES_FILE="${TARBALL_DIR}/RELEASE_NOTES.md"
fi

STAGE_DIR="$(mktemp -d)"
DOWNLOAD_DIR=""
cleanup() {
  rm -rf "$STAGE_DIR"
  if [[ -n "$DOWNLOAD_DIR" ]]; then
    rm -rf "$DOWNLOAD_DIR"
  fi
}
trap cleanup EXIT

PLATFORMS=(linux/amd64 linux/arm64 darwin/arm64)
LINUX_PLATFORMS=(linux/amd64 linux/arm64)

declare -a EXPECTED_TARBALLS=()
declare -a LINUX_TAGS=()

for platform in "${PLATFORMS[@]}"; do
  binary_tag="$(selfbuild_platform_tag "$platform" "false")"
  EXPECTED_TARBALLS+=("${binary_tag}.tar.gz" "${binary_tag}-source.tar.gz")
done

for platform in "${LINUX_PLATFORMS[@]}"; do
  binary_tag="$(selfbuild_platform_tag "$platform" "false")"
  LINUX_TAGS+=("$binary_tag" "${binary_tag}-source")
done

locate_tarball() {
  local name="$1"
  local matches=()
  if [[ -f "${TARBALL_DIR}/${name}" ]]; then
    printf '%s\n' "${TARBALL_DIR}/${name}"
    return 0
  fi
  mapfile -t matches < <(find "$TARBALL_DIR" -type f -name "$name" | LC_ALL=C sort)
  if [[ ${#matches[@]} -eq 1 ]]; then
    printf '%s\n' "${matches[0]}"
    return 0
  fi
  if [[ ${#matches[@]} -eq 0 ]]; then
    die "missing expected tarball: $name"
  fi
  die "multiple copies of expected tarball ${name} under ${TARBALL_DIR}"
}

for name in "${EXPECTED_TARBALLS[@]}"; do
  src="$(locate_tarball "$name")"
  cp "$src" "${STAGE_DIR}/${name}"
done

mapfile -t FOUND_TARBALLS < <(find "$TARBALL_DIR" -type f -name '*.tar.gz' -printf '%f\n' | LC_ALL=C sort -u)
for found in "${FOUND_TARBALLS[@]}"; do
  expected=0
  for name in "${EXPECTED_TARBALLS[@]}"; do
    if [[ "$found" == "$name" ]]; then
      expected=1
      break
    fi
  done
  [[ "$expected" -eq 1 ]] || die "unexpected tarball in ${TARBALL_DIR}: $found"
done

(
  cd "$STAGE_DIR"
  # Sort by filename so the release-level checksum file is stable.
  sha256sum -- "${EXPECTED_TARBALLS[@]}" | LC_ALL=C sort -k2 > SHA256SUMS
)

[[ "$(wc -l < "${STAGE_DIR}/SHA256SUMS")" -eq 6 ]] \
  || die "SHA256SUMS must cover exactly 6 tarballs"

declare -A GHCR_DIGESTS=()
for tag in "${LINUX_TAGS[@]}"; do
  digest="$(ghcr_manifest_digest "$IMAGE" "$tag")"
  GHCR_DIGESTS["$tag"]="$digest"
  printf 'GHCR digest %s:%s %s\n' "$IMAGE" "$tag" "$digest"
done

render_notes() {
  local tag digest name
  cat <<EOF
Static FFmpeg ${FFMPEG_VERSION} (\`build${BUILD_NUMBER}\`) draft release with Linux GHCR images and cross-OS tarballs.

## GHCR Images

Immutable \`sha256:\` digests for the Linux container images:

EOF
  for tag in "${LINUX_TAGS[@]}"; do
    digest="${GHCR_DIGESTS[$tag]}"
    printf -- "- \`%s:%s\`\n  - \`%s\`\n" "$IMAGE" "$tag" "$digest"
  done
  cat <<'EOF'

## Release Tarballs

EOF
  for name in "${EXPECTED_TARBALLS[@]}"; do
    printf -- "- \`%s\`\n" "$name"
  done
  cat <<'EOF'
- `SHA256SUMS`

macOS `darwin/arm64` binaries are not Developer ID signed or notarized. If Gatekeeper quarantines a downloaded file, remove the quarantine attribute:

```bash
xattr -d com.apple.quarantine ffmpeg
xattr -d com.apple.quarantine ffprobe
xattr -d com.apple.quarantine qt-faststart
```

EOF
  cat <<EOF
## Build Run

- Commit: \`${COMMIT}\`
- Workflow run: ${RUN_URL}

_AI disclosure: drafted by an AI agent (Grok Bot) for @mrjoshuap._
EOF
}

render_notes > "$NOTES_FILE"
cp "${STAGE_DIR}/SHA256SUMS" "${TARBALL_DIR}/SHA256SUMS"

printf 'Wrote %s\n' "${TARBALL_DIR}/SHA256SUMS"
printf 'Wrote %s\n' "$NOTES_FILE"

if [[ "$DRY_RUN" == "true" ]]; then
  printf 'Dry-run: not creating git tag %s or a GitHub Release.\n' "$RELEASE_TAG"
  cat "$NOTES_FILE"
  exit 0
fi

need_cmd gh
[[ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ]] || die "GH_TOKEN or GITHUB_TOKEN is required to create a draft release"
export GH_TOKEN="${GH_TOKEN:-$GITHUB_TOKEN}"

remote_tag_commit() {
  local tag="$1"
  local peeled sha
  peeled="$(git ls-remote --tags "$REMOTE" "refs/tags/${tag}^{}" | awk '{print $1}')"
  if [[ -n "$peeled" ]]; then
    printf '%s\n' "$peeled"
    return 0
  fi
  sha="$(git ls-remote --tags "$REMOTE" "refs/tags/${tag}" | awk '{print $1}')"
  printf '%s\n' "$sha"
}

ensure_release_tag() {
  local remote_commit local_commit
  remote_commit="$(remote_tag_commit "$RELEASE_TAG")"
  if [[ -n "$remote_commit" ]]; then
    [[ "$remote_commit" == "$COMMIT" ]] \
      || die "git tag ${RELEASE_TAG} already exists on ${REMOTE} and points to ${remote_commit}, not ${COMMIT}; refusing to move it"
    printf 'git tag %s already points to %s\n' "$RELEASE_TAG" "$COMMIT"
    return 0
  fi

  if git rev-parse -q --verify "refs/tags/${RELEASE_TAG}" >/dev/null; then
    local_commit="$(git rev-parse "${RELEASE_TAG}^{commit}")"
    [[ "$local_commit" == "$COMMIT" ]] \
      || die "local git tag ${RELEASE_TAG} points to ${local_commit}, not ${COMMIT}; refusing to move it"
  else
    git tag "$RELEASE_TAG" "$COMMIT"
  fi

  git push "$REMOTE" "refs/tags/${RELEASE_TAG}"
  remote_commit="$(remote_tag_commit "$RELEASE_TAG")"
  [[ "$remote_commit" == "$COMMIT" ]] \
    || die "git tag ${RELEASE_TAG} on ${REMOTE} points to ${remote_commit:-missing}, not ${COMMIT}"
  printf 'created git tag %s at %s\n' "$RELEASE_TAG" "$COMMIT"
}

ensure_release_tag

ASSET_PATHS=()
for name in "${EXPECTED_TARBALLS[@]}"; do
  ASSET_PATHS+=("${STAGE_DIR}/${name}")
done
ASSET_PATHS+=("${STAGE_DIR}/SHA256SUMS")

release_json=""
if release_json="$(gh release view "$RELEASE_TAG" --json isDraft,assets,tagName 2>/dev/null)"; then
  is_draft="$(jq -r '.isDraft' <<<"$release_json")"
  if [[ "$is_draft" != "true" ]]; then
    die "published release ${RELEASE_TAG} already exists and will not be modified"
  fi
  printf 'draft release %s already exists; uploading missing assets only\n' "$RELEASE_TAG"
else
  gh release create "$RELEASE_TAG" \
    --draft \
    --verify-tag \
    --title "$RELEASE_TAG" \
    --notes-file "$NOTES_FILE" \
    "${ASSET_PATHS[@]}"
  printf 'created draft release %s\n' "$RELEASE_TAG"
  exit 0
fi

declare -A EXISTING_ASSETS=()
while IFS= read -r asset_name; do
  [[ -n "$asset_name" ]] || continue
  EXISTING_ASSETS["$asset_name"]=1
done < <(jq -r '.assets[].name' <<<"$release_json")

local_sha256() {
  sha256sum "$1" | awk '{print $1}'
}

for path in "${ASSET_PATHS[@]}"; do
  name="$(basename "$path")"
  expected_sha="$(local_sha256 "$path")"
  if [[ -n "${EXISTING_ASSETS[$name]-}" ]]; then
    DOWNLOAD_DIR="$(mktemp -d)"
    gh release download "$RELEASE_TAG" --pattern "$name" --dir "$DOWNLOAD_DIR"
    [[ -f "${DOWNLOAD_DIR}/${name}" ]] || die "failed to download existing release asset ${name}"
    existing_sha="$(local_sha256 "${DOWNLOAD_DIR}/${name}")"
    [[ "$existing_sha" == "$expected_sha" ]] \
      || die "release asset ${name} already exists with sha256 ${existing_sha}, expected ${expected_sha}"
    printf 'asset already present with matching sha256: %s\n' "$name"
    rm -rf "$DOWNLOAD_DIR"
    DOWNLOAD_DIR=""
  else
    gh release upload "$RELEASE_TAG" "$path"
    printf 'uploaded missing asset: %s\n' "$name"
  fi
done

printf 'draft release %s is ready\n' "$RELEASE_TAG"
