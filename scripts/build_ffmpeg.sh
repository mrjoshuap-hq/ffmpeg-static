#!/usr/bin/env bash
# Build a static GPLv3 FFmpeg 8.1.4 binary set from the pinned sources.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/build_ffmpeg.sh <linux/amd64|linux/arm64|darwin/arm64> [output-dir]

Builds static ffmpeg, ffprobe, and qt-faststart from pins/ffmpeg.pin and pins/libs.lock.
Never passes --enable-nonfree or --enable-libfdk-aac.
darwin/arm64 is a native macOS build with VideoToolbox and AudioToolbox.
EOF
}

if [[ "${1-}" == "-h" || "${1-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 1; }

PLATFORM="$1"
OUTDIR="${2:-${ROOT}/dist/${PLATFORM//\//-}/binary}"

need_cmd make
need_cmd gcc
need_cmd g++
need_cmd tar
need_cmd pkg-config
need_cmd python3
need_cmd install
need_cmd nproc
need_cmd nasm
need_cmd cmake
need_cmd meson
need_cmd ninja
need_cmd autoconf
need_cmd automake
need_libtoolize

load_ffmpeg_pin
validate_libs_lock
validate_selfbuild_platform "$PLATFORM"

HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"
case "$PLATFORM" in
  linux/amd64)
    [[ "$HOST_OS" == "Linux" ]] || die "linux/amd64 builds must run on Linux"
    [[ "$HOST_ARCH" == "x86_64" ]] || die "linux/amd64 builds must run on a native x86_64 runner"
    TARGET_ARCH="x86_64"
    ;;
  linux/arm64)
    [[ "$HOST_OS" == "Linux" ]] || die "linux/arm64 builds must run on Linux"
    [[ "$HOST_ARCH" == "aarch64" ]] || die "linux/arm64 builds must run on a native aarch64 runner"
    TARGET_ARCH="aarch64"
    ;;
  darwin/arm64)
    [[ "$HOST_OS" == "Darwin" ]] || die "darwin/arm64 builds must run on Darwin"
    [[ "$HOST_ARCH" == "arm64" ]] || die "darwin/arm64 builds must run on a native arm64 runner"
    TARGET_ARCH="arm64"
    need_cmd strip
    need_cmd codesign
    ;;
  *)
    die "unsupported platform '$PLATFORM'"
    ;;
esac

