#!/usr/bin/env sh
# Builds Aftermath's C dependencies as static libraries for Linux and macOS
# (bitmap/lib/aftermath_image.a, model/fbx/lib/aftermath_fbx.a,
# uv/xatlas/lib/xatlas.a) and, on Linux, Odin's vendor:stb libraries. The
# Windows equivalent is build_deps.bat. The .a files are not kept in the
# repository; the tools' build.sh run this before every build, and a library
# is only rebuilt when it is missing or one of its sources (or this script) is
# newer than it.
#   sh build_deps.sh          build what is missing or out of date
#   sh build_deps.sh force    rebuild all three
#
# Needs a C and C++ compiler (cc / c++, or CC / CXX) and ar.
set -e
cd "$(dirname "$0")"

CC=${CC:-cc}
CXX=${CXX:-c++}
AR=${AR:-ar}
CFLAGS=${CFLAGS:--O2 -fPIC -DNDEBUG}
force=false
[ "$1" = "force" ] && force=true

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# up_to_date LIB SOURCE...: LIB exists and nothing it is built from is newer.
up_to_date() {
	lib=$1
	shift
	$force && return 1
	[ -f "$lib" ] || return 1
	for src in build_deps.sh "$@"; do
		[ "$src" -nt "$lib" ] && return 1
	done
	return 0
}

# bitmap: a private copy of stb_image and stb_image_write behind a small shim.
if up_to_date bitmap/lib/aftermath_image.a bitmap/native/* bitmap/third_party/stb/*; then
	echo "bitmap/lib/aftermath_image.a is up to date"
else
	mkdir -p bitmap/lib
	$CC $CFLAGS -c bitmap/native/aftermath_image.c -o "$tmp/aftermath_image.o"
	rm -f bitmap/lib/aftermath_image.a
	$AR rcs bitmap/lib/aftermath_image.a "$tmp/aftermath_image.o"
	echo "Built bitmap/lib/aftermath_image.a"
fi

# model/fbx: ufbx (MIT) plus the shim that flattens a scene into triangles.
if up_to_date model/fbx/lib/aftermath_fbx.a model/fbx/native/* model/fbx/third_party/ufbx/ufbx.c model/fbx/third_party/ufbx/ufbx.h; then
	echo "model/fbx/lib/aftermath_fbx.a is up to date"
else
	mkdir -p model/fbx/lib
	$CC $CFLAGS -c model/fbx/third_party/ufbx/ufbx.c -o "$tmp/ufbx.o"
	$CC $CFLAGS -c model/fbx/native/aftermath_fbx.c -o "$tmp/aftermath_fbx.o"
	rm -f model/fbx/lib/aftermath_fbx.a
	$AR rcs model/fbx/lib/aftermath_fbx.a "$tmp/ufbx.o" "$tmp/aftermath_fbx.o"
	echo "Built model/fbx/lib/aftermath_fbx.a"
fi

# uv/xatlas: xatlas (MIT, with OzoneUV's opt-in patch), C API.
if up_to_date uv/xatlas/lib/xatlas.a uv/xatlas/third_party/xatlas/source/xatlas/*; then
	echo "uv/xatlas/lib/xatlas.a is up to date"
else
	mkdir -p uv/xatlas/lib
	$CXX $CFLAGS -std=c++17 -DXATLAS_C_API=1 -c uv/xatlas/third_party/xatlas/source/xatlas/xatlas.cpp -o "$tmp/xatlas.o"
	rm -f uv/xatlas/lib/xatlas.a
	$AR rcs uv/xatlas/lib/xatlas.a "$tmp/xatlas.o"
	echo "Built uv/xatlas/lib/xatlas.a"
fi

# Odin's vendor:stb (the ui's fonts; OzoneUV's PNG writing outside macOS):
# Odin ships these libraries for Windows and macOS only, so on Linux they are
# built once from Odin's own sources, into the Odin installation
# (vendor/stb/lib).
if [ "$(uname -s)" != "Darwin" ]; then
	odin_root=${ODIN_ROOT:-$(odin root)}
	if [ ! -f "$odin_root/vendor/stb/lib/stb_image_write.a" ] || [ ! -f "$odin_root/vendor/stb/lib/stb_truetype.a" ]; then
		echo "Building Odin's vendor:stb libraries in $odin_root/vendor/stb/lib"
		sh "$odin_root/vendor/stb/src/build_stb.sh" unix
	fi
fi
