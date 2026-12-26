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

# Homebrew installs GNU libtool as glibtoolize on macOS.
need_libtoolize() {
  if command -v libtoolize >/dev/null 2>&1; then
    return 0
  fi
  if command -v glibtoolize >/dev/null 2>&1; then
    return 0
  fi
  die "required command not found: libtoolize"
}

validate_selfbuild_platform() {
  case "$1" in
    linux/amd64|linux/arm64|darwin/arm64) ;;
    *) die "unsupported platform '$1' (expected linux/amd64, linux/arm64, or darwin/arm64)" ;;
  esac
}

selfbuild_lib_built_for_platform() {
  local name="$1"
  local arch="$2"
  local platform="$3"
  case "$platform" in
    darwin/arm64)
      case "$name" in
        libdrm|libva|nv-codec-headers|rkmpp) return 1 ;;
      esac
      [[ "$arch" == "all" ]]
      ;;
    linux/amd64)
      [[ "$arch" == "all" ]]
      ;;
    linux/arm64)
      [[ "$arch" == "all" || "$arch" == "linux/arm64" ]]
      ;;
    *)
      return 1
      ;;
  esac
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

ffmpeg_pin_file() {
  printf '%s\n' "${FFMPEG_PIN_FILE:-$(repo_root)/pins/ffmpeg.pin}"
}

libs_lock_file() {
  printf '%s\n' "${LIBS_LOCK_FILE:-$(repo_root)/pins/libs.lock}"
}

load_ffmpeg_pin() {
  local file key value
  file="$(ffmpeg_pin_file)"
  [[ -f "$file" ]] || die "ffmpeg pin file not found: $file"

  unset FFMPEG_VERSION FFMPEG_TARBALL FFMPEG_URL FFMPEG_SHA256
  unset FFMPEG_SIG_URL FFMPEG_SIG_FILE FFMPEG_GPG_FINGERPRINT FFMPEG_GPG_KEY_FILE
  unset BUILD_NUMBER IMAGE_NAME IMAGE_NAME_DEV

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" =~ ^([A-Z0-9_]+)=(.*)$ ]] || die "invalid ffmpeg pin line: $line"
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    printf -v "$key" '%s' "$value"
  done < "$file"

  validate_ffmpeg_pin
}

