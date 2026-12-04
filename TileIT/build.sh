#!/usr/bin/env sh
# Builds TileIT on Linux or macOS (Windows: build_release.bat).
# Needs the Odin compiler and Aftermath's C libraries (../Aftermath/build_deps.sh;
# this script runs it by itself when they are missing).
#   ./build.sh            build out/tileit
#   ./build.sh release    optimised, no asserts, vetted: release/tileit plus
#                         LICENSE and notices
set -e
cd "$(dirname "$0")"

# On Linux, Odin's vendor:stb libraries (the ui's font code) are built from
# source once; Odin ships them for Windows and macOS only.
if [ "$(uname -s)" != "Darwin" ]; then
	odin_root=${ODIN_ROOT:-$(odin root)}
	if [ ! -f "$odin_root/vendor/stb/lib/stb_truetype.a" ]; then
		echo "Building Odin's vendor:stb libraries in $odin_root/vendor/stb/lib"
		sh "$odin_root/vendor/stb/src/build_stb.sh" unix
	fi
fi
if [ ! -f ../Aftermath/bitmap/lib/aftermath_image.a ]; then
	sh ../Aftermath/build_deps.sh
fi

if [ "$1" = "release" ]; then
	mkdir -p release
	odin build . -collection:aftermath=../Aftermath -out:release/tileit -o:speed -disable-assert -vet
	cp LICENSE release/LICENSE.txt
	cp THIRD_PARTY_NOTICES.md release/THIRD_PARTY_NOTICES.md
	echo "Built release/tileit"
else
	mkdir -p out
	odin build . -collection:aftermath=../Aftermath -out:out/tileit -o:speed
	echo "Built out/tileit"
fi
