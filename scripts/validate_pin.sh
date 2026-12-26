#!/usr/bin/env bash
# Validate pins/btbn-mirror.pin. Used by pull-request checks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

load_pin

printf 'pin ok: %s %s\n' "$RELEASE_TAG" "$BUILD_ID"
printf '  linux/amd64 %s %s\n' "$LINUX_AMD64_ASSET" "$LINUX_AMD64_SHA256"
printf '  linux/arm64 %s %s\n' "$LINUX_ARM64_ASSET" "$LINUX_ARM64_SHA256"
printf '  tags %s %s\n' "$LINUX_AMD64_TAG" "$LINUX_ARM64_TAG"
