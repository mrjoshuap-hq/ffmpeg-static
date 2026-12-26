#!/usr/bin/env bash
# Stage a verified self-build binary payload for Dockerfile.binary.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/stage_selfbuild_binary.sh <linux/amd64|linux/arm64|darwin/arm64> <dev:true|false> <reason> [run_id] [output-dir]
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 3 && $# -le 5 ]] || { usage >&2; exit 1; }

need_cmd python3
need_cmd sha256sum
need_cmd install

load_ffmpeg_pin
validate_libs_lock

PLATFORM="$1"
DEV="$2"
REASON="$3"
RUN_ID="${4:-}"
OUTDIR="${5:-${ROOT}/dist/${PLATFORM//\//-}/binary}"

validate_selfbuild_platform "$PLATFORM"
[[ -n "$REASON" ]] || die "reason is required and is written to BUILDINFO.json"
[[ "$DEV" == "true" || "$DEV" == "false" ]] || die "dev must be true or false"

MACOSX_DEPLOYMENT_TARGET_VALUE=""
if [[ "$PLATFORM" == "darwin/arm64" ]]; then
  MACOSX_DEPLOYMENT_TARGET_VALUE="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
fi

TAG="$(selfbuild_platform_tag "$PLATFORM" "$DEV" "$RUN_ID")"
IMAGE="$(selfbuild_image_name "$DEV")"

bash "${ROOT}/scripts/verify_ffmpeg.sh" "$PLATFORM" "$OUTDIR"

FFMPEG="${OUTDIR}/ffmpeg"
BUILDCONF="$("$FFMPEG" -hide_banner -buildconf)"
VERSION_TEXT="$("$FFMPEG" -version)"
VERSION_LINE="$(printf '%s\n' "$VERSION_TEXT" | awk 'NR==1 {print; exit}')"
CONFIGURE_LINE="$(printf '%s\n' "$VERSION_TEXT" | awk '
  /^[[:space:]]*configuration:/ {
    sub(/^[[:space:]]*configuration:[[:space:]]*/, "")
    if (length($0) > 0) { print; exit }
  }
')"
[[ -n "$CONFIGURE_LINE" ]] || die "unable to extract configure line"

install -m 0644 "${ROOT}/LICENSE" "${OUTDIR}/LICENSE"
install -m 0644 "${ROOT}/NOTICE" "${OUTDIR}/NOTICE"

export PLATFORM DEV REASON RUN_ID TAG IMAGE CONFIGURE_LINE VERSION_LINE BUILDCONF
export FFMPEG_VERSION BUILD_NUMBER FFMPEG_URL FFMPEG_SHA256 FFMPEG_GPG_FINGERPRINT
export MACOSX_DEPLOYMENT_TARGET_VALUE
python3 - "$OUTDIR/BUILDINFO.json" "${ROOT}/pins/libs.lock" <<'PY'
import json, os, sys
out, lock_path = sys.argv[1], sys.argv[2]
platform = os.environ["PLATFORM"]
darwin_skip = {"libdrm", "libva", "nv-codec-headers", "rkmpp"}
libs = []
with open(lock_path, encoding="utf-8") as fh:
    for raw in fh:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        name, version, commit, url, sha, filename, license_, arch = line.split("|")
        if platform == "darwin/arm64":
            if name in darwin_skip or arch != "all":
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
    "source": "ffmpeg-static self-build",
    "ffmpeg_version": os.environ["FFMPEG_VERSION"],
    "build_number": int(os.environ["BUILD_NUMBER"]),
    "ffmpeg_url": os.environ["FFMPEG_URL"],
    "ffmpeg_sha256": os.environ["FFMPEG_SHA256"],
    "ffmpeg_gpg_fingerprint": os.environ["FFMPEG_GPG_FINGERPRINT"],
    "platform": platform,
    "dev": os.environ["DEV"] == "true",
    "run_id": os.environ.get("RUN_ID") or None,
    "reason": os.environ["REASON"],
    "image_name": os.environ["IMAGE"],
    "image_tag": os.environ["TAG"],
    "configure": os.environ["CONFIGURE_LINE"],
    "ffmpeg_version_line": os.environ["VERSION_LINE"],
    "libraries": libs,
}
if platform == "darwin/arm64":
    info["macosx_deployment_target"] = os.environ.get("MACOSX_DEPLOYMENT_TARGET_VALUE") or "13.0"
    info["distribution"] = "github-release-tarball"
with open(out, "w", encoding="utf-8") as fh:
    json.dump(info, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY

(
  cd "$OUTDIR"
  mapfile -t payload_files < <(find . -type f ! -name SHA256SUMS -printf '%P\n' | sort)
  sha256sum "${payload_files[@]}" > SHA256SUMS
)

printf 'Staged self-build binary payload for %s (%s) in %s\n' "$PLATFORM" "$TAG" "$OUTDIR"
ls -l "$OUTDIR"
