#!/usr/bin/env bash
# Assemble corresponding source. Fail closed: never emit an incomplete payload.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage:
  scripts/make_source_bundle.sh <linux/amd64|linux/arm64> [output-dir]
  scripts/make_source_bundle.sh --self-build <linux/amd64|linux/arm64|darwin/arm64> [output-dir] [reason] [dev] [run_id]

Default mode attempts the pinned BtbN corresponding-source bundle and
fails closed if complete source cannot be assembled.

--self-build assembles the deterministic GPLv3 corresponding-source
bundle for the pinned FFmpeg 8.1.4 self-build: repository scripts,
Dockerfiles, pins, LICENSE, NOTICE, the GPG+sha256-verified FFmpeg
tarball, every sha256-verified library archive from pins/libs.lock,
licenses, and BUILDINFO.json.
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

selfbuild_fail_closed() {
  local outdir="$1"
  shift
  printf '\nFAIL-CLOSED: complete corresponding source cannot be deterministically assembled.\n' >&2
  printf '%s\n' "$@" >&2
  if [[ -d "$outdir" ]]; then
    find "$outdir" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
  printf 'No source payload was written to %s.\n' "$outdir" >&2
  exit 1
}

make_selfbuild_source_bundle() {
  local platform="$1"
  local outdir="$2"
  local reason="$3"
  local dev="$4"
  local run_id="$5"
  local sources="${SOURCES:-${ROOT}/work/sources}"
  local tag image archive dest line name version commit url sha filename license arch
  local extracted license_file

  need_cmd curl
  need_cmd sha256sum
  need_cmd gpg
  need_cmd tar
  need_cmd python3
  need_cmd find
  need_cmd install

  load_ffmpeg_pin
  validate_libs_lock
  validate_selfbuild_platform "$platform"

  [[ -n "$reason" ]] || selfbuild_fail_closed "$outdir" "reason is required for BUILDINFO.json"
  tag="$(selfbuild_platform_tag "$platform" "$dev" "$run_id")"
  image="$(selfbuild_image_name "$dev")"

  if [[ -d "$outdir" ]]; then
    find "$outdir" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
  mkdir -p "$outdir/sources/ffmpeg" "$outdir/sources/libs" "$outdir/licenses" "$outdir/repo"

  if [[ ! -f "${sources}/ffmpeg/${FFMPEG_TARBALL}" ]]; then
    bash "${ROOT}/scripts/fetch_sources.sh" "$sources" \
      || selfbuild_fail_closed "$outdir" "Unable to fetch and verify pinned sources."
  fi

  archive="${sources}/ffmpeg/${FFMPEG_TARBALL}"
  [[ -f "$archive" ]] || selfbuild_fail_closed "$outdir" "Missing FFmpeg tarball ${FFMPEG_TARBALL}"
  printf '%s  %s\n' "$FFMPEG_SHA256" "$archive" | sha256sum -c \
    || selfbuild_fail_closed "$outdir" "FFmpeg tarball checksum mismatch"
  [[ -f "${sources}/ffmpeg/${FFMPEG_SIG_FILE}" ]] \
    || selfbuild_fail_closed "$outdir" "Missing FFmpeg detached signature ${FFMPEG_SIG_FILE}"

  GNUPGHOME="$(mktemp -d)"
  export GNUPGHOME
  gpg --batch --import "${ROOT}/${FFMPEG_GPG_KEY_FILE}" >/dev/null
  gpg --batch --verify "${sources}/ffmpeg/${FFMPEG_SIG_FILE}" "$archive" \
    || selfbuild_fail_closed "$outdir" "FFmpeg detached signature verification failed"
  rm -rf "$GNUPGHOME"

  install -m 0644 "$archive" "${outdir}/sources/ffmpeg/${FFMPEG_TARBALL}"
  install -m 0644 "${sources}/ffmpeg/${FFMPEG_SIG_FILE}" "${outdir}/sources/ffmpeg/${FFMPEG_SIG_FILE}"
  install -m 0644 "${ROOT}/${FFMPEG_GPG_KEY_FILE}" "${outdir}/sources/ffmpeg/ffmpeg-release-key.asc"

  while IFS= read -r line; do
    IFS='|' read -r name version commit url sha filename license arch <<<"$line"
    if ! selfbuild_lib_built_for_platform "$name" "$arch" "$platform"; then
      continue
    fi
    dest="${sources}/libs/${filename}"
    [[ -f "$dest" ]] || selfbuild_fail_closed "$outdir" "Missing library source archive for ${name}: ${filename}"
    printf '%s  %s\n' "$sha" "$dest" | sha256sum -c \
      || selfbuild_fail_closed "$outdir" "Checksum mismatch for ${name} (${filename})"
    install -m 0644 "$dest" "${outdir}/sources/libs/${filename}"

    extracted="$(mktemp -d)"
    case "$filename" in
      *.tar.xz) tar -xJf "$dest" -C "$extracted" ;;
      *.tar.gz) tar -xzf "$dest" -C "$extracted" ;;
      *.tar.bz2) tar -xjf "$dest" -C "$extracted" ;;
      *) selfbuild_fail_closed "$outdir" "Unsupported archive type for ${filename}" ;;
    esac
    license_file="$(find "$extracted" -maxdepth 3 \( -iname 'COPYING*' -o -iname 'LICENSE*' -o -iname 'COPYRIGHT*' \) -type f | head -n 1 || true)"
    if [[ -n "$license_file" ]]; then
      install -m 0644 "$license_file" "${outdir}/licenses/${name}.LICENSE"
    else
      printf '%s\n' "$license" > "${outdir}/licenses/${name}.LICENSE"
    fi
    rm -rf "$extracted"
  done < <(libs_lock_records)

  # Repository scripts, Dockerfiles, pins, LICENSE, and NOTICE.
  tar -C "$ROOT" -cf - \
    LICENSE NOTICE README.md Dockerfile.binary Dockerfile.source \
    pins scripts docs .github \
    | tar -C "${outdir}/repo" -xf -

  install -m 0644 "${ROOT}/LICENSE" "${outdir}/LICENSE"
  install -m 0644 "${ROOT}/NOTICE" "${outdir}/NOTICE"

  export platform reason dev run_id tag image
  export FFMPEG_VERSION BUILD_NUMBER FFMPEG_URL FFMPEG_SHA256 FFMPEG_GPG_FINGERPRINT
  export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-}"
  python3 - "$outdir/BUILDINFO.json" "${ROOT}/pins/libs.lock" <<'PY'
