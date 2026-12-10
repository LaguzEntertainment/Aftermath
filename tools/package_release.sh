#!/usr/bin/env bash
# Packs the release builds into zips named after the tool, the commit and the
# platform, e.g. dist/OzoneUV-1a2b3c4-Win64.zip, dist/TileIT-1a2b3c4-macOS-arm64.zip,
# dist/TileIT-1a2b3c4-Linux-ubuntu24.04-x86_64.zip. Each zip holds one folder
# of that name with the program(s), the licence and the notices. Run after
# the release builds (Ozone/build_release.bat or build.sh release, and
# TileIT's and Adsorption's). Used by CI (.github/workflows/build.yml); with GITHUB_OUTPUT
# set it also names the zips there (ozoneuv=..., tileit=..., adsorption=...).
set -e
cd "$(dirname "$0")/.."

hash=$(git rev-parse --short=7 HEAD)
case "$(uname -s)" in
	Darwin) platform="macOS-$(uname -m)" ;;
	Linux)
		distro=linux
		if [ -r /etc/os-release ]; then
			distro=$(. /etc/os-release && echo "${ID:-linux}${VERSION_ID:+$VERSION_ID}")
		fi
		platform="Linux-$distro-$(uname -m)"
		;;
	MINGW* | MSYS* | CYGWIN* | Windows_NT) platform="Win64" ;;
	*) platform="$(uname -s)-$(uname -m)" ;;
esac

rm -rf dist
mkdir -p dist
pack() { # key, tool name, release folder
	name="$2-$hash-$platform"
	cp -R "$3" "dist/$name"
	if command -v zip > /dev/null; then
		(cd dist && zip -qr "$name.zip" "$name")
	else
		(cd dist && 7z a -tzip -bso0 "$name.zip" "$name")
	fi
	rm -rf "dist/$name"
	echo "dist/$name.zip"
	if [ -n "$GITHUB_OUTPUT" ]; then echo "$1=dist/$name.zip" >> "$GITHUB_OUTPUT"; fi
}
pack ozoneuv OzoneUV Ozone/release
pack tileit TileIT TileIT/release
pack adsorption Adsorption Adsorption/release