if [[ "$PLATFORM" == linux/* ]]; then
  need_cmd nm
  need_cmd objcopy
fi

JOBS="${JOBS:-$(nproc)}"
WORKDIR="${WORKDIR:-${ROOT}/work/${PLATFORM//\//-}}"
SOURCES="${SOURCES:-${ROOT}/work/sources}"
PREFIX="${PREFIX:-${WORKDIR}/prefix}"
SRCROOT="${WORKDIR}/src"
BUILDROOT="${WORKDIR}/build"

if [[ ! -f "${SOURCES}/ffmpeg/${FFMPEG_TARBALL}" ]]; then
  bash "${ROOT}/scripts/fetch_sources.sh" "$SOURCES"
fi

rm -rf "$WORKDIR"
mkdir -p "$PREFIX" "$SRCROOT" "$BUILDROOT" "$OUTDIR"

export PATH="${PREFIX}/bin:${PATH}"
if [[ "$PLATFORM" == "darwin/arm64" ]]; then
  export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
  export CMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET"
  export CMAKE_OSX_ARCHITECTURES="arm64"
  export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig:${PREFIX}/share/pkgconfig"
else
  export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig:${PREFIX}/lib/${TARGET_ARCH}-linux-gnu/pkgconfig:${PREFIX}/share/pkgconfig"
fi
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"
# Keep compiler/linker flags out of the global environment so CMake's
# compiler probes can still find the host C++ runtime.
export CC="${CC:-gcc}"
export CXX="${CXX:-g++}"
export CFLAGS="-O2 -fPIC"
export CXXFLAGS="-O2 -fPIC"
if [[ "$PLATFORM" == "darwin/arm64" ]]; then
  export CFLAGS="${CFLAGS} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
  export CXXFLAGS="${CXXFLAGS} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
fi

cmake_platform_args=()
if [[ "$PLATFORM" == "darwin/arm64" ]]; then
  cmake_platform_args+=(
    -DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET}"
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local"
  )
fi

lock_field() {
  local want="$1"
  local field="$2"
  local line name version commit url sha filename license arch
  while IFS= read -r line; do
    IFS='|' read -r name version commit url sha filename license arch <<<"$line"
    if [[ "$name" == "$want" ]]; then
      case "$field" in
        filename) printf '%s\n' "$filename" ;;
        arch) printf '%s\n' "$arch" ;;
        *) die "unknown lock field $field" ;;
      esac
      return 0
    fi
  done < <(libs_lock_records)
  die "libs.lock is missing $want"
}

extract_archive() {
  local archive="$1"
  local dest="$2"
  mkdir -p "$dest"
  case "$archive" in
    *.tar.xz) tar -xJf "$archive" -C "$dest" ;;
    *.tar.gz) tar -xzf "$archive" -C "$dest" ;;
    *.tar.bz2) tar -xjf "$archive" -C "$dest" ;;
    *) die "unsupported archive type: $archive" ;;
  esac
}

prepare_lib_src() {
  local name="$1"
  local filename archive extracted
  filename="$(lock_field "$name" filename)"
  archive="${SOURCES}/libs/${filename}"
  [[ -f "$archive" ]] || die "missing verified source archive for $name: $archive"
  rm -rf "${SRCROOT:?}/${name}"
  mkdir -p "${SRCROOT}/${name}"
  extract_archive "$archive" "${SRCROOT}/${name}"
  extracted="$(find "${SRCROOT}/${name}" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [[ -n "$extracted" ]] || die "failed to extract $name"
  printf '%s\n' "$extracted"
}

# libvorbis 1.3.7 writes -force_cpusubtype_ALL into CFLAGS for *-*-darwin*
# inside configure/configure.ac. Current Apple ld rejects that flag.
strip_darwin_force_cpusubtype() {
  local file
  [[ "$PLATFORM" == "darwin/arm64" ]] || return 0
  for file in "$@"; do
    [[ -f "$file" ]] || continue
    if grep -q -- '-force_cpusubtype_ALL' "$file"; then
      sed -i 's/ -force_cpusubtype_ALL//g' "$file"
    fi
  done
}

prepare_darwin_autotools() {
  [[ "$PLATFORM" == "darwin/arm64" ]] || return 0
  strip_darwin_force_cpusubtype configure configure.ac
}

fix_darwin_generated_flags() {
  local file
  [[ "$PLATFORM" == "darwin/arm64" ]] || return 0
  while IFS= read -r file; do
    strip_darwin_force_cpusubtype "$file"
  done < <(find . \( -name Makefile -o -name libtool \) -type f)
}

build_zlib() {
  local src
  src="$(prepare_lib_src zlib)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --static
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_x264() {
  local src
  src="$(prepare_lib_src x264)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --enable-static --disable-cli --disable-opencl --enable-pic
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_x265() {
  local src build
  src="$(prepare_lib_src x265)"
  build="${BUILDROOT}/x265"
  mkdir -p "$build"
  cmake -S "${src}/source" -B "$build" \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release \
    -DENABLE_SHARED=OFF \
    -DENABLE_CLI=OFF \
    -DENABLE_PIC=ON \
    "${cmake_platform_args[@]}"
  cmake --build "$build" -j"$JOBS"
  cmake --install "$build"
  if [[ -f "${PREFIX}/lib/libx265.a" ]]; then
    if [[ "$PLATFORM" == "darwin/arm64" ]]; then
      sed -i 's/^Libs.private:.*/Libs.private: -lc++ -lm/' "${PREFIX}/lib/pkgconfig/x265.pc" || true
    else
      sed -i 's/^Libs.private:.*/Libs.private: -lstdc++ -lm -ldl -lpthread/' "${PREFIX}/lib/pkgconfig/x265.pc" || true
    fi
  fi
}

build_libvpx() {
  local src
  src="$(prepare_lib_src libvpx)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --enable-pic \
      --disable-examples --disable-tools --disable-docs --disable-unit-tests \
      --enable-vp9-highbitdepth
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_dav1d() {
  local src build
  src="$(prepare_lib_src dav1d)"
  build="${BUILDROOT}/dav1d"
  meson setup "$build" "$src" \
    --prefix="$PREFIX" \
    --libdir=lib \
    --default-library=static \
    --buildtype=release \
    -Denable_tools=false \
    -Denable_tests=false
  ninja -C "$build" -j"$JOBS"
  ninja -C "$build" install
}

build_svtav1() {
  local src build
  src="$(prepare_lib_src svtav1)"
  build="${BUILDROOT}/svtav1"
  cmake -S "$src" -B "$build" \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_APPS=OFF \
    -DBUILD_TESTING=OFF \
    "${cmake_platform_args[@]}"
  cmake --build "$build" -j"$JOBS"
  cmake --install "$build"
}

build_opus() {
  local src
  src="$(prepare_lib_src opus)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-doc --disable-extra-programs
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_libogg() {
  local src
  src="$(prepare_lib_src libogg)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_libvorbis() {
  local src
  src="$(prepare_lib_src libvorbis)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-examples
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_lame() {
  local src
  src="$(prepare_lib_src lame)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-frontend
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_libwebp() {
  local src
  src="$(prepare_lib_src libwebp)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static \
      --disable-jpeg --disable-png --disable-tiff --disable-gif --disable-sdl
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_freetype() {
  local src
  src="$(prepare_lib_src freetype)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static \
      --without-png --without-bzip2 --without-harfbuzz --without-brotli
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_fribidi() {
  local src build
  src="$(prepare_lib_src fribidi)"
  build="${BUILDROOT}/fribidi"
  meson setup "$build" "$src" \
    --prefix="$PREFIX" \
    --libdir=lib \
    --default-library=static \
    --buildtype=release \
    -Ddocs=false \
    -Dbin=false \
    -Dtests=false
  ninja -C "$build" -j"$JOBS"
  ninja -C "$build" install
}

build_harfbuzz() {
  local src build
  src="$(prepare_lib_src harfbuzz)"
  build="${BUILDROOT}/harfbuzz"
  meson setup "$build" "$src" \
    --prefix="$PREFIX" \
    --libdir=lib \
    --default-library=static \
    --buildtype=release \
    -Dtests=disabled \
    -Ddocs=disabled \
    -Dutilities=disabled \
    -Dglib=disabled \
    -Dgobject=disabled \
    -Dcairo=disabled \
    -Dicu=disabled \
    -Dfreetype=enabled
  ninja -C "$build" -j"$JOBS"
  ninja -C "$build" install
}

build_libass() {
  local src
  src="$(prepare_lib_src libass)"
  (
    cd "$src"
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-fontconfig --disable-require-system-font-provider
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_zimg() {
  local src
  src="$(prepare_lib_src zimg)"
  (
    cd "$src"
    ./autogen.sh
    prepare_darwin_autotools
    ./configure --prefix="$PREFIX" --disable-shared --enable-static
    fix_darwin_generated_flags
    make -j"$JOBS"
    make install
  )
}

build_libvmaf() {
  local src build
  src="$(prepare_lib_src libvmaf)"
  build="${BUILDROOT}/libvmaf"
  meson setup "$build" "${src}/libvmaf" \
    --prefix="$PREFIX" \
    --libdir=lib \
    --default-library=static \
    --buildtype=release \
    -Denable_tests=false \
    -Denable_docs=false
  ninja -C "$build" -j"$JOBS"
  ninja -C "$build" install
}

build_libdrm() {
  local src build
  src="$(prepare_lib_src libdrm)"
  build="${BUILDROOT}/libdrm"
  meson setup "$build" "$src" \
    --prefix="$PREFIX" \
    --libdir=lib \
    --default-library=static \
    --buildtype=release \
    -Dintel=disabled \
    -Dradeon=disabled \
    -Damdgpu=disabled \
    -Dnouveau=disabled \
    -Dvmwgfx=disabled \
    -Domap=disabled \
    -Dexynos=disabled \
    -Dfreedreno=disabled \
    -Dtegra=disabled \
    -Dvc4=disabled \
    -Detnaviv=disabled \
    -Dcairo-tests=disabled \
    -Dman-pages=disabled \
    -Dvalgrind=disabled \
    -Dtests=false
  ninja -C "$build" -j"$JOBS"
  ninja -C "$build" install
}

build_libva_runtime() {
  local src build so drm_so
  src="$(prepare_lib_src libva)"
  build="${BUILDROOT}/libva"
  meson setup "$build" "$src" \
    --prefix="$PREFIX" \
    --libdir=lib \
    --default-library=shared \
    --buildtype=release \
    -Dwith_x11=no \
    -Dwith_wayland=no \
    -Dwith_glx=no \
    -Dwith_win32=no
  ninja -C "$build" -j"$JOBS"
  ninja -C "$build" install

  so="$(find "$PREFIX" -name 'libva.so.2*' -o -name 'libva.so' | head -n 1)"
  drm_so="$(find "$PREFIX" -name 'libva-drm.so.2*' -o -name 'libva-drm.so' | head -n 1)"
  [[ -n "$so" ]] || die "libva shared library was not installed"
  [[ -n "$drm_so" ]] || die "libva-drm shared library was not installed"

  python3 "${ROOT}/scripts/gen_implib.py" \
    --shared-lib "$so" \
    --soname "libva.so.2" \
    --symbol-prefix va \
    --output "${PREFIX}/lib/libva.a" \
    --workdir "${BUILDROOT}/implib-libva"
  python3 "${ROOT}/scripts/gen_implib.py" \
    --shared-lib "$drm_so" \
    --soname "libva-drm.so.2" \
    --symbol-prefix va \
    --output "${PREFIX}/lib/libva-drm.a" \
    --workdir "${BUILDROOT}/implib-libva-drm"

  # Force FFmpeg to link the runtime-loading stubs instead of the shared libs.
  find "$PREFIX" -name 'libva.so*' -delete
  find "$PREFIX" -name 'libva-drm.so*' -delete

  cat > "${PREFIX}/lib/pkgconfig/libva.pc" <<EOF
prefix=${PREFIX}
exec_prefix=\${prefix}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libva
Description: Userspace Video Acceleration (VA) runtime-loading stub
Version: 2.24.1
Libs: -L\${libdir} -lva -ldl
Cflags: -I\${includedir}
EOF

  cat > "${PREFIX}/lib/pkgconfig/libva-drm.pc" <<EOF
prefix=${PREFIX}
exec_prefix=\${prefix}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libva-drm
Description: VA-API DRM runtime-loading stub
Requires: libva libdrm
Version: 2.24.1
Libs: -L\${libdir} -lva-drm -ldl
Cflags: -I\${includedir}
EOF
}

build_nv_codec_headers() {
  local src
  src="$(prepare_lib_src nv-codec-headers)"
  (
    cd "$src"
    make PREFIX="$PREFIX" install
  )
}

build_rkmpp() {
  local src build static_lib pc incdir keep_list defined_list after_list missing_list symdir
  src="$(prepare_lib_src rkmpp)"
  build="${BUILDROOT}/rkmpp"
  cmake -S "$src" -B "$build" \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TEST=OFF
  cmake --build "$build" -j"$JOBS"
  cmake --install "$build"

  # rockchip-linux/mpp 1.1.0 always defines rockchip_mpp as a SHARED library
  # (mpp/CMakeLists.txt: add_library(${MPP_SHARED} SHARED ...)) and installs it.
  # BUILD_SHARED_LIBS is declared but never read, so -DBUILD_SHARED_LIBS=OFF
  # does not stop librockchip_mpp.so.1 from being installed. With that shared
  # library present, the linker prefers it over the static archive
  # librockchip_mpp.a (target rockchip_mpp_static, OUTPUT_NAME rockchip_mpp),
  # and the arm64 ffmpeg ends up with DT_NEEDED librockchip_mpp.so.1.
  # Drop the shared libraries so FFmpeg links librockchip_mpp.a instead.
  static_lib="$(find "$PREFIX" -name 'librockchip_mpp.a' -print -quit)"
  [[ -n "$static_lib" ]] || die "rkmpp static archive librockchip_mpp.a was not installed"
  find "$PREFIX" \( -name 'librockchip_mpp.so*' -o -name 'librockchip_vpu.so*' \) -delete
  if find "$PREFIX" \( -name 'librockchip_mpp.so*' -o -name 'librockchip_vpu.so*' \) -print -quit | grep -q .; then
    die "rkmpp shared libraries are still present under the install prefix"
  fi

  # rockchip_mpp.pc lists only -lrockchip_mpp and -lm/-lmvec. The static archive
  # also needs libpthread; make sure a static pkg-config link line carries it.
  pc="$(find "$PREFIX" -path '*/pkgconfig/rockchip_mpp.pc' -print -quit)"
  [[ -n "$pc" ]] || die "rockchip_mpp.pc was not installed"
  if ! grep -q -- '-lpthread' "$pc"; then
    if grep -q '^Libs.private:' "$pc"; then
      sed -i 's/^Libs.private:.*/& -lpthread/' "$pc"
    else
      printf 'Libs.private: -lpthread\n' >> "$pc"
    fi
  fi

  # The static archive is one merged object, librockchip_mpp.a(_merged.o), and
  # it exports internal codec tables as global symbols. Several of those, such
  # as vp9_kf_y_mode_prob and vp9_default_coef_probs, are also defined by
  # libvpx.a, so a static link of both libraries fails with multiple
  # definitions. Localize every defined global symbol that is not declared in
  # the installed public headers under include/rockchip. FFmpeg only calls the
  # public mpp_* API, and those declarations stay global.
  incdir="$(find "$PREFIX" -type d -path '*/include/rockchip' -print -quit)"
  [[ -n "$incdir" ]] || die "rkmpp public headers were not installed"
  symdir="${BUILDROOT}/rkmpp-symbols"
  mkdir -p "$symdir"
  keep_list="${symdir}/keep-global.txt"
  defined_list="${symdir}/defined-before.txt"
  after_list="${symdir}/defined-after.txt"
  missing_list="${symdir}/missing-public.txt"

  nm -g --defined-only "$static_lib" \
    | awk 'NF >= 3 && $2 ~ /^[A-Z]$/ { print $3 }' \
    | sort -u > "$defined_list"
  [[ -s "$defined_list" ]] || die "no global defined symbols found in $static_lib"

  python3 - "$incdir" "$defined_list" "$keep_list" <<'PY'
import re
import sys
from pathlib import Path

incdir = Path(sys.argv[1])
defined = {
    line.strip()
    for line in Path(sys.argv[2]).read_text().splitlines()
    if line.strip()
}
declared = set()
for header in sorted(incdir.glob("*.h")):
    text = header.read_text(errors="replace")
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//.*", "", text)
    text = "\n".join(
        line for line in text.splitlines() if not line.lstrip().startswith("#")
    )
    for match in re.finditer(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\(", text):
        declared.add(match.group(1))
    for match in re.finditer(
        r"\bextern\b[^;]*?\b([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[[^\]]*\])?\s*;",
        text,
    ):
        declared.add(match.group(1))

keep = sorted(defined & declared)
if not keep:
    raise SystemExit("no public rkmpp API symbols matched the installed headers")
Path(sys.argv[3]).write_text("\n".join(keep) + "\n")
print(
    f"rkmpp symbols: {len(defined)} global defined, "
    f"{len(keep)} public API kept global, "
    f"{len(defined) - len(keep)} localized"
)
PY

  [[ -s "$keep_list" ]] || die "rkmpp public symbol keep list is empty"
  # objcopy accepts --keep-global-symbols on the archive itself.
  objcopy --keep-global-symbols="$keep_list" "$static_lib"

  nm -g --defined-only "$static_lib" \
    | awk 'NF >= 3 && $2 ~ /^[A-Z]$/ { print $3 }' \
    | sort -u > "$after_list"
  comm -23 "$keep_list" "$after_list" > "$missing_list"
  if [[ -s "$missing_list" ]]; then
    die "rkmpp public API symbols lost global binding: $(tr '\n' ' ' < "$missing_list")"
  fi
  if grep -q '^vp9_' "$after_list"; then
    die "rkmpp still exports global vp9_* symbols after localization"
  fi
  if comm -13 "$keep_list" "$after_list" | grep -q .; then
    die "rkmpp still exports non-public global symbols after localization"
  fi
}

build_ffmpeg() {
  local src extra_conf=()
  mkdir -p "${SRCROOT}/ffmpeg"
  extract_archive "${SOURCES}/ffmpeg/${FFMPEG_TARBALL}" "${SRCROOT}/ffmpeg"
  src="${SRCROOT}/ffmpeg/ffmpeg-${FFMPEG_VERSION}"
  [[ -d "$src" ]] || die "FFmpeg source tree missing after extract"

  extra_conf+=(
    --enable-gpl
    --enable-version3
    --enable-static
    --disable-shared
    --disable-debug
    --disable-doc
    --disable-ffplay
    --disable-xlib
    --disable-libxcb
    --disable-sdl2
    --disable-alsa
    --disable-sndio
    --disable-vdpau
    --disable-lzma
    --disable-bzlib
    --enable-zlib
    --enable-libx264
    --enable-libx265
    --enable-libvpx
    --enable-libdav1d
    --enable-libsvtav1
    --enable-libopus
    --enable-libvorbis
    --enable-libmp3lame
    --enable-libwebp
    --enable-libzimg
    --enable-libass
    --enable-libfreetype
    --enable-libfribidi
    --enable-libharfbuzz
    --enable-libvmaf
  )

  if [[ "$PLATFORM" == "darwin/arm64" ]]; then
    extra_conf+=(
      --enable-videotoolbox
      --enable-audiotoolbox
    )
  else
    extra_conf+=(
      --enable-ffnvcodec
      --enable-nvenc
      --enable-nvdec
      --enable-vaapi
      --enable-libdrm
    )
  fi

  if [[ "$PLATFORM" == "linux/arm64" ]]; then
    extra_conf+=(--enable-rkmpp)
  fi

  # Hard license guard: never pass nonfree or fdk-aac flags.
  local flag
  for flag in "${extra_conf[@]}"; do
    [[ "$flag" != "--enable-nonfree" ]] || die "refusing --enable-nonfree"
    [[ "$flag" != "--enable-libfdk-aac" ]] || die "refusing --enable-libfdk-aac"
  done

  local extra_libs extra_cflags extra_ldflags
  extra_cflags="-I${PREFIX}/include"
  extra_ldflags="-L${PREFIX}/lib"
  if [[ "$PLATFORM" == "darwin/arm64" ]]; then
    extra_cflags="${extra_cflags} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    extra_ldflags="${extra_ldflags} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    extra_libs="-lm -lc++"
  else
    extra_libs="-lpthread -lm -ldl -lstdc++"
  fi

  (
    cd "$src"
    ./configure \
      --prefix="$PREFIX" \
      --pkg-config-flags="--static" \
      --extra-cflags="$extra_cflags" \
      --extra-ldflags="$extra_ldflags" \
      --extra-libs="$extra_libs" \
      "${extra_conf[@]}"
    make -j"$JOBS"
    make install
    # qt-faststart is a standalone libc tool and is not installed by make install.
    # Build only this target so the binary inherits configure's arch and
    # deployment-target flags. Do not build alltools.
    make -j"$JOBS" tools/qt-faststart
  )
}

printf 'Building static FFmpeg %s for %s\n' "$FFMPEG_VERSION" "$PLATFORM"

build_zlib
build_x264
build_x265
build_libvpx
build_dav1d
build_svtav1
build_opus
build_libogg
build_libvorbis
build_lame
build_libwebp
build_freetype
build_fribidi
build_harfbuzz
build_libass
build_zimg
build_libvmaf
if [[ "$PLATFORM" == linux/* ]]; then
  build_libdrm
  build_libva_runtime
  build_nv_codec_headers
fi
if [[ "$PLATFORM" == "linux/arm64" ]]; then
  build_rkmpp
fi
build_ffmpeg

FFMPEG_SRC="${SRCROOT}/ffmpeg/ffmpeg-${FFMPEG_VERSION}"
[[ -x "${FFMPEG_SRC}/tools/qt-faststart" ]] \
  || die "missing built tool: ${FFMPEG_SRC}/tools/qt-faststart"

install -m 0755 "${PREFIX}/bin/ffmpeg" "${OUTDIR}/ffmpeg"
install -m 0755 "${PREFIX}/bin/ffprobe" "${OUTDIR}/ffprobe"
install -m 0755 "${FFMPEG_SRC}/tools/qt-faststart" "${OUTDIR}/qt-faststart"

if [[ "$PLATFORM" == "darwin/arm64" ]]; then
  strip "${OUTDIR}/ffmpeg" "${OUTDIR}/ffprobe" "${OUTDIR}/qt-faststart"
  codesign --force --sign - "${OUTDIR}/ffmpeg" "${OUTDIR}/ffprobe" "${OUTDIR}/qt-faststart"
  codesign --verify --verbose "${OUTDIR}/ffmpeg" "${OUTDIR}/ffprobe" "${OUTDIR}/qt-faststart"
fi

printf 'Built %s/ffmpeg, %s/ffprobe, and %s/qt-faststart\n' "$OUTDIR" "$OUTDIR" "$OUTDIR"
