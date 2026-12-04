#!/usr/bin/env sh
# Builds OzoneUV on Linux or macOS: out/OzoneUV (optimised).
# Needs the Odin compiler, a C and C++ compiler and ar: Aftermath's C
# libraries are brought up to date first (../Aftermath/build_deps.sh only
# rebuilds what is missing or older than its sources).
#   ./build.sh            build out/OzoneUV
#   ./build.sh release    optimised, no asserts, vetted: release/OzoneUV plus
#                         LICENSE, notices and converters.ini
set -e
cd "$(dirname "$0")"

sh ../Aftermath/build_deps.sh

if [ "$1" = "release" ]; then
	mkdir -p release
	odin build . -collection:aftermath=../Aftermath -out:release/OzoneUV -o:speed -disable-assert -vet
	cp LICENSE release/LICENSE.txt
	cp THIRD_PARTY_NOTICES.md release/THIRD_PARTY_NOTICES.md
	cp converters.ini release/converters.ini
	mkdir -p release/lang
	cp lang/*.po lang/ozoneuv.pot release/lang/
	echo "Built release/OzoneUV"
else
	mkdir -p out
	odin build . -collection:aftermath=../Aftermath -out:out/OzoneUV -o:speed
	echo "Built out/OzoneUV"
fi
