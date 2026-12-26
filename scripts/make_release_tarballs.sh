#!/usr/bin/env bash
# Package deterministic binary and corresponding-source release tarballs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/make_release_tarballs.sh <stem> <binary-dir> <source-dir> <output-dir>

Creates deterministic:
  <output-dir>/<stem>.tar.gz
  <output-dir>/<stem>-source.tar.gz

Each archive has a single top-level directory named after the tarball stem,
sorted entries, owner/group 0:0, mtime SOURCE_DATE_EPOCH (default: git commit
timestamp), and gzip -n so identical payloads produce identical SHA-256 bytes.

binary-dir must contain ffmpeg, ffprobe, qt-faststart, BUILDINFO.json, LICENSE, NOTICE, SHA256SUMS.
source-dir must contain BUILDINFO.json, LICENSE, NOTICE, SHA256SUMS, licenses/, repo/, sources/.
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -eq 4 ]] || { usage >&2; exit 1; }

STEM="$1"
BINDIR="$2"
SRCDIR="$3"
OUTDIR="$4"

need_cmd python3
need_cmd gzip

[[ -n "$STEM" ]] || die "stem is required"
[[ "$STEM" != *"/"* && "$STEM" != *".."* ]] || die "stem must be a single path component: $STEM"
[[ "$STEM" != *latest* ]] || die "stem must not use latest"
[[ -d "$BINDIR" ]] || die "binary payload dir not found: $BINDIR"
[[ -d "$SRCDIR" ]] || die "source payload dir not found: $SRCDIR"

require_file() {
  [[ -f "$1" ]] || die "missing payload file: $1"
}

require_dir() {
  [[ -d "$1" ]] || die "missing payload directory: $1"
}

require_file "${BINDIR}/ffmpeg"
require_file "${BINDIR}/ffprobe"
require_file "${BINDIR}/qt-faststart"
require_file "${BINDIR}/BUILDINFO.json"
require_file "${BINDIR}/LICENSE"
require_file "${BINDIR}/NOTICE"
require_file "${BINDIR}/SHA256SUMS"

require_file "${SRCDIR}/BUILDINFO.json"
require_file "${SRCDIR}/LICENSE"
require_file "${SRCDIR}/NOTICE"
require_file "${SRCDIR}/SHA256SUMS"
require_dir "${SRCDIR}/licenses"
require_dir "${SRCDIR}/repo"
require_dir "${SRCDIR}/sources"

if [[ -z "${SOURCE_DATE_EPOCH:-}" ]]; then
  SOURCE_DATE_EPOCH="$(git -C "$ROOT" log -1 --format=%ct)"
fi
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] || die "SOURCE_DATE_EPOCH must be a unix timestamp"
export SOURCE_DATE_EPOCH

mkdir -p "$OUTDIR"

pack_tarball() {
  local payload_dir="$1"
  local top_name="$2"
  local dest="$3"
  local tar_tmp

  tar_tmp="$(mktemp)"
  python3 - "$payload_dir" "$top_name" "$SOURCE_DATE_EPOCH" "$tar_tmp" <<'PY'
import os
import stat
import sys
import tarfile
from pathlib import Path

payload = Path(sys.argv[1])
top_name = sys.argv[2]
epoch = int(sys.argv[3])
tar_path = sys.argv[4]

members = [(top_name, payload, True)]
for path in payload.rglob("*"):
    rel = path.relative_to(payload).as_posix()
    members.append((f"{top_name}/{rel}", path, path.is_dir()))
members.sort(key=lambda item: item[0])

with tarfile.open(tar_path, "w", format=tarfile.PAX_FORMAT) as tar:
    for arcname, path, is_dir in members:
        info = tarfile.TarInfo(name=arcname)
        info.mtime = epoch
        info.uid = 0
        info.gid = 0
        info.uname = "root"
        info.gname = "root"
        if is_dir:
            info.type = tarfile.DIRTYPE
            info.mode = 0o755
            info.size = 0
            tar.addfile(info)
            continue
        if not path.is_file() or path.is_symlink():
            raise SystemExit(f"unsupported payload entry: {path}")
        st = path.stat()
        info.type = tarfile.REGTYPE
        info.mode = stat.S_IMODE(st.st_mode)
        info.size = st.st_size
        with path.open("rb") as fh:
            tar.addfile(info, fh)
PY
  gzip -n -c "$tar_tmp" > "$dest"
  rm -f "$tar_tmp"
}

BINARY_TAR="${OUTDIR}/${STEM}.tar.gz"
SOURCE_TAR="${OUTDIR}/${STEM}-source.tar.gz"

pack_tarball "$BINDIR" "$STEM" "$BINARY_TAR"
pack_tarball "$SRCDIR" "${STEM}-source" "$SOURCE_TAR"

printf 'Wrote %s\n' "$BINARY_TAR"
printf 'Wrote %s\n' "$SOURCE_TAR"
