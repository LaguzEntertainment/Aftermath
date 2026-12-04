#!/usr/bin/env sh
# Prepares a Linux or macOS build: OzoneUV's C and C++ dependencies (xatlas,
# ufbx, stb_image) are Aftermath's, built as static libraries by
# ../Aftermath/build_deps.sh. The Windows libraries are kept in the
# repository; the .a files are not, so run this once before build.sh.
#
# Needs a C and C++ compiler (cc / c++, or CC / CXX) and ar.
# On Linux it also builds Odin's vendor:stb libraries if they are missing
# (Odin ships them for Windows and macOS only); that writes into the Odin
# installation (vendor/stb/lib).
set -e
cd "$(dirname "$0")"

sh ../Aftermath/build_deps.sh

if [ "$(uname -s)" != "Darwin" ]; then
	odin_root=${ODIN_ROOT:-$(odin root)}
	if [ ! -f "$odin_root/vendor/stb/lib/stb_image_write.a" ]; then
		echo "Building Odin's vendor:stb libraries in $odin_root/vendor/stb/lib"
		sh "$odin_root/vendor/stb/src/build_stb.sh" unix
	fi
fi