validate_ffmpeg_pin() {
  local required=(
    FFMPEG_VERSION FFMPEG_TARBALL FFMPEG_URL FFMPEG_SHA256
    FFMPEG_SIG_URL FFMPEG_SIG_FILE FFMPEG_GPG_FINGERPRINT FFMPEG_GPG_KEY_FILE
    BUILD_NUMBER IMAGE_NAME IMAGE_NAME_DEV
  )
  local name value
  for name in "${required[@]}"; do
    value="${!name-}"
    [[ -n "$value" ]] || die "ffmpeg pin is missing $name"
  done

  [[ "$FFMPEG_VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] \
    || die "FFMPEG_VERSION must be an exact release version, got: $FFMPEG_VERSION"
  [[ "$FFMPEG_VERSION" != *latest* ]] || die "FFMPEG_VERSION must not be latest"
  [[ "$FFMPEG_URL" == "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz" ]] \
    || die "FFMPEG_URL must be the official FFmpeg release tarball"
  [[ "$FFMPEG_URL" != *latest* ]] || die "FFMPEG_URL must not use latest"
  [[ "$FFMPEG_TARBALL" == "ffmpeg-${FFMPEG_VERSION}.tar.xz" ]] \
    || die "unexpected FFMPEG_TARBALL: $FFMPEG_TARBALL"
  [[ "$FFMPEG_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "invalid FFMPEG_SHA256"
  [[ "$FFMPEG_SIG_URL" == "${FFMPEG_URL}.asc" ]] || die "FFMPEG_SIG_URL must be the detached .asc for the tarball"
  [[ "$FFMPEG_GPG_FINGERPRINT" == "FCF986EA15E6E293A5644F10B4322F04D67658D8" ]] \
    || die "unexpected FFmpeg release signing key fingerprint"
  [[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || die "BUILD_NUMBER must be a positive integer"
  [[ "$IMAGE_NAME" == "ghcr.io/mrjoshuap-hq/ffmpeg-static" ]] \
    || die "unexpected IMAGE_NAME: $IMAGE_NAME"
  [[ "$IMAGE_NAME_DEV" == "ghcr.io/mrjoshuap-hq/ffmpeg-static-dev" ]] \
    || die "unexpected IMAGE_NAME_DEV: $IMAGE_NAME_DEV"
  [[ -f "$(repo_root)/${FFMPEG_GPG_KEY_FILE}" ]] \
    || die "FFmpeg release signing key not found: ${FFMPEG_GPG_KEY_FILE}"
}

# Iterate libs.lock records. Prints one record per line.
libs_lock_records() {
  local file line
  file="$(libs_lock_file)"
  [[ -f "$file" ]] || die "libs.lock not found: $file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    printf '%s\n' "$line" 2>/dev/null || return 0
  done < "$file"
}

validate_libs_lock() {
  local line name version commit url sha filename license arch
  local count=0
  local -A seen=()
  local required_all=(
    zlib x264 x265 libvpx dav1d svtav1 opus libogg libvorbis lame
    libwebp zimg libass freetype fribidi harfbuzz libvmaf libdrm libva
    nv-codec-headers
  )
  local required_arm=(rkmpp)
  local item

  while IFS= read -r line; do
    IFS='|' read -r name version commit url sha filename license arch <<<"$line"
    [[ -n "$name" && -n "$version" && -n "$commit" && -n "$url" && -n "$sha" && -n "$filename" && -n "$license" && -n "$arch" ]] \
      || die "invalid libs.lock record: $line"
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || die "invalid sha256 for $name"
    [[ "$url" != *latest* ]] || die "$name URL must not use latest"
    [[ "$url" != *"/archive/stable"* && "$url" != *"/archive/master"* && "$url" != *"/archive/main"* ]] \
      || die "$name URL must not use a floating branch"
    [[ "$arch" == "all" || "$arch" == "linux/arm64" ]] || die "invalid arch for $name: $arch"
    [[ -z "${seen[$name]-}" ]] || die "duplicate libs.lock entry: $name"
    seen["$name"]=1
    count=$((count + 1))
  done < <(libs_lock_records)

  [[ "$count" -gt 0 ]] || die "libs.lock has no library records"

  for item in "${required_all[@]}" "${required_arm[@]}"; do
    [[ -n "${seen[$item]-}" ]] || die "libs.lock is missing required library: $item"
  done
}

selfbuild_platform_tag() {
  local platform="$1"
  local dev="${2:-false}"
  local run_id="${3:-}"
  local os arch
  case "$platform" in
    linux/amd64|amd64) os="linux"; arch="amd64" ;;
    linux/arm64|arm64) os="linux"; arch="arm64" ;;
    darwin/arm64) os="darwin"; arch="arm64" ;;
    *) die "unsupported platform '$platform'" ;;
  esac
  if [[ "$dev" == "true" ]]; then
    [[ -n "$run_id" ]] || die "dev tags require a run id"
    printf 'ffmpeg-%s-dev.%s-%s-%s\n' "$FFMPEG_VERSION" "$run_id" "$os" "$arch"
  else
    printf 'ffmpeg-%s-build%s-%s-%s\n' "$FFMPEG_VERSION" "$BUILD_NUMBER" "$os" "$arch"
  fi
}

selfbuild_image_name() {
  local dev="${1:-false}"
  if [[ "$dev" == "true" ]]; then
    printf '%s\n' "$IMAGE_NAME_DEV"
  else
    printf '%s\n' "$IMAGE_NAME"
  fi
}

# Production GitHub Release / git tag for the current pin, e.g. ffmpeg-8.1.4-build3.
selfbuild_release_tag() {
  printf 'ffmpeg-%s-build%s\n' "$FFMPEG_VERSION" "$BUILD_NUMBER"
}

# Prints the immutable sha256 digest for an existing GHCR tag. Fails if missing.
ghcr_manifest_digest() {
  local image="$1"
  local tag="$2"
  local repo="${image#ghcr.io/}"
  local token headers status digest
  token="$(ghcr_registry_token "$image")"
  headers="$(mktemp)"
  status="$(curl -sS -D "$headers" -o /tmp/ffmpeg-static-ghcr-manifest.json -w '%{http_code}' \
    -H "Authorization: Bearer ${token}" \
    -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json" \
    "https://ghcr.io/v2/${repo}/manifests/${tag}")"
  if [[ "$status" != "200" ]]; then
    rm -f "$headers"
    die "GHCR digest lookup failed for ${image}:${tag} (HTTP ${status})"
  fi
  digest="$(awk 'tolower($0) ~ /^docker-content-digest:/ { gsub("\r", "", $2); print $2; exit }' "$headers")"
  rm -f "$headers"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] \
    || die "missing or invalid GHCR digest for ${image}:${tag}"
  printf '%s\n' "$digest"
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
