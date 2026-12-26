#!/usr/bin/env bash
# Validate pins/ffmpeg.pin and pins/libs.lock. Used by pull-request checks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

load_ffmpeg_pin
validate_libs_lock

printf 'ffmpeg pin ok: %s build%s\n' "$FFMPEG_VERSION" "$BUILD_NUMBER"
printf '  tarball %s\n' "$FFMPEG_URL"
printf '  sha256 %s\n' "$FFMPEG_SHA256"
printf '  gpg %s\n' "$FFMPEG_GPG_FINGERPRINT"
printf '  production tags ffmpeg-%s-build%s-{linux-amd64,linux-arm64,darwin-arm64}\n' "$FFMPEG_VERSION" "$BUILD_NUMBER"

count=0
while IFS= read -r line; do
  IFS='|' read -r name version commit url sha filename license arch <<<"$line"
  printf '  lib %s %s %s\n' "$name" "$version" "$sha"
  count=$((count + 1))
done < <(libs_lock_records)
printf 'libs.lock ok: %s archives\n' "$count"
