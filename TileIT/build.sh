#!/usr/bin/env sh
# Builds TileIT on Linux or macOS (Windows: build_release.bat).
# Needs the Odin compiler, a C and C++ compiler and ar: Aftermath's C
# libraries are brought up to date first (../Aftermath/build_deps.sh only
# rebuilds what is missing or older than its sources).
#   ./build.sh            build out/tileit
#   ./build.sh release    optimised, no asserts, vetted: release/tileit plus
#                         LICENSE and notices
set -e
cd "$(dirname "$0")"

sh ../Aftermath/build_deps.sh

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
