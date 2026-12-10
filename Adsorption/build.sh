#!/usr/bin/env sh
# Builds Adsorption on Linux or macOS (Windows: build_release.bat).
# Needs the Odin compiler, a C and C++ compiler and ar: Aftermath's C
# libraries are brought up to date first (../Aftermath/build_deps.sh only
# rebuilds what is missing or older than its sources).
#   ./build.sh            build out/adsorption
#   ./build.sh release    optimised, no asserts, vetted: release/adsorption plus
#                         LICENSE and notices
set -e
cd "$(dirname "$0")"

sh ../Aftermath/build_deps.sh

if [ "$1" = "release" ]; then
	mkdir -p release
	odin build . -collection:aftermath=../Aftermath -out:release/adsorption -o:speed -disable-assert -vet
	cp LICENSE release/LICENSE.txt
	cp THIRD_PARTY_NOTICES.md release/THIRD_PARTY_NOTICES.md
	echo "Built release/adsorption"
else
	mkdir -p out
	odin build . -collection:aftermath=../Aftermath -out:out/adsorption -o:speed
	echo "Built out/adsorption"
fi
