#!/usr/bin/env bash
# Assemble the corresponding-source bundle for the pinned BtbN build.
# Fail closed: never emit an incomplete source payload.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/make_source_bundle.sh <linux/amd64|linux/arm64> [output-dir]

Attempts to assemble complete corresponding source for the pinned BtbN
GPL build: FFmpeg-Builds scripts at the producing commit, FFmpeg source,
and every bundled library source at the versions BtbN used.

If complete corresponding source cannot be deterministically assembled,
this script exits non-zero and writes no source payload.
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 1; }

PLATFORM="$1"
OUTDIR="${2:-${ROOT}/dist/${PLATFORM//\//-}/source}"

need_cmd curl
need_cmd jq
need_cmd python3

load_pin

TAG="$(platform_tag "$PLATFORM")"
ASSET="$(platform_asset "$PLATFORM")"

# Never leave a partial bundle behind.
if [[ -d "$OUTDIR" ]]; then
  find "$OUTDIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
fi

fail_closed() {
  printf '\nFAIL-CLOSED: complete corresponding source cannot be deterministically assembled.\n' >&2
  printf '%s\n' "$@" >&2
  printf 'No source payload was written to %s.\n' "$OUTDIR" >&2
  printf 'Refusing to publish an incomplete corresponding-source image for %s (%s-source).\n' \
    "$PLATFORM" "$TAG" >&2
  exit 1
}

RELEASE_API="https://api.github.com/repos/${BTBN_REPO}/releases/tags/${RELEASE_TAG}"
printf 'Inspecting BtbN release metadata: %s\n' "$RELEASE_API"

RELEASE_JSON="$(mktemp)"
AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-${GH_TOKEN:-}}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN:-${GH_TOKEN}}")
fi
HTTP_STATUS="$(curl -sS -o "$RELEASE_JSON" -w '%{http_code}' \
  -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  "${AUTH_HEADER[@]}" \
  "$RELEASE_API")"

if [[ "$HTTP_STATUS" != "200" ]]; then
  # BtbN/FFmpeg-Builds currently redirects to FFmpeg-Builds/FFmpeg-Builds.
  RELEASE_API="https://api.github.com/repos/${BTBN_REPO_CANONICAL:-FFmpeg-Builds/FFmpeg-Builds}/releases/tags/${RELEASE_TAG}"
  HTTP_STATUS="$(curl -sS -o "$RELEASE_JSON" -w '%{http_code}' \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "${AUTH_HEADER[@]}" \
    "$RELEASE_API")"
fi

[[ "$HTTP_STATUS" == "200" ]] || fail_closed \
  "Unable to read release metadata for ${RELEASE_TAG} (HTTP ${HTTP_STATUS})."

ASSET_NAMES="$(jq -r '.assets[].name' "$RELEASE_JSON")"
printf 'Release assets:\n%s\n' "$ASSET_NAMES"

if ! grep -qx "$ASSET" <<<"$ASSET_NAMES"; then
  rm -f "$RELEASE_JSON"
  fail_closed "Pinned binary asset ${ASSET} is missing from release ${RELEASE_TAG}."
fi

SOURCE_ASSETS="$(grep -Ei 'source|corresponding|srcs?\.tar|ffmpeg-src' <<<"$ASSET_NAMES" || true)"
rm -f "$RELEASE_JSON"

BLOCKERS=()

if [[ -z "$SOURCE_ASSETS" ]]; then
  BLOCKERS+=("Release ${RELEASE_TAG} publishes binaries and checksums only; it has no corresponding-source asset.")
else
  BLOCKERS+=("Release ${RELEASE_TAG} has source-like assets (${SOURCE_ASSETS}), but completeness for every bundled library is still unverified.")
fi

# These findings come from the producing FFmpeg-Builds commit and the
# published binary. They are sufficient to refuse an incomplete bundle.
BLOCKERS+=("FFmpeg itself is cloned from the floating release/8.1 branch at build time (build.sh), not from a recorded commit. The published binary identifies ${BUILD_ID}, but the release does not ship that source tree.")
BLOCKERS+=("scripts.d/50-rav1e.sh runs 'cargo update cc' during the library build, so the crate versions linked into rav1e are not recorded in the release, the pin, or the binary.")
BLOCKERS+=("scripts.d/50-librsvg/99-librsvg.sh vendors Cargo crates at download time; those crate sources are not published with the release.")
BLOCKERS+=("scripts.d/47-vulkan/50-shaderc.sh runs utils/git-sync-deps, which fetches additional unbundled git dependencies that are not recorded as release assets.")
BLOCKERS+=("The BtbN download cache is an ephemeral GitHub Actions artifact, not a published corresponding-source offer, and it still omits sources fetched later in the build.")
BLOCKERS+=("The linux toolchain images clone crosstool-ng without a commit pin and select rustup nightly, so the exact toolchain sources used for this dated build are not recorded.")
BLOCKERS+=("Several SCRIPT_COMMIT values are tags rather than immutable SHAs (for example openssl-3.6.5, mbedtls v4.3.0, VapourSynth R82, Vulkan-Headers v1.4.368).")

{
  printf 'Corresponding-source investigation for %s (%s)\n' "$RELEASE_TAG" "$BUILD_ID"
  printf 'Platform: %s\n' "$PLATFORM"
  printf 'Pinned asset: %s\n' "$ASSET"
  printf 'Producing FFmpeg-Builds commit: %s\n' "$BTBN_COMMIT"
  printf '\nBlockers:\n'
  for blocker in "${BLOCKERS[@]}"; do
    printf -- '- %s\n' "$blocker"
  done
} >&2

fail_closed \
  "A complete corresponding-source bundle would need BtbN FFmpeg-Builds scripts at ${BTBN_COMMIT}, FFmpeg source for ${BUILD_ID}, and every bundled library source at the versions BtbN used." \
  "Those library versions cannot currently be recovered completely and deterministically, so this script will not fabricate or omit sources."
