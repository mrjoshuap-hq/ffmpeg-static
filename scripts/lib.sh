#!/usr/bin/env bash
# Shared helpers for ffmpeg-static scripts.

# This file is sourced, not executed.

repo_root() {
  local here
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  printf '%s\n' "$here"
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

pin_file() {
  printf '%s\n' "${PIN_FILE:-$(repo_root)/pins/btbn-mirror.pin}"
}

# Parse KEY=VALUE pin files. Comments and blank lines are ignored.
load_pin() {
  local file key value
  file="$(pin_file)"
  [[ -f "$file" ]] || die "pin file not found: $file"

  unset RELEASE_TAG BUILD_ID FFMPEG_VERSION FFMPEG_COMMIT
  unset BTBN_REPO BTBN_REPO_CANONICAL BTBN_COMMIT RELEASE_BASE_URL IMAGE_NAME
  unset LINUX_AMD64_ASSET LINUX_AMD64_SHA256 LINUX_AMD64_TAG
  unset LINUX_ARM64_ASSET LINUX_ARM64_SHA256 LINUX_ARM64_TAG

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" =~ ^([A-Z0-9_]+)=(.*)$ ]] || die "invalid pin line: $line"
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    printf -v "$key" '%s' "$value"
  done < "$file"

  validate_pin
}

validate_pin() {
  local required=(
    RELEASE_TAG BUILD_ID FFMPEG_VERSION FFMPEG_COMMIT
    BTBN_REPO BTBN_COMMIT RELEASE_BASE_URL IMAGE_NAME
    LINUX_AMD64_ASSET LINUX_AMD64_SHA256 LINUX_AMD64_TAG
    LINUX_ARM64_ASSET LINUX_ARM64_SHA256 LINUX_ARM64_TAG
  )
  local name value
  for name in "${required[@]}"; do
    value="${!name-}"
    [[ -n "$value" ]] || die "pin is missing $name"
  done

  [[ "$RELEASE_TAG" =~ ^autobuild-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}$ ]] \
    || die "RELEASE_TAG must be a dated autobuild tag, got: $RELEASE_TAG"
  [[ "$RELEASE_TAG" != *latest* ]] || die "RELEASE_TAG must not be latest"
  [[ "$RELEASE_BASE_URL" != *latest* ]] || die "RELEASE_BASE_URL must not use latest"
  [[ "$BUILD_ID" == "n8.1.4-24-ge1b5b997de" ]] || die "unexpected BUILD_ID: $BUILD_ID"
  [[ "$LINUX_AMD64_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "invalid LINUX_AMD64_SHA256"
  [[ "$LINUX_ARM64_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "invalid LINUX_ARM64_SHA256"
  [[ "$LINUX_AMD64_ASSET" == "ffmpeg-${BUILD_ID}-linux64-gpl-8.1.tar.xz" ]] \
    || die "unexpected LINUX_AMD64_ASSET: $LINUX_AMD64_ASSET"
  [[ "$LINUX_ARM64_ASSET" == "ffmpeg-${BUILD_ID}-linuxarm64-gpl-8.1.tar.xz" ]] \
    || die "unexpected LINUX_ARM64_ASSET: $LINUX_ARM64_ASSET"
  [[ "$LINUX_AMD64_TAG" == "ffmpeg-${FFMPEG_VERSION}-btbn.${BUILD_ID}-linux-amd64" ]] \
    || die "unexpected LINUX_AMD64_TAG: $LINUX_AMD64_TAG"
  [[ "$LINUX_ARM64_TAG" == "ffmpeg-${FFMPEG_VERSION}-btbn.${BUILD_ID}-linux-arm64" ]] \
    || die "unexpected LINUX_ARM64_TAG: $LINUX_ARM64_TAG"
}

platform_key() {
  case "$1" in
    linux/amd64|amd64|linux64) printf '%s\n' "LINUX_AMD64" ;;
    linux/arm64|arm64|linuxarm64) printf '%s\n' "LINUX_ARM64" ;;
    *) die "unsupported platform '$1' (expected linux/amd64 or linux/arm64)" ;;
  esac
}

platform_asset() {
  local key
  key="$(platform_key "$1")"
  local var="${key}_ASSET"
  printf '%s\n' "${!var}"
}

platform_sha256() {
  local key
  key="$(platform_key "$1")"
  local var="${key}_SHA256"
  printf '%s\n' "${!var}"
}

platform_tag() {
  local key
  key="$(platform_key "$1")"
  local var="${key}_TAG"
  printf '%s\n' "${!var}"
}

ghcr_registry_token() {
  local image="${1:-${IMAGE_NAME}}"
  local repo="${image#ghcr.io/}"
  local user token_json token
  user="${GHCR_USERNAME:-${GITHUB_ACTOR:-x-access-token}}"
  token="${GHCR_TOKEN:-${GITHUB_TOKEN:-${GH_TOKEN:-}}}"

  need_cmd curl
  need_cmd jq

  if [[ -n "$token" ]]; then
    token_json="$(curl -fsS -u "${user}:${token}" \
      "https://ghcr.io/token?service=ghcr.io&scope=repository:${repo}:pull")"
  else
    token_json="$(curl -fsS \
      "https://ghcr.io/token?service=ghcr.io&scope=repository:${repo}:pull" || true)"
  fi

  token="$(jq -r '.token // empty' <<<"$token_json")"
  if [[ -z "$token" ]]; then
    die "unable to obtain a GHCR pull token for ${repo}; set GITHUB_TOKEN or GHCR_TOKEN"
  fi
  printf '%s\n' "$token"
}

# Prints HTTP status for a GHCR manifest lookup.
ghcr_manifest_status() {
  local image="$1"
  local tag="$2"
  local repo="${image#ghcr.io/}"
  local token status
  token="$(ghcr_registry_token "$image")"
  status="$(curl -sS -o /tmp/ffmpeg-static-ghcr-manifest.json -w '%{http_code}' \
    -H "Authorization: Bearer ${token}" \
    -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json" \
    "https://ghcr.io/v2/${repo}/manifests/${tag}")"
  printf '%s\n' "$status"
}

ghcr_list_tags() {
  local image="$1"
  local repo="${image#ghcr.io/}"
  local token status body
  token="$(ghcr_registry_token "$image")"
  body="$(mktemp)"
  status="$(curl -sS -o "$body" -w '%{http_code}' \
    -H "Authorization: Bearer ${token}" \
    "https://ghcr.io/v2/${repo}/tags/list")"
  case "$status" in
    200)
      jq -r '.tags[]?' "$body"
      ;;
    404)
      # NAME_UNKNOWN: package has never been published.
      ;;
    *)
      cat "$body" >&2 || true
      rm -f "$body"
      die "GHCR tags/list failed with HTTP $status for $repo"
      ;;
  esac
  rm -f "$body"
}