import json, os, sys
out, lock_path = sys.argv[1], sys.argv[2]
libs = []
with open(lock_path, encoding="utf-8") as fh:
    for raw in fh:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        name, version, commit, url, sha, filename, license_, arch = line.split("|")
        platform = os.environ["platform"]
        if platform == "darwin/arm64":
            if name in {"libdrm", "libva", "nv-codec-headers", "rkmpp"} or arch != "all":
                continue
        elif arch not in ("all", platform):
            continue
        libs.append({
            "name": name,
            "version": version,
            "commit": None if commit == "-" else commit,
            "url": url,
            "sha256": sha,
            "filename": filename,
            "license": license_,
            "arch": arch,
        })
info = {
    "source": "ffmpeg-static self-build corresponding source",
    "ffmpeg_version": os.environ["FFMPEG_VERSION"],
    "build_number": int(os.environ["BUILD_NUMBER"]),
    "ffmpeg_url": os.environ["FFMPEG_URL"],
    "ffmpeg_sha256": os.environ["FFMPEG_SHA256"],
    "ffmpeg_gpg_fingerprint": os.environ["FFMPEG_GPG_FINGERPRINT"],
    "platform": os.environ["platform"],
    "dev": os.environ["dev"] == "true",
    "run_id": os.environ.get("run_id") or None,
    "reason": os.environ["reason"],
    "image_name": os.environ["image"],
    "image_tag": os.environ["tag"] + "-source",
    "paired_binary_tag": os.environ["tag"],
    "libraries": libs,
}
if os.environ["platform"] == "darwin/arm64":
    info["macosx_deployment_target"] = os.environ.get("MACOSX_DEPLOYMENT_TARGET") or "13.0"
    info["distribution"] = "github-release-tarball"
with open(out, "w", encoding="utf-8") as fh:
    json.dump(info, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY

  (
    cd "$outdir"
    mapfile -t payload_files < <(find . -type f ! -name SHA256SUMS -printf '%P\n' | sort)
    sha256sum "${payload_files[@]}" > SHA256SUMS
  )

  printf 'Assembled self-build corresponding source for %s (%s-source) in %s\n' \
    "$platform" "$tag" "$outdir"
}

if [[ "${1-}" == "--self-build" ]]; then
  shift
  [[ $# -ge 1 && $# -le 5 ]] || { usage >&2; exit 1; }
  PLATFORM="$1"
  OUTDIR="${2:-${ROOT}/dist/${PLATFORM//\//-}/source}"
  REASON="${3:-self-build corresponding source}"
  DEV="${4:-false}"
  RUN_ID="${5:-}"
  make_selfbuild_source_bundle "$PLATFORM" "$OUTDIR" "$REASON" "$DEV" "$RUN_ID"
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
