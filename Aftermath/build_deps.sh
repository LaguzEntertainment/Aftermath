#!/usr/bin/env sh
# Builds Aftermath's C dependencies as static libraries for Linux and macOS
# (bitmap/lib/aftermath_image.a, model/fbx/lib/aftermath_fbx.a,
# uv/xatlas/lib/xatlas.a). The Windows equivalent is build_deps.bat. The .a
# files are not kept in the repository, so run this once before building a
# tool (the tools' build_deps.sh do).
#
# Needs a C and C++ compiler (cc / c++, or CC / CXX) and ar.
set -e
cd "$(dirname "$0")"

CC=${CC:-cc}
CXX=${CXX:-c++}
AR=${AR:-ar}
CFLAGS=${CFLAGS:--O2 -fPIC -DNDEBUG}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# bitmap: a private copy of stb_image behind a small shim.
mkdir -p bitmap/lib
$CC $CFLAGS -c bitmap/native/aftermath_image.c -o "$tmp/aftermath_image.o"
rm -f bitmap/lib/aftermath_image.a
$AR rcs bitmap/lib/aftermath_image.a "$tmp/aftermath_image.o"
echo "Built bitmap/lib/aftermath_image.a"

# model/fbx: ufbx (MIT) plus the shim that flattens a scene into triangles.
mkdir -p model/fbx/lib
$CC $CFLAGS -c model/fbx/third_party/ufbx/ufbx.c -o "$tmp/ufbx.o"
$CC $CFLAGS -c model/fbx/native/aftermath_fbx.c -o "$tmp/aftermath_fbx.o"
rm -f model/fbx/lib/aftermath_fbx.a
$AR rcs model/fbx/lib/aftermath_fbx.a "$tmp/ufbx.o" "$tmp/aftermath_fbx.o"
echo "Built model/fbx/lib/aftermath_fbx.a"

# uv/xatlas: xatlas (MIT, with OzoneUV's opt-in patch), C API.
mkdir -p uv/xatlas/lib
$CXX $CFLAGS -std=c++17 -DXATLAS_C_API=1 -c uv/xatlas/third_party/xatlas/source/xatlas/xatlas.cpp -o "$tmp/xatlas.o"
rm -f uv/xatlas/lib/xatlas.a
$AR rcs uv/xatlas/lib/xatlas.a "$tmp/xatlas.o"
echo "Built uv/xatlas/lib/xatlas.a"
